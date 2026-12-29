import 'package:codelab_client_acp/codelab_client_acp.dart';

import '../transcript/background_projection.dart';
import '../transcript/transcript_item.dart';
import 'background_events.dart';
import 'background_output_buffer.dart';

/// Исход применения уведомления агента к состоянию сессии.
enum BackgroundDelivery {
  /// Состояние изменилось: владелец публикует новую ревизию.
  applied,

  /// Повтор или перекрытие уже принятого: состояние не менялось.
  duplicate,

  /// Задача уже завершена (`output` после `exit`, повторный `exit`).
  afterExit,

  /// Задачи с таким `jobId` в вызовах сессии нет, она вытеснена пределом
  /// завершённых либо её вывод не идёт потоком агента.
  unknownJob,
}

/// Предел представлений завершённых задач на сессию (D17, Q22): то же число,
/// что у терминалов STO, — одна константа в клиентском ядре
/// (`AcpClientApplication.maxReleasedTerminalOutputs`), а не вторая копия.
const maxFinishedBackgroundJobs =
    AcpClientApplication.maxReleasedTerminalOutputs;

/// Состояние вывода фоновых задач модели B одной сессии.
///
/// Почему: вывод не выводится из `AcpSession` (его несут отдельные
/// уведомления), а привязку к вызову даёт `_meta.codelab.background` с
/// `kind: "local"` (design.md change `stream-background-job-output`, D17).
/// Состояние должно пережить `session/load`: реплей пересобирает ходы, а
/// догон агента сливается с принятым по `offset`.
///
/// Для чего: владелец (`SessionHandle`) синхронизирует задачи с вызовами
/// сессии ([sync]), применяет уведомления ([applyOutput], [applyExit]) и по
/// окну публикации забирает готовое значение [projection] ([publish]) для
/// проектора транскрипта. До [publish] проекция не меняется: накопленный в
/// окне текст в `ToolCallView` попадает одной публикацией (D17, правило STO
/// D5). Не больше [maxFinishedBackgroundJobs] завершённых задач: самая
/// ранняя по порядку выхода вытесняется, её вызов становится `unavailable`.
///
/// Как использовать: один экземпляр на `SessionHandle`; [negotiated]
/// читается при каждом обращении — соединение меняется быстрее сессии.
/// Закрытие сессии удаляет владельца вместе с состоянием.
final class BackgroundOutputs {
  BackgroundOutputs({
    required bool Function() negotiated,
    this.maxFinished = maxFinishedBackgroundJobs,
  }) : _negotiated = negotiated;

  final bool Function() _negotiated;

  /// Предел завершённых задач (в тестах — как в спецификации, 32).
  final int maxFinished;

  /// Задачи по `jobId` метки вызова. Запись не удаляется при реплее, где
  /// вызов мог исчезнуть: догон агента всё равно должен слиться с принятым.
  final _entries = <String, _Entry>{};

  /// `jobId` вытесненных задач: их вызовы показываются как `unavailable`, а
  /// уведомления не принимаются и запись не создаётся заново. Хранятся, пока
  /// их вызовы есть в сессии ([_anchored]); [sync] чистит остальные, чтобы
  /// набор не рос без предела.
  final _evicted = <String>{};

  /// Метки вызовов хода (`jobId` → `state` реплея) по идентичности объекта
  /// хода: как `_terminalIdsOf` проектора, ход перечитывается, только когда
  /// сменился его объект, а не на каждый `session/update` (`streaming.md`
  /// §12, ревью change `stream-background-job-output`).
  final _turnLabels = Expando<Map<String, String?>>();

  /// Ходы, по которым [sync] отработал в прошлый раз.
  var _seenTurns = const <PromptTurn>[];

  /// Сколько раз ход перечитывался целиком; счётчик для теста
  /// инкрементальности, в логику не входит.
  int turnScans = 0;

  /// Порядок учёта завершённых задач (для вытеснения самой ранней).
  final _finished = <String>[];

  /// `jobId` уже учтённых завершённых задач: `exit` после метки реплея и
  /// метка после `exit` не считаются второй раз (D7).
  final _finishedIds = <String>{};

  /// `jobId` из вызовов текущей сессии.
  var _anchored = const <String>{};

  BackgroundProjection _projection = BackgroundProjection.none;
  var _structureChanged = true;

  /// Проекция для проектора; новый объект, только если изменились
  /// согласование, набор задач или опубликованный вывод.
  BackgroundProjection get projection {
    final negotiated = _negotiated();
    if (_structureChanged || _projection.negotiated != negotiated) {
      _projection = BackgroundProjection(
        negotiated: negotiated,
        jobs: Map.unmodifiable({
          for (final MapEntry(:key, :value) in _entries.entries)
            key: ?value.published,
          for (final id in _evicted) id: _unavailable,
        }),
      );
      _structureChanged = false;
    }
    return _projection;
  }

  /// Есть принятый, но ещё не опубликованный вывод.
  bool get hasPending => _entries.values.any((entry) => entry.dirty);

  /// Синхронизирует задачи с вызовами [session]: создаёт новые, обновляет
  /// метку реплея и отмечает, каких задач в сессии больше нет; буфер
  /// существующей задачи не трогает.
  ///
  /// Почему отметка: уведомление принимается только для задачи, которую
  /// объявил вызов текущей сессии (D17: «чужой `jobId`» игнорируется). После
  /// реплея `session/load` вызова может не оказаться (агент перезапущен), и
  /// тогда прежний вывод остаётся, но новый для этой задачи не принимается.
  void sync(AcpSession session) {
    final turns = session.turns;
    if (_sameTurns(turns)) {
      return; // ни один ход не менялся: метки и набор задач прежние
    }
    _seenTurns = List.of(turns);
    final seen = <String, String?>{};
    for (final turn in turns) {
      final labels = _turnLabels[turn] ??= _scanTurn(turn);
      for (final MapEntry(key: jobId, value: state) in labels.entries) {
        seen[jobId] = state ?? seen[jobId];
      }
    }
    _anchored = seen.keys.toSet();
    final evictedBefore = _evicted.length;
    _evicted.removeWhere((jobId) => !_anchored.contains(jobId));
    if (_evicted.length != evictedBefore) {
      _structureChanged = true;
    }
    for (final MapEntry(key: jobId, value: state) in seen.entries) {
      if (_evicted.contains(jobId)) {
        continue;
      }
      final entry = _entries.putIfAbsent(jobId, _Entry.new);
      if (entry.published == null || entry.metaState != state) {
        entry.metaState = state;
        entry.publish();
        _structureChanged = true; // новая запись или смена метки реплея
      }
      if (state != null && state != 'running') {
        _countFinished(jobId); // итог виден только по метке реплея (D7)
      }
    }
  }

  /// Учитывает завершённую задачу один раз и вытесняет самую раннюю сверх
  /// [maxFinished]: запись удаляется, `jobId` уходит в `_evicted`.
  void _countFinished(String jobId) {
    if (!_finishedIds.add(jobId)) {
      return;
    }
    _finished.add(jobId);
    while (_finished.length > maxFinished) {
      final oldest = _finished.removeAt(0);
      _finishedIds.remove(oldest);
      _entries.remove(oldest);
      _evicted.add(oldest);
      _structureChanged = true;
    }
  }

  bool _sameTurns(List<PromptTurn> turns) {
    if (turns.length != _seenTurns.length) {
      return false;
    }
    for (var i = 0; i < turns.length; i++) {
      if (!identical(turns[i], _seenTurns[i])) {
        return false;
      }
    }
    return true;
  }

  /// Метки `kind: "local"` вызовов хода: `jobId` → `state` (последнее
  /// непустое значение).
  Map<String, String?> _scanTurn(PromptTurn turn) {
    turnScans++;
    final labels = <String, String?>{};
    for (final record in turn.toolCalls.values) {
      final meta = record.backgroundMeta;
      final jobId = meta?['jobId'];
      if (meta?['kind'] != 'local' || jobId is! String || jobId.isEmpty) {
        continue;
      }
      final state = meta?['state'];
      labels[jobId] = state is String && state.isNotEmpty
          ? state
          : labels[jobId];
    }
    return labels;
  }

  /// Применяет кусок вывода к задаче [BackgroundOutputEvent.jobId].
  BackgroundDelivery applyOutput(BackgroundOutputEvent event) {
    final entry = _acceptingEntry(event.jobId);
    if (entry == null) {
      return BackgroundDelivery.unknownJob;
    }
    return _delivery(
      entry,
      entry.buffer.applyOutput(event.offset, event.text, event.bytes),
    );
  }

  /// Применяет итог задачи; завершённых больше предела — вытесняется самая
  /// ранняя.
  BackgroundDelivery applyExit(BackgroundExitEvent event) {
    final entry = _acceptingEntry(event.jobId);
    if (entry == null) {
      return BackgroundDelivery.unknownJob;
    }
    final result = _delivery(
      entry,
      entry.buffer.applyExit(
        BackgroundExit(exitCode: event.exitCode, signal: event.signal),
        outputBytes: event.outputBytes,
      ),
    );
    if (result == BackgroundDelivery.applied) {
      _countFinished(event.jobId);
    }
    return result;
  }

  /// Переносит принятый вывод в публикуемое представление; `true` —
  /// проекция изменилась.
  bool publish() {
    final before = _projection;
    for (final entry in _entries.values) {
      if (entry.dirty && entry.publish()) {
        _structureChanged = true;
      }
    }
    return !identical(before, projection);
  }

  _Entry? _acceptingEntry(String jobId) {
    final entry = _entries[jobId];
    return entry != null && _anchored.contains(jobId) ? entry : null;
  }

  BackgroundDelivery _delivery(_Entry entry, BackgroundApply result) {
    switch (result) {
      case BackgroundApply.applied:
        entry.dirty = true;
        return BackgroundDelivery.applied;
      case BackgroundApply.duplicate:
        return BackgroundDelivery.duplicate;
      case BackgroundApply.afterExit:
        return BackgroundDelivery.afterExit;
    }
  }
}

const _unavailable = LocalBackgroundView(
  output: BackgroundJobOutputView.unavailable(),
  canStop: false,
);

final class _Entry {
  final buffer = BackgroundOutputBuffer();

  /// `state` метки реплея `session/load` (D14); `null` — живой вызов.
  String? metaState;

  /// Принято то, что ещё не попало в [published].
  bool dirty = false;

  /// Последнее опубликованное значение; `null` — ещё не публиковалось.
  LocalBackgroundView? published;

  /// Строит значение по буферу и метке и делает его опубликованным.
  ///
  /// Метка реплея с итогом (`exited`, `interrupted`, ...) значит, что задача
  /// закончилась; без принятых `output` и `exit` вывода нет и не будет —
  /// `unavailable`. `output` после такой метки не блокируется: догон
  /// приходит и для задачи, завершённой в памяти агента (D14).
  /// Возвращает `true`, если опубликованное значение изменилось.
  bool publish() {
    dirty = false;
    final state = metaState;
    final metaFinished = state != null && state != 'running';
    final exit = buffer.exit;
    final finished = exit != null || metaFinished;
    if (!buffer.touched && metaFinished) {
      final changed = published != _unavailable;
      published = _unavailable;
      return changed;
    }
    final snapshot = buffer.snapshot;
    final next = LocalBackgroundView(
      output: BackgroundJobOutputView.available(
        text: snapshot.text,
        truncated: snapshot.truncated,
        status: exit != null
            ? BackgroundOutputBuffer.statusOf(exit)
            : metaFinished
            ? const TerminalStatusView.exited()
            : const TerminalStatusView.running(),
      ),
      canStop: !finished,
    );
    // Одинаковое по значению оставляем прежним объектом: проекция не
    // меняется без причины (§9, повтор не создаёт ревизию).
    if (next == published) {
      return false;
    }
    published = next;
    return true;
  }
}
