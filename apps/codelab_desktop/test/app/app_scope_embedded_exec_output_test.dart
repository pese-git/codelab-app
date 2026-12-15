@TestOn('vm')
library;

// Вывод команд встроенного агента в ленте (задача 4.3 change
// `show-embedded-exec-output`; agent-workbench-ui «Вывод команд встроенного
// агента», оба сценария; design.md D3, D8).
//
// Проверяется проводка целиком: сценарный агент с `execThroughClient: true`
// (шов `createCodeLabRootScope(embeddedOpener:)`, `scriptedEmbeddedAgentOpener`
// — только в тестах, не в `lib/`, `AGENTS.md` §5), настоящий резолвер scope с
// раннером хоста, настоящие процессы `sh`, затем строки ленты
// `state.transcriptRows`. Ожидание — по условию: по потоку состояния Cubit
// (`_until`) и по циклу со сроком без `Future.delayed` (`_diesSoon`,
// `docs/architecture/testing.md`); склейка публикаций (100 мс) идёт по
// реальным таймерам. Остановка фоновой команды — нажатие «Stop» строки
// (`row.onStop`, шов UI -> `stopBackgroundJob` -> `_codelab/background/kill`).
//
// Команды POSIX (`sh`, `sleep`); на хосте Windows агент исполняет команды
// локально (D13), и тест там пропускается.

import 'dart:async';
import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show SessionId, ToolCallId;
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_core/codelab_client_core.dart'
    show ClientWorkspace;
import 'package:codelab_desktop/app/app_scope.dart';
import 'package:codelab_desktop/features/workbench/application/shell_cubit.dart';
import 'package:codelab_embedded/codelab_embedded.dart' show LogLevel, Logger;
import 'package:codelab_embedded/testing.dart';
import 'package:codelab_ui/codelab_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_recent_projects_store.dart';
import '../support/start_agent.dart';
import '../support/test_app_scope.dart';

/// Журнал агента с записью событий: по `acp.session.execution` видно, куда
/// агент направил команду (`client` — терминал клиента, `local` — на хосте).
final class _RecordingLogger implements Logger {
  final events = <({String event, Map<String, Object?> fields})>[];

  @override
  bool isEnabled(LogLevel level) => true;

  @override
  void log(
    LogLevel level,
    String event, {
    Map<String, Object?> fields = const {},
    Object? error,
    StackTrace? stack,
  }) => events.add((event: event, fields: fields));

  /// Куда агент направил команды (`exec`: `client` или `local`).
  List<Object?> get execRoutes => [
    for (final e in events)
      if (e.event == 'acp.session.execution') e.fields['exec'],
  ];
}

Map<String, Object?> _exec(String id, Map<String, Object?> arguments) => {
  'reply': [
    {
      'toolCall': {'id': id, 'name': 'exec', 'arguments': arguments},
    },
  ],
};

Map<String, Object?> _text(String text) => {
  'reply': [
    {'text': text},
  ],
};

/// Ждёт, пока [condition] (зависит только от состояния [shell]) станет
/// истинной: проверка сразу, затем по потоку состояния, со сроком 20 с.
Future<void> _until(CodeLabShellCubit shell, bool Function() condition) async {
  if (condition()) return;
  try {
    await shell.stream
        .firstWhere((_) => condition())
        .timeout(const Duration(seconds: 20));
  } on TimeoutException {
    fail('condition was not reached in 20 s');
  }
}

bool _alive(int pid) => Process.runSync('kill', ['-0', '$pid']).exitCode == 0;

/// Ждёт исчезновения [pid] не дольше 5 с (образец `_diesSoon` в
/// `codelab_embedded/test/host_process_launcher_test.dart`): цикл со сроком и
/// настоящим вводом-выводом вместо `Future.delayed`.
Future<bool> _diesSoon(int pid) async {
  final watch = Stopwatch()..start();
  while (_alive(pid)) {
    if (watch.elapsed > const Duration(seconds: 5)) return false;
    await Directory.systemTemp.stat();
  }
  return true;
}

/// Читает pid потомка из файла, как только он появится (срок 10 с).
Future<int> _waitForPid(File file) async {
  final watch = Stopwatch()..start();
  while (true) {
    if (watch.elapsed > const Duration(seconds: 10)) {
      throw TimeoutException('pid file did not appear', watch.elapsed);
    }
    if (file.existsSync()) {
      final text = file.readAsStringSync().trim();
      if (text.isNotEmpty) return int.parse(text);
    }
    await file.parent.stat();
  }
}

void main() {
  final skip = Platform.isWindows ? 'sh недоступен на Windows' : null;

  late Directory temp;
  late Directory project;
  late _RecordingLogger agentLog;
  late ClientWorkspace workspace;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    agentLog = _RecordingLogger();
    temp = Directory.systemTemp.createTempSync('codelab_app_exec_output_');
    project = Directory('${temp.path}/project')..createSync();
    addTearDown(() => temp.deleteSync(recursive: true));
  });

  Future<CodeLabShellCubit> connected(List<Map<String, Object?>> steps) async {
    final scope = createCodeLabRootScope(
      transportFactory: FakeAcpTransport.new,
      embeddedOpener: scriptedEmbeddedAgentOpener(
        llm: {'steps': steps},
        codelabHome: '${temp.path}/home',
        permissionMode: 'bypass',
        execThroughClient: true,
        logger: agentLog,
      ),
      directoryExists: (_) async => true,
      logDirectoryPath: temp.path,
      recentProjectsStore: FakeRecentProjectsStore(),
    );
    // Закрытие scope завершает и фоновые процессы раннера хоста.
    addTearDown(closeCodeLabRootScopeInTest);
    workspace = scope.resolve<ClientWorkspace>();
    final shell = scope.resolve<CodeLabShellCubit>();
    await shell.selectProject(project.path);
    await shell.startWith();
    expect(shell.state.connectionStatus, CodeLabConnectionStatus.connected);
    await shell.createSession();
    return shell;
  }

  List<CodeLabToolCallRow> calls(CodeLabShellCubit shell) =>
      shell.state.transcriptRows.whereType<CodeLabToolCallRow>().toList();

  List<String> lines(CodeLabToolCallRow row) => [
    for (final t in row.terminals) ...t.lines,
  ];

  test('an ordinary command: the «Running» block with the live tail under '
      'the call row, then the result text («Обычная команда»)', () async {
    final shell = await connected([
      _exec('call_1', {'command': 'echo one; sleep 3; echo two'}),
      _text('finished'),
    ]);

    final turn = shell.submitPrompt('run it');
    await _until(
      shell,
      () =>
          calls(shell).isNotEmpty &&
          calls(shell).single.terminals.isNotEmpty &&
          calls(shell).single.terminals.single.running &&
          lines(calls(shell).single).contains('one'),
    );
    final live = calls(shell).single;
    expect(live.status, CodeLabToolCallStatus.running);
    expect(live.terminals.single.title, 'Running');

    await turn;
    await _until(shell, () => !shell.state.isPromptSubmitting);
    final done = calls(shell).single;
    expect(done.status, CodeLabToolCallStatus.succeeded);
    // «Обычная команда»: блок «Running» был (проверено выше) и пропал с
    // концом команды, а результат — в тексте строки. `every` на пустом списке
    // прошёл бы и без блока, поэтому пропажу и текст проверяем явно.
    expect(done.terminals, isEmpty);
    expect(done.output.join('\n'), allOf(contains('one'), contains('two')));
    // Команда шла через терминал клиента, а не на хосте агента.
    expect(agentLog.execRoutes, ['client']);
  }, skip: skip);

  test('a background command after the turn: one «Done» row with the '
      '«Running» block and the live tail («Фоновая команда после ответа '
      'агента»)', () async {
    final shell = await connected([
      _exec('call_bg', {
        'command': 'echo tick; sleep 600',
        'run_in_background': true,
      }),
      _text('Started'),
    ]);

    await shell.submitPrompt('start it');
    await _until(shell, () => !shell.state.isPromptSubmitting);
    await _until(
      shell,
      () =>
          calls(shell).isNotEmpty &&
          calls(shell).single.terminals.isNotEmpty &&
          lines(calls(shell).single).contains('tick'),
    );

    final row = calls(shell).single;
    expect(row.status, CodeLabToolCallStatus.succeeded);
    expect(row.terminals.single.title, 'Running');
    expect(row.terminals.single.running, isTrue);
    expect(agentLog.execRoutes, ['client']);

    // Следующий шаг сценария: пользователь нажимает «Stop» в строке; агент
    // убивает задачу, `exit` приходит сигналом, хвост `tick` сохраняется.
    expect(row.onStop, isNotNull);
    // Тот же запрос, что шлёт кнопка (`row.onStop` зовёт его через
    // `unawaited`), но с ожиданием ответа агента на `_codelab/background/kill`:
    // иначе тест кончился бы раньше ответа, а закрытие scope оборвало бы
    // запрос и записало ложное предупреждение диагностики. Сбой агента здесь
    // упал бы тестом с настоящим текстом ошибки.
    // Id вызова — id модели (`call_bg`), а не id строки ленты (`row.id`).
    await workspace.stopBackgroundJob(
      SessionId(shell.state.activeSessionId!),
      ToolCallId('call_bg'),
    );
    await _until(
      shell,
      () =>
          calls(shell).single.terminals.isNotEmpty &&
          !calls(shell).single.terminals.single.running,
    );
    final stopped = calls(shell).single;
    expect(stopped.terminals.single.title, startsWith('Terminated by SIG'));
    expect(lines(stopped), contains('tick'));
    expect(stopped.onStop, isNull);
  }, skip: skip);

  test('closing the root scope kills the background command and its child '
      'process', () async {
    final pidFile = File('${temp.path}/child.pid');
    final shell = await connected([
      _exec('call_bg', {
        'command': 'sleep 600 & echo \$! > ${pidFile.path}; echo tick; wait',
        'run_in_background': true,
      }),
      _text('Started'),
    ]);

    await shell.submitPrompt('start it');
    await _until(
      shell,
      () =>
          calls(shell).isNotEmpty &&
          calls(shell).single.terminals.isNotEmpty &&
          lines(calls(shell).single).contains('tick'),
    );
    final childPid = await _waitForPid(pidFile);
    expect(_alive(childPid), isTrue);
    // Страховка: потомок не должен пережить тест, даже если проверка упадёт.
    addTearDown(() => Process.killPid(childPid, ProcessSignal.sigkill));

    await closeCodeLabRootScopeInTest();

    expect(await _diesSoon(childPid), isTrue);
  }, skip: skip);
}
