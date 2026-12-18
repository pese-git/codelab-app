import 'dart:async';
import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:dart_tui/dart_tui.dart' as tea;
import 'package:codelab_embedded/codelab_embedded.dart'
    show EmbeddedAgentConfigException;

import '../exit_codes.dart';
import '../input/history.dart';
import '../render/sanitize.dart';
import '../repl/command_router.dart';
import '../repl/commands/commands.dart';
import '../repl/repl_command.dart';
import '../session_setup.dart';
import '../setup/setup_commands.dart';
import '../strings.dart';
import 'core/status_line.dart';
import 'core/tui_chrome.dart';
import 'core/tui_model.dart';
import 'core/tui_msg.dart';
import 'core/tui_update.dart' as core;
import 'core/tui_view.dart';
import 'tui_app.dart';
import 'tui_command_context.dart';
import 'tui_effects.dart';
import 'tui_input.dart';

/// Последовательности выключения режимов терминала, которые включает
/// `Program`: расширенные клавиши, мышь, фокус, bracketed paste, курсор,
/// альтернативный экран (§12.2.7, шаг 6).
const _restoreSequences =
    '\x1b[>4m\x1b[=0;1u'
    '\x1b[?1000l\x1b[?1002l\x1b[?1003l\x1b[?1006l\x1b[?1004l'
    '\x1b[?2004l\x1b[?25h\x1b[?1049l';

/// Запуск полноэкранного режима `codelab --ui tui`.
///
/// Почему: `Program` `dart_tui` владеет циклом событий и терминалом, но
/// подключение, открытие сессии, подписки на kit и гарантия восстановления
/// терминала — наши; так TUI-4 не зависит от версии пакета (§12.2.7, шаги
/// 1, 2, 6; design.md change `add-cli-tui`, D7).
///
/// Для чего: подключается и открывает сессию, как REPL (`openCliSession`,
/// `--model`/`--mode`); запускает `Program` с [TuiApp]; сессией и
/// подпиской на её ревизии владеет `TuiCommandContext` — через него же
/// идут клиентские команды (D10); первое сообщение отправляется сразу. После выхода — повторное восстановление терминала в
/// `finally`, последний ответ агента и статус-строка в обычном экране.
///
/// Как использовать: `await TuiRunner(...).run()` — код выхода: `0`
/// (`/exit`, Ctrl+D, двойной Ctrl+C), `1` (не удалось открыть сессию, три
/// ошибки ядра подряд, исключение адаптера) или код сигнала из [interrupt].
/// [programOptions] добавляются к опциям `Program` — тесты передают
/// `withInput`, `withOutput`, `withWindowSize`, `withoutSignalHandler`.
/// [onConnected] — обратный вызов после успешного подключения, до открытия
/// сессии (запись недавнего проекта, D6 change `share-recent-projects-store`).
/// Закрывает рабочее пространство вызывающий.
final class TuiRunner {
  TuiRunner({
    required ClientWorkspace workspace,
    required ConnectionProfile profile,
    required String cwd,
    required HistoryStore history,
    String? firstMessage,
    String? resume,
    bool continueLast = false,
    String? model,
    String? mode,
    Future<ConnectionProfile> Function(String id)? resolveProfile,
    Future<String> Function()? localFolder,
    bool unicode = true,
    bool color = true,
    IOSink? output,
    StringSink? errorOutput,
    List<tea.ProgramOption> programOptions = const [],
    Duration cancelGrace = const Duration(seconds: 2),
    DateTime Function()? clock,
    SecretSource? tokenSource,
    Stream<List<int>>? input,
    SetupCommands? setup,
    Future<void> Function()? onConnected,
  }) : _workspace = workspace,
       _profile = profile,
       _cwd = cwd,
       _history = history,
       _firstMessage = firstMessage,
       _resume = resume,
       _continueLast = continueLast,
       _model = model,
       _mode = mode,
       _resolveProfile = resolveProfile,
       _localFolder = localFolder,
       _unicode = unicode,
       _color = color,
       _output = output ?? stdout,
       _errorOutput = errorOutput ?? stderr,
       _programOptions = [
         // Общий поток stdin: мастер первого запуска читал тот же терминал, и
         // второй `listen` на `io.stdin` невозможен (D15, D16).
         if (input != null) tea.withInput(input),
         ...programOptions,
       ],
       _setup = setup,
       _onConnected = onConnected,
       _cancelGrace = cancelGrace,
       _tokenSource = tokenSource,
       _clock = clock ?? DateTime.now;

  final ClientWorkspace _workspace;
  final ConnectionProfile _profile;

  /// Источник токена профиля для текста отказа по токену
  /// (`describeStartFailure`).
  final SecretSource? _tokenSource;
  final String _cwd;
  final HistoryStore _history;
  final String? _firstMessage;
  final String? _resume;
  final bool _continueLast;
  final String? _model;
  final String? _mode;
  final Future<ConnectionProfile> Function(String id)? _resolveProfile;
  final Future<String> Function()? _localFolder;
  final bool _unicode;
  final bool _color;
  final IOSink _output;
  final StringSink _errorOutput;
  final List<tea.ProgramOption> _programOptions;
  final Duration _cancelGrace;
  final DateTime Function() _clock;

  final SetupCommands? _setup;

  /// Вызывается один раз после успешного `connect` и до `openCliSession`
  /// (change `share-recent-projects-store`, D6): запуск действительно начался,
  /// а загрузка сессии (`--resume`, `--continue`) ещё не делалась, поэтому
  /// запись папки не зависит от её исхода. Не должен бросать: исключение
  /// стало бы «cannot start the agent» (хост гасит сбой внутри).
  final Future<void> Function()? _onConnected;

  final _router = CommandRouter(replCommands);
  TuiCommandContext? _context;
  tea.Program? _program;

  SessionHandle? get _handle => _context?.attached;

  /// Код выхода; первый заданный побеждает (сигнал раньше `QuitMsg`).
  int? _code;

  /// Сигнал процесса: код [code], идущий ход отменяется после выхода из
  /// цикла (`143` — SIGTERM).
  Future<void> interrupt(int code) async {
    _code ??= code;
    _program?.quit();
  }

  Future<int> run() async {
    final entries = await _loadHistory();
    final SessionHandle handle;
    try {
      await _workspace.connect(_profile, projectDirectory: _cwd);
      await _onConnected?.call();
      handle = await openCliSession(
        _workspace,
        _cwd,
        resume: _resume,
        last: _continueLast,
      );
      await applyConfigFlag(handle, 'model', _model);
      await applyConfigFlag(handle, 'mode', _mode);
    } on EmbeddedAgentConfigException {
      // Ошибка использования (`64`), как в `-p`: текст печатает `runCodelab`.
      rethrow;
    } on Object catch (error) {
      _errorOutput.writeln(
        sanitizeTerminalText(
          error is SessionSetupError
              ? 'codelab: ${error.message}'
              : 'codelab: cannot start the agent ${describeProfile(_profile)}: '
                    '${await describeStartFailure(error, _profile, tokenSource: _tokenSource)}',
        ),
      );
      return failureExit;
    }

    final effects = TuiEffects(
      session: () => _context!.session,
      history: _history,
      onQuit: (code) => _code ??= code,
      runCommand: _runCommand,
      // Мастер и экран настроек живут в контексте: он держит единственную
      // подписку на `flow.states` и порт записи (D17, D21).
      wizardEvent: (event, id) => _context?.wizardEvent(event, overlayId: id),
      applySetting: (id, key, raw, layer, explicit) async => _context
          ?.applySettingFor(id, key, raw, layer, explicitLayer: explicit),
    );
    // Команда может ждать чтения profiles.json, пока пользователь уже
    // набирает следующую строку. Проверяем текущее состояние композера.
    var hasDraft = false;
    final app = TuiApp(
      reduce: (model, msg) {
        final result = core.reduce(model, msg);
        final composer = result.$1.composer;
        hasDraft = !composer.isEmpty || composer.draft.isNotEmpty;
        return result;
      },
      model: TuiModel.initial(
        profile: _profile.id,
        size: _initialSize(),
        history: entries,
        unicode: _unicode,
        color: _color,
        cwd: _cwd,
        commands: replCommands,
      ),
      input: TuiInput(),
      effects: effects,
      unicode: _unicode,
      clock: _clock,
    );
    final program = tea.Program(
      options: [tea.withAltScreen(), tea.withFps(60), ..._programOptions],
    );
    _program = program;

    // `run` ставит `Program` в рабочее состояние до первого `await`, поэтому
    // сообщения, отправленные сразу после вызова, не теряются (§12.2.7,
    // шаг 2).
    final done = program.run(app);
    final context = TuiCommandContext(
      workspace: _workspace,
      profile: _profile,
      cwd: _cwd,
      send: (msg) => program.send(DomainMsg(msg)),
      onExit: (code) {
        _code ??= code;
        program.quit();
      },
      resolveProfile: _resolveProfile,
      localFolder: _localFolder,
      hasDraft: () => hasDraft,
      tokenSource: _tokenSource,
      clock: _clock,
      setup: _setup,
    )..attach(handle);
    _context = context;
    // Исход хода, которого не видно из транскрипта: отмена и сбой без
    // заметки kit — строкой клиента, как в REPL (spec codelab-cli «Рендер
    // хода в REPL»).
    final outcomes = _workspace.promptOutcomes.listen((outcome) {
      final current = _handle;
      if (current == null || outcome.sessionId != current.id) {
        return;
      }
      switch (outcome) {
        case PromptCompleted(:final turn)
            when turn.stopReason == StopReason.cancelled:
          _note(turnCancelled);
        case PromptFailed(:final error) when !_endsWithErrorNotice(current):
          _note(turnFailed(describeFailure(error)));
        case _:
          break;
      }
    });
    if (_firstMessage case final text? when text.trim().isNotEmpty) {
      unawaited(
        handle
            .send(text)
            .then<void>(
              (_) {},
              onError: (Object error) =>
                  _note('codelab: ${describeFailure(error)}'),
            ),
      );
    }

    TuiModel? last;
    try {
      final result = await done;
      if (result is TuiApp) {
        last = result.model;
        // Три ошибки ядра подряд уже дали код 1 (`TuiApp`); ошибка
        // печатается после восстановления терминала.
        if (result.lastError case final error? when _code == failureExit) {
          _errorOutput.writeln(
            sanitizeTerminalText('codelab: the screen failed: $error'),
          );
        }
      }
    } on Object catch (error) {
      _code ??= failureExit;
      _errorOutput.writeln(
        sanitizeTerminalText('codelab: the screen failed: $error'),
      );
    } finally {
      await context.close();
      await outcomes.cancel();
      _restoreTerminal();
    }
    await _cancelRunningTurn();
    _printSummary(last);
    await _output.flush();
    return _code ?? okExit;
  }

  /// Вывод выхода из TUI в обычный экран: последний ответ и статус-строка
  /// остаются в scrollback.
  void _printSummary(TuiModel? model) {
    final view = _handle?.current;
    if (view == null) {
      return;
    }
    final answer = view.transcript.whereType<AgentTextItem>().lastOrNull;
    if (answer != null) {
      _output.writeln(sanitizeTerminalText(answer.text).trimRight());
    }
    if (model != null) {
      _output.writeln(
        statusLine(
          statusInfoOf(model, TuiChrome(now: _clock())),
          model.size.columns,
        ),
      );
    }
  }

  /// Повторяет выключение режимов поверх `Program`: повтор безвреден, а
  /// TUI-4 не зависит от версии пакета (§12.2.7, шаг 6).
  void _restoreTerminal() {
    _output.write(_restoreSequences);
    try {
      if (stdin.hasTerminal) {
        stdin
          ..echoMode = true
          ..lineMode = true;
      }
    } on StdinException {
      // Терминала уже нет: восстанавливать нечего.
    }
  }

  /// Выход во время хода: отмена и ответ агента ждутся не дольше
  /// `cancelGrace`, как в REPL (design.md change `add-codelab-cli`, D13).
  Future<void> _cancelRunningTurn() async {
    final handle = _handle;
    if (handle == null) {
      return;
    }
    final status = handle.current.status;
    if (status != SessionStatusView.running &&
        status != SessionStatusView.cancelling) {
      return;
    }
    final done = _workspace.promptOutcomes.firstWhere(
      (outcome) => outcome.sessionId == handle.id && outcome is! PromptQueued,
    );
    try {
      await Future.wait<Object?>([
        handle.cancel(),
        done,
      ]).timeout(_cancelGrace, onTimeout: () => const []);
    } on Object {
      // Ход мог закончиться между выходом и отменой: отменять нечего.
    }
  }

  /// Строка с `/`: команда агента уходит промптом, клиентская — теми же
  /// `ReplCommand`, что в REPL, через `TuiCommandContext` (D10).
  Future<void> _runCommand(String line) async {
    final context = _context!;
    switch (_router.route(
      line,
      agentCommands: context.attached?.current.agentCommands ?? const [],
    )) {
      case PromptRoute(:final text) || AgentPromptRoute(:final text):
        await context.session.send(text);
      case UnknownCommandRoute(:final name):
        _note(unknownCommand(name));
      case ClientCommandRoute(:final command, :final args):
        await _run(command, context, args);
    }
  }

  /// Ошибка команды — заметкой, как в REPL; цикл экрана не падает.
  Future<void> _run(
    ReplCommand command,
    ReplContext context,
    List<String> args,
  ) async {
    try {
      await command.run(context, args);
    } on Object catch (error) {
      context.say('codelab: ${describeFailure(error)}');
    }
  }

  void _note(String text) => _program?.send(DomainMsg(NoteMsg(text)));

  /// Заметку об ошибке хода kit уже показал транскриптом.
  static bool _endsWithErrorNotice(SessionHandle handle) =>
      switch (handle.current.transcript.lastOrNull) {
        NoticeItem(kind: NoticeKind.error) => true,
        _ => false,
      };

  TerminalSize _initialSize() {
    try {
      if (stdout.hasTerminal) {
        return TerminalSize(
          columns: stdout.terminalColumns,
          rows: stdout.terminalLines,
        );
      }
    } on StdoutException {
      // Размер придёт сообщением `WindowSizeMsg`.
    }
    return const TerminalSize(columns: 80, rows: 24);
  }

  Future<List<String>> _loadHistory() async {
    try {
      return await _history.load();
    } on Object catch (error) {
      _errorOutput.writeln(
        sanitizeTerminalText('codelab: cannot read the history: $error'),
      );
      return const [];
    }
  }
}
