// Сквозной e2e восстановления фоновых команд после сбоя агента (задача 2.19
// change `add-background-jobs`; design.md D17.1, D13.1, D13.4-D13.8; spec
// agent-sessions «Сирота завершается», «Процесс не жив», «Задача живого
// владельца не трогается»; agent-runtime «Фоновые команды сессии»).
//
// Почему: части восстановления проверены раздельно (ядро с `FakeProcessProbe`,
// `LocalProcessProbe` на процессах), а здесь они сходятся на настоящих
// процессах: процесс 1 (CLI со встроенным агентом) запускает `exec` в фоне,
// тест убивает его `SIGKILL`, процесс 2 (`-c -p`) открывает ту же сессию и
// должен опознать сироту, завершить её и доставить уведомление модели.
//
// Как работает: сценарная точка входа (`CliEntry.scriptedEmbedded`) передаёт
// настоящую пробу процессов по `CODELAB_E2E_PROCESS_PROBE=1` (задача 2.20;
// до неё тесты красные: проба не подключена, исход `unknown`, у владельца
// нет `ownerPid`). Синхронизация — опрос журнала и `pidfile` с крайним сроком,
// без пауз фиксированной длины. Уведомление проверяется по журналу: сообщение
// `origin: "job_notice"` пишется на том же `MessageEnded`, что ушло в контекст
// (D8, D17.1).
//
// Тег `scripted-only` на каждом тесте: файл не зависит от агента матрицы и
// идёт один раз — в `test:e2e:cli` (D5 change `add-cli-e2e-agent-matrix`).
// Только macOS и Linux: на Windows время старта процесса не читается
// (D13.1, Q6).
@Timeout(Duration(seconds: 180))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:test/test.dart';

import '../support/cli_process.dart';

const _windowsSkip =
    'время старта процесса не читается (D13.1, Q6): сирота не опознаётся';

/// Слова пользователя процесса 2: по ним `expect.lastMessage` сценария
/// доказывает, что последним сообщением запроса были слова, а не уведомление.
const _userWords = 'carry on after the crash';

const _recoveredPhrase = 'It was terminated during recovery.';
const _outputLostPhrase = 'Its output is no longer available.';

void main() {
  late Directory tmp;
  late Directory sessionsDir;
  late String home;
  late String project;
  late String pidfile;
  late String sleepArgs;
  final cliProcesses = <CliProcess>[];

  test('kernel сборки CLI готов', () async {
    await CliProcess.kernelOf(CliEntry.scriptedEmbedded);
  }, timeout: const Timeout(Duration(seconds: 240)));

  setUp(() {
    // Канонический путь: журнал хранит нормализованную папку (macOS: `/var`
    // — ссылка на `/private/var`).
    tmp = Directory(
      Directory.systemTemp
          .createTempSync('cli_job_recovery_')
          .resolveSymbolicLinksSync(),
    );
    home = '${tmp.path}/codelab';
    project = '${tmp.path}/project';
    sessionsDir = Directory('${tmp.path}/sessions');
    pidfile = '${tmp.path}/command.pid';
    Directory(home).createSync();
    Directory(project).createSync();
    sessionsDir.createSync();
    Process.runSync('/bin/chmod', ['700', home]);
    // Уникальная длительность: `ps` в уборке опознаёт именно команду теста.
    sleepArgs = 'sleep ${3000 + Random().nextInt(5000)}';
  });

  tearDown(() async {
    for (final process in cliProcesses) {
      process.kill(ProcessSignal.sigkill);
    }
    cliProcesses.clear();
    // Процесс команды — только если `pid` всё ещё принадлежит команде теста
    // (защита от переиспользованного `pid`, D17.1 «Уборка»).
    final pid = _readPid(pidfile);
    if (pid != null && !Platform.isWindows && _commandLine(pid) == sleepArgs) {
      Process.killPid(pid, ProcessSignal.sigkill);
    }
    tmp.deleteSync(recursive: true);
  });

  /// Окружение процесса CLI со сценарием модели [script].
  Map<String, String> env(String name, Map<String, Object?> script) {
    final path = '${tmp.path}/$name.json';
    File(path).writeAsStringSync(jsonEncode({'llm': script}));
    return {
      'HOME': '${tmp.path}/no-home',
      'CODELAB_HOME': home,
      'LANG': 'en_US.UTF-8',
      'CODELAB_E2E_SESSIONS_DIR': sessionsDir.path,
      'CODELAB_E2E_PERMISSION_MODE': 'bypass',
      'CODELAB_E2E_PROCESS_PROBE': '1',
      'CODELAB_E2E_LLM_SCRIPT': path,
    };
  }

  const model = {
    'provider': 'scripted',
    'modelId': 'scripted-1',
    'contextWindow': 32768,
  };

  /// Сценарий процесса 1: `exec` в фоне, затем ожидание отмены.
  Map<String, Object?> firstScript() => {
    'model': model,
    'steps': [
      {
        'reply': [
          {
            'toolCall': {
              'id': 'bg_1',
              'name': 'exec',
              'arguments': {
                'command': "echo \$\$ > '$pidfile'; exec $sleepArgs",
                'run_in_background': true,
              },
            },
          },
        ],
        'stopReason': 'toolUse',
      },
      {
        'expect': {
          'toolResult': {'toolCallId': 'bg_1'},
        },
        'waitForCancel': true,
      },
    ],
  };

  /// Сценарий процесса 2: слова пользователя последним сообщением запроса.
  Map<String, Object?> secondScript() => {
    'model': model,
    'steps': [
      {
        'expect': {
          'lastMessage': {'role': 'user', r'$textContains': _userWords},
        },
        'reply': [
          {'text': 'recovered'},
        ],
        'stopReason': 'stop',
      },
    ],
  };

  Future<CliProcess> startFirst() async {
    final process = await CliProcess.start(
      ['-C', project, '-p', 'start the command'],
      environment: env('first', firstScript()),
      entry: CliEntry.scriptedEmbedded,
    );
    cliProcesses.add(process);
    await process.closeStdin();
    return process;
  }

  /// Ждёт запись `job` `running` с `pid` из `pidfile` и `ownerPid` процесса 1;
  /// возвращает `jobId` и `pid` команды.
  Future<({String jobId, int commandPid})> waitRunning(CliProcess first) async {
    final commandPid = await _poll<int>(
      'pidfile $pidfile',
      () => _readPid(pidfile),
      first,
    );
    final running = await _poll<Map<String, Object?>>(
      'запись job running с pid $commandPid',
      () => [
        for (final r in readSessionJournal(sessionsDir))
          if (r['type'] == 'job' &&
              r['status'] == 'running' &&
              r['pid'] == commandPid)
            r,
      ].firstOrNull,
      first,
    );
    // Без пробы в точке входа (до задачи 2.20) `ownerPid` нет (D13.8).
    expect(
      running['ownerPid'],
      first.pid,
      reason: 'ownerPid записи running — pid процесса 1 (проба подключена)',
    );
    return (jobId: running['jobId']! as String, commandPid: commandPid);
  }

  Future<CliResult> runSecond() => CliProcess.run(
    ['-C', project, '-c', '-p', _userWords],
    environment: env('second', secondScript()),
    entry: CliEntry.scriptedEmbedded,
  );

  /// Процесс 1 убит `SIGKILL`; ждём его выход (иначе зомби, ложный
  /// `owner_alive`).
  Future<void> crashFirst(CliProcess first) async {
    first.kill(ProcessSignal.sigkill);
    await first.exitCode.timeout(const Duration(seconds: 30));
  }

  Map<String, Object?> lastJobRecord(String jobId) => [
    for (final r in readSessionJournal(sessionsDir))
      if (r['type'] == 'job' && r['jobId'] == jobId) r,
  ].last;

  List<String> noticeTexts(String jobId) => [
    for (final r in readSessionJournal(sessionsDir))
      if (r['type'] == 'message' &&
          r['origin'] == 'job_notice' &&
          r['jobId'] == jobId)
        jsonEncode(r['message']),
  ];

  test(
    'cli/background-job-recovery-killed: сирота после SIGKILL завершается, '
    'модель получает уведомление',
    () async {
      final first = await startFirst();
      final job = await waitRunning(first);
      await crashFirst(first);
      expect(_alive(job.commandPid), isTrue, reason: 'команда пережила агента');

      final second = await runSecond();
      expect(second.exitCode, 0, reason: '$second');
      await _pollUntil('команда не жива', () => !_alive(job.commandPid));

      final last = lastJobRecord(job.jobId);
      expect(last['status'], 'interrupted', reason: '$last');
      expect(last['recovery'], 'killed', reason: '$last');
      final notices = noticeTexts(job.jobId);
      expect(notices, hasLength(1));
      expect(notices.single, contains(_recoveredPhrase));
      expect(notices.single, contains(_outputLostPhrase));
    },
    tags: 'scripted-only',
    skip: Platform.isWindows ? _windowsSkip : null,
  );

  test(
    'cli/background-job-recovery-gone: процесса уже нет — исход gone без '
    'добавки',
    () async {
      final first = await startFirst();
      final job = await waitRunning(first);
      await crashFirst(first);
      Process.killPid(job.commandPid, ProcessSignal.sigkill);
      await _pollUntil(
        'команда не жива до процесса 2',
        () => !_alive(job.commandPid),
      );

      final second = await runSecond();
      expect(second.exitCode, 0, reason: '$second');

      final last = lastJobRecord(job.jobId);
      expect(last['status'], 'interrupted', reason: '$last');
      expect(last['recovery'], 'gone', reason: '$last');
      final notices = noticeTexts(job.jobId);
      expect(notices, hasLength(1));
      expect(notices.single, contains('stopped being tracked'));
      expect(notices.single, isNot(contains(_recoveredPhrase)));
      expect(notices.single, isNot(contains('It may still be running')));
    },
    tags: 'scripted-only',
    skip: Platform.isWindows ? _windowsSkip : null,
  );

  test(
    'cli/background-job-recovery-owner-alive: задача живого владельца не '
    'трогается',
    () async {
      final first = await startFirst();
      final job = await waitRunning(first);

      final second = await runSecond();
      expect(second.exitCode, 0, reason: '$second');

      expect(_alive(job.commandPid), isTrue, reason: 'команда жива');
      final last = lastJobRecord(job.jobId);
      expect(last['status'], 'running', reason: '$last');
      expect([
        for (final r in readSessionJournal(sessionsDir))
          if (r['type'] == 'job' &&
              r['jobId'] == job.jobId &&
              r['status'] == 'interrupted')
            r,
      ], isEmpty);
      expect(noticeTexts(job.jobId), isEmpty);
    },
    tags: 'scripted-only',
    skip: Platform.isWindows ? _windowsSkip : null,
  );
}

/// Крайний срок ожидания условий журнала и процессов.
const _deadline = Duration(seconds: 60);

/// Опрашивает [probe], пока он не вернёт не-`null`; крайний срок
/// [_deadline]. [watched] — процесс CLI: если он завершился раньше, ожидание
/// падает сразу с его выводом, а не по сроку.
Future<T> _poll<T extends Object>(
  String what,
  T? Function() probe,
  CliProcess watched,
) async {
  var exited = false;
  unawaited(watched.exitCode.then((_) => exited = true));
  final end = DateTime.now().add(_deadline);
  while (true) {
    final value = probe();
    if (value != null) {
      return value;
    }
    if (exited) {
      throw StateError(
        'процесс 1 завершился до появления: $what\n'
        'stdout:\n${watched.stdoutText}\nstderr:\n${watched.stderrText}',
      );
    }
    if (DateTime.now().isAfter(end)) {
      throw TimeoutException('не дождались: $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

/// Опрашивает [condition] до `true`; крайний срок [_deadline].
Future<void> _pollUntil(String what, bool Function() condition) async {
  final end = DateTime.now().add(_deadline);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) {
      throw TimeoutException('не дождались: $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

/// `pid` из [path]; `null`, пока файла нет или запись не дописана.
int? _readPid(String path) {
  final file = File(path);
  return file.existsSync()
      ? int.tryParse(file.readAsStringSync().trim())
      : null;
}

/// `kill -0`: процесс с этим `pid` существует (зомби тоже виден).
bool _alive(int pid) => Process.runSync('kill', ['-0', '$pid']).exitCode == 0;

/// Командная строка процесса (`ps -o args=`); пусто, если процесса нет.
String _commandLine(int pid) =>
    (Process.runSync('ps', ['-o', 'args=', '-p', '$pid']).stdout as String)
        .trim();
