import 'dart:async';

import '../cancel/cancel_token.dart';
import '../commands/builtin_commands.dart';
import '../host/services.dart';
import '../llm/messages.dart';
import '../llm/model_ref.dart';
import '../llm/usage.dart';
import '../loop/agent_events.dart';
import '../util/logger.dart';
import 'agent_session.dart';

/// Исполняет встроенные команды одной сессии под слотом хода (CFG-18; D10 и
/// D12 change `add-config-writer-and-reload`, D14 change
/// `add-agent-builtin-slash-commands`).
///
/// Почему отдельно от `RootSession`: у команды своё состояние — занятый слот,
/// сигнал отмены и работа, которую ждёт закрытие. С ходом модели оно не
/// пересекается, и менять его должен один владелец.
///
/// Для чего: [BuiltinCommands] разбирает промпт и строит текст ответа, а этот
/// класс превращает команду в ход: `TurnStarted`, ответ, `TurnEnded`, отмена и
/// логи. Журнал он не пишет: состояние меняют порты [BuiltinCommands].
///
/// Как использовать: сессия создаёт его один раз. `prompt()` проверяет
/// [isRunning] вместе со слотом модели, спрашивает [match] и для найденной
/// команды зовёт [run]. `cancel()` и `close()` сессии зовут [cancel]; `close()`
/// ещё ждёт [stateWork] до закрытия журнала.
final class SessionBuiltinTurn {
  SessionBuiltinTurn({
    required SessionId sessionId,
    required BuiltinCommands commands,
    required ModelRef Function() currentModel,
    required bool Function() isClosed,
    required void Function(AgentEvent event) publish,
    required AgentCoreServices services,
    required Logger logger,
  }) : _id = sessionId,
       _commands = commands,
       _currentModel = currentModel,
       _isClosed = isClosed,
       _publish = publish,
       _services = services,
       _logger = logger;

  final SessionId _id;
  final BuiltinCommands _commands;
  final ModelRef Function() _currentModel;
  final bool Function() _isClosed;

  /// Публикация события хода подписчикам сессии мимо писателя журнала.
  final void Function(AgentEvent event) _publish;
  final AgentCoreServices _services;
  final Logger _logger;

  /// Слот хода занят встроенной командой: второй `prompt` отклоняется так
  /// же, как во время хода модели (D12, «Слот хода и ход модели»). Отдельный
  /// от `Agent.isRunning` флаг — команда не ход модели и не откладывает
  /// замену серверов до `TurnEnded` (D10).
  bool get isRunning => _running;
  var _running = false;

  /// Работа идущей команды с записью состояния
  /// ([BuiltinName.changesState]): `close()` ждёт её до закрытия журнала, как
  /// фоновое сжатие (D14). Ошибкой не завершается.
  Future<Object?>? get stateWork => _stateWork;
  Future<Object?>? _stateWork;

  /// Сигнал отмены ожидания ответа команды (`session/cancel`, токен
  /// промпта); перезагрузка, начатая рантаймом, при этом доводится до конца.
  Completer<void>? _cancelled;

  /// Отменяет идущую команду (`session/cancel`, закрытие сессии); без команды
  /// ничего не делает. Команда без записи состояния сразу кончается
  /// `cancelled`, команда с записью — по факту (D14).
  void cancel() {
    final waiting = _cancelled;
    if (waiting != null && !waiting.isCompleted) {
      waiting.complete();
    }
  }

  /// Встроенная или неизвестная команда в первом текстовом блоке [content];
  /// `null` — промпт уходит модели (порядок разбора —
  /// [BuiltinCommands.match]).
  BuiltinInvocation? match(List<ContentBlock> content) {
    final index = content.indexWhere((block) => block is TextContent);
    if (index < 0) {
      return null;
    }
    return _commands.match((content[index] as TextContent).text);
  }

  /// Даёт подписчикам `events` получить опубликованные события.
  ///
  /// Почему: `events` — `Stream.multi`, он доставляет события цепочкой
  /// микрозадач. Ход модели отдаёт управление при записи журнала, а у
  /// встроенной команды записи нет: без паузы `prompt` вернулся бы раньше,
  /// чем подписчик без паузы подписки (мост ACP) увидел `TurnEnded`, и ответ
  /// на `session/prompt` стал бы ошибкой (ACP-3, D12). Один оборот цикла
  /// событий гарантирует, что все микрозадачи доставки выполнены, сколько бы
  /// звеньев в цепочке ни было. Это не ожидание по времени и не таймер
  /// ожидания (PKG-6).
  Future<void> _drainSubscribers() => Future<void>(() {});

  /// Исполняет встроенную команду без модели (CFG-18, D12): события хода
  /// публикуются мимо писателя журнала, ответ — одно сообщение; ни промпт, ни
  /// ответ в журнал не пишутся, а запись состояния самой командой
  /// (`mode_change`, `model_change`, `compaction`) — пишется.
  ///
  /// Слот занят на всё время команды. Команды без побочных записей (`status`,
  /// `help`, `config`, `mcp`, неизвестная) при отмене (`session/cancel`, токен
  /// промпта) сразу завершают ход `cancelled` без текста; начатая
  /// перезагрузка доводится до конца — её результат общий.
  ///
  /// Команды, меняющие состояние ([BuiltinName.changesState]), всегда ждут
  /// свою работу, а ответ строится по факту (D14): применено — сообщение и
  /// `completed`; отмена пришла до применения — `cancelled` без записи и без
  /// события смены. Так ни одно событие смены не приходит после `TurnEnded`,
  /// а `close()` ждёт работу и не оставляет записи после закрытия журнала.
  ///
  /// Слот занимается синхронно, до первого `await`: вызывающий проверяет его и
  /// зовёт [run] без паузы между ними.
  Future<TurnResult> run(
    BuiltinInvocation call,
    List<ContentBlock> content,
    CancelToken? cancel,
  ) async {
    _running = true;
    final cancelled = _cancelled = Completer<void>();
    // Тот же сигнал отмены токеном для команд с записью: компактор отменяет
    // запрос суммаризатора и не пишет запись `compaction` (CMP-4), `/mode` и
    // `/model` не начинают смену.
    // Родитель — токен промпта: уже отменённый токен отменяет команду до
    // первого действия, а не через оборот микрозадач (D14).
    final stopSource = CancelTokenSource(parent: cancel);
    cancelled.future.then((_) => stopSource.cancel());
    cancel?.onCancel.then((_) {
      if (!cancelled.isCompleted) {
        cancelled.complete();
      }
    });
    // Имя и подкоманда для логов; у неизвестной команды набранного слова нет
    // ни в одном поле (D4, §16).
    final (logName, logSub) = switch (call) {
      final BuiltinCall c => (c.name.name, c.subcommand),
      UnknownCall() => ('unknown', 'unknown'),
    };
    final stateful = call is BuiltinCall && call.name.changesState;
    try {
      final now = _services.clock.now();
      _publish(
        TurnStarted(
          _id,
          turnId: TurnId(_services.ids.nextId()),
          input: [UserMessage(content, timestamp: now)],
        ),
      );
      switch (call) {
        case UnknownCall(:final nameBytes, :final skillName):
          _logger.log(
            LogLevel.info,
            'command.unknown',
            fields: {
              'session_id': _id.value,
              'name_bytes': nameBytes,
              // Слово неизвестного навыка в лог не идёт, только размер (D18).
              if (skillName != null) 'source': 'skill',
            },
          );
        case BuiltinCall():
          _logger.log(
            LogLevel.info,
            'command.builtin',
            fields: {
              'session_id': _id.value,
              'name': logName,
              'subcommand': logSub,
            },
          );
      }
      // Ошибка `run` или порта становится исходом, а не необработанной
      // ошибкой: после отмены её никто не ждёт.
      final work = _commands
          .run(
            call,
            cancelled: () => cancelled.isCompleted,
            cancel: stopSource.token,
          )
          .then<({BuiltinReply? reply, Object? error})>(
            (reply) => (reply: reply, error: null),
            onError: (Object error) => (reply: null, error: error),
          );
      if (stateful) {
        _stateWork = work;
      }
      final outcome = stateful
          ? await work
          : await Future.any<({BuiltinReply? reply, Object? error})?>([
              work,
              cancelled.future.then((_) => null),
            ]);
      final TurnEndReason reason;
      // Отмена порта могла прийти ошибкой раньше сигнала: это отмена, а не
      // провал команды.
      // Закрытая сессия: смена, стоявшая в очереди `SessionOptions`, получила
      // `StateError('the session is closed')` — это следствие отмены закрытием,
      // а не сбой команды (ложное предупреждение в логе не нужно).
      if (outcome == null ||
          ((stopSource.isCancelled || cancelled.isCompleted) &&
              (outcome.error is CancelledException ||
                  (_isClosed() && outcome.error is StateError)))) {
        _logger.log(
          LogLevel.info,
          'command.builtin.cancelled',
          fields: {
            'session_id': _id.value,
            'name': logName,
            'subcommand': logSub,
          },
        );
        reason = TurnEndReason.cancelled;
      } else if (outcome.error case final error?) {
        // Тот же путь, что у сбоя хода модели: `AgentError` и
        // `TurnEnded(failed)`; мост ACP отвечает `-32603`. В событии и в логе
        // только класс ошибки: текст может нести путь или значение (§16).
        final errorClass = error.runtimeType.toString();
        _logger.log(
          LogLevel.warning,
          'command.builtin.failed',
          fields: {
            'session_id': _id.value,
            'name': logName,
            'subcommand': logSub,
            'error_class': errorClass,
          },
        );
        _publish(
          AgentError(
            _id,
            cls: AgentErrorClass.hook,
            message: 'the built-in command failed ($errorClass)',
          ),
        );
        reason = TurnEndReason.failed;
      } else if (outcome.reply is BuiltinTurnFailed) {
        // `AgentError(compaction)` уже опубликован компактором (Q9): ход
        // кончается `failed` без сообщения агента.
        reason = TurnEndReason.failed;
      } else {
        final text = (outcome.reply! as BuiltinText).text;
        final message = AssistantMessage(
          content: [TextContent(text)],
          model: _currentModel(),
          usage: const Usage(),
          stopReason: StopReason.stop,
          timestamp: now,
        );
        _publish(MessageStarted(_id, message: message));
        _publish(MessageDelta(_id, delta: text, partial: message));
        _publish(MessageEnded(_id, message: message));
        reason = TurnEndReason.completed;
      }
      _publish(TurnEnded(_id, reason: reason, usage: const Usage()));
      await _drainSubscribers();
      return TurnResult(reason: reason, usage: const Usage());
    } finally {
      stopSource.dispose();
      _cancelled = null;
      _stateWork = null;
      _running = false;
    }
  }
}
