import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';

import 'background_events.dart';
import 'background_output_buffer.dart';
import 'background_output_models.dart';

/// Исход применения уведомления агента к представлениям сессии.
enum BackgroundDelivery {
  /// Представление изменилось: владелец публикует новую ревизию.
  applied,

  /// Повтор или перекрытие уже принятого: состояние не менялось.
  duplicate,

  /// Задача уже завершена (`output` после `exit`, повторный `exit`).
  afterExit,

  /// Задачи с таким `jobId` в вызовах сессии нет или её источник — не поток
  /// агента.
  unknownJob,
}

/// Представления вывода фоновых задач одной сессии.
///
/// Почему: вывод не выводится из `AcpSession` (его несут отдельные
/// уведомления), а привязку к карточке даёт `_meta.codelab.background`
/// вызова (design.md change `stream-background-job-output`, D14, D17).
/// Состояние должно пережить `session/load`: реплей пересобирает ходы, а
/// догон агента сливается с уже принятым по `offset`.
///
/// Для чего: владелец (`SessionHandle`) синхронизирует записи с вызовами
/// сессии ([sync]), применяет уведомления ([applyOutput], [applyExit]) и
/// публикует [views] в `SessionView.backgroundOutputs`. Состояние живёт
/// столько же, сколько сессия в клиенте: закрытие сессии удаляет владельца
/// вместе с ним (D17, «Пределы»).
///
/// Как использовать: один экземпляр на `SessionHandle`; [negotiated]
/// читается при каждом обращении — соединение меняется быстрее сессии.
final class BackgroundOutputs {
  BackgroundOutputs({required bool Function() negotiated})
    : _negotiated = negotiated;

  final bool Function() _negotiated;

  /// Записи по `toolCallId` вызова, запустившего задачу. Запись не
  /// удаляется при реплее, где вызов мог исчезнуть: догон агента всё равно
  /// должен слиться с принятым.
  final _entries = <ToolCallId, _Entry>{};

  Map<ToolCallId, BackgroundOutputView>? _cache;
  bool? _cachedNegotiated;

  /// Согласовано ли расширение `background` на текущем соединении.
  bool get negotiated => _negotiated();

  /// Синхронизирует записи с вызовами [session]: создаёт новые, обновляет
  /// источник по меткам кадров и отмечает, каких вызовов в сессии больше
  /// нет; буфер существующей записи не трогает.
  ///
  /// Почему отметка: уведомление принимается только для задачи, которую
  /// объявил вызов текущей сессии (D17: «чужой `jobId`» игнорируется). После
  /// реплея `session/load` вызова может не оказаться (агент перезапущен), и
  /// тогда прежний вывод остаётся виден, но новый для этой задачи не
  /// принимается.
  void sync(AcpSession session) {
    for (final entry in _entries.values) {
      entry.anchored = false;
    }
    for (final turn in session.turns) {
      for (final record in turn.toolCalls.values) {
        final binding = _bindingOf(record);
        if (binding == null) {
          continue;
        }
        final existing = _entries[record.id];
        if (existing == null) {
          _entries[record.id] = _Entry(binding);
          _cache = null;
        } else {
          existing.anchored = true;
          if (existing.binding != binding) {
            existing.binding = binding;
            _cache = null;
          }
        }
      }
    }
  }

  /// Представления для UI по `toolCallId`; пусто без записей.
  ///
  /// Представление потока агента видно только при согласованном
  /// расширении; свой терминал клиента от согласования не зависит (D17).
  Map<ToolCallId, BackgroundOutputView> get views {
    final negotiated = this.negotiated;
    final cached = _cache;
    if (cached != null && _cachedNegotiated == negotiated) {
      return cached;
    }
    final result = <ToolCallId, BackgroundOutputView>{};
    for (final MapEntry(:key, :value) in _entries.entries) {
      final view = value.view(negotiated: negotiated);
      if (view != null) {
        result[key] = view;
      }
    }
    _cachedNegotiated = negotiated;
    return _cache = Map.unmodifiable(result);
  }

  /// `jobId` для остановки вызова [call]; `null`, если действие недоступно.
  String? stopJobIdOf(ToolCallId call) {
    final entry = _entries[call];
    final view = entry?.view(negotiated: negotiated);
    return view != null && view.canStop ? entry!.binding.stopJobId : null;
  }

  /// Применяет кусок вывода к задаче [BackgroundOutputEvent.jobId].
  BackgroundDelivery applyOutput(BackgroundOutputEvent event) {
    final entry = _streamEntry(event.jobId);
    if (entry == null) {
      return BackgroundDelivery.unknownJob;
    }
    return _delivery(
      entry,
      entry.buffer.applyOutput(event.offset, event.text, event.bytes),
    );
  }

  /// Применяет итог задачи.
  BackgroundDelivery applyExit(BackgroundExitEvent event) {
    final entry = _streamEntry(event.jobId);
    if (entry == null) {
      return BackgroundDelivery.unknownJob;
    }
    return _delivery(
      entry,
      entry.buffer.applyExit(
        BackgroundExitView(
          state: event.state,
          exitCode: event.exitCode,
          signal: event.signal,
          killedBy: event.killedBy,
        ),
        outputBytes: event.outputBytes,
      ),
    );
  }

  /// Согласование могло измениться (новое соединение): кэш представлений
  /// пересобирается при следующем чтении.
  void invalidate() => _cache = null;

  _Entry? _streamEntry(String jobId) {
    for (final entry in _entries.values) {
      final source = entry.binding.source;
      if (entry.anchored &&
          source is AgentStreamSource &&
          source.jobId == jobId) {
        return entry;
      }
    }
    return null;
  }

  BackgroundDelivery _delivery(_Entry entry, BackgroundApply result) {
    switch (result) {
      case BackgroundApply.applied:
        entry.cached = null;
        _cache = null;
        return BackgroundDelivery.applied;
      case BackgroundApply.duplicate:
        return BackgroundDelivery.duplicate;
      case BackgroundApply.afterExit:
        return BackgroundDelivery.afterExit;
    }
  }
}

/// Источник вывода и данные остановки, полученные из кадров вызова.
final class _Binding {
  const _Binding({required this.source, this.stopJobId, this.metaState});

  final BackgroundOutputSource source;

  /// `jobId` из `_meta.codelab.background`; `null` — метки нет, остановка
  /// недоступна (D17: убийство терминала в обход агента запрещено, D13).
  final String? stopJobId;

  /// `state` метки реплея `session/load`.
  final String? metaState;

  @override
  bool operator ==(Object other) =>
      other is _Binding &&
      other.source == source &&
      other.stopJobId == stopJobId &&
      other.metaState == metaState;

  @override
  int get hashCode => Object.hash(source, stopJobId, metaState);
}

/// Выбор источника по кадрам вызова (D17, без разбора текста):
/// - `kind: local` и `jobId` — поток агента;
/// - блок `terminal` (с меткой `kind: terminal` или без неё) — терминал
///   клиента; остановка — только при метке с `jobId`;
/// - иначе вывода нет.
_Binding? _bindingOf(ToolCallRecord record) {
  final meta = record.backgroundMeta;
  final jobId = meta?['jobId'];
  final kind = meta?['kind'];
  final state = meta?['state'];
  final job = jobId is String && jobId.isNotEmpty ? jobId : null;
  final metaState = state is String && state.isNotEmpty ? state : null;
  if (kind == 'local' && job != null) {
    return _Binding(
      source: AgentStreamSource(job),
      stopJobId: job,
      metaState: metaState,
    );
  }
  if (meta == null || kind == 'terminal') {
    for (final block in record.content) {
      if (block is ToolCallTerminal) {
        return _Binding(
          source: ClientTerminalSource(block.terminalId),
          stopJobId: meta == null ? null : job,
          metaState: metaState,
        );
      }
    }
  }
  return null;
}

final class _Entry {
  _Entry(this.binding);

  _Binding binding;

  /// Вызов записи есть среди вызовов текущей сессии ([BackgroundOutputs.sync]).
  bool anchored = true;
  final buffer = BackgroundOutputBuffer();
  BackgroundOutputView? cached;
  bool? _cachedNegotiated;
  _Binding? _cachedBinding;

  BackgroundOutputView? view({required bool negotiated}) {
    final source = binding.source;
    if (source is AgentStreamSource && !negotiated) {
      return null;
    }
    final fresh = cached;
    if (fresh != null &&
        _cachedNegotiated == negotiated &&
        _cachedBinding == binding) {
      return fresh;
    }
    // Итог метки реплея показывается, пока нет итога от агента, но
    // `output` не блокирует: догон приходит и для задачи, завершённой в
    // памяти агента (D14).
    final metaState = binding.metaState;
    final exit =
        buffer.exit ??
        (metaState == null || metaState == 'running'
            ? null
            : BackgroundExitView(state: metaState));
    final built = BackgroundOutputView(
      source: source,
      segments: buffer.segments,
      exit: exit,
      canStop: negotiated && binding.stopJobId != null && exit == null,
    );
    _cachedNegotiated = negotiated;
    _cachedBinding = binding;
    return cached = built;
  }
}
