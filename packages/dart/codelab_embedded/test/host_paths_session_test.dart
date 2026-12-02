import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:codelab_embedded/codelab_embedded.dart';
import 'package:codelab_embedded/testing.dart';
import 'package:test/test.dart';

import 'support/acp_client.dart';

/// Сквозная проверка путей хоста во встроенном агенте (design.md change
/// `unify-host-paths`, D6, D7, D9, D14; задача 3.3).
///
/// Почему: сервер, окружение и журнал раньше вместе работали с путями ОС как
/// с путями ядра, и на Windows `read`/`write` относительного пути не
/// доходили до диска. Здесь вся цепочка идёт на настоящем `LocalExecutionEnv`
/// сценарного открывателя: `cwd` — временный каталог в форме ОС как есть
/// (на Windows с буквой диска и `\`).
///
/// Что проверяется: файл записан на диск; `ToolCallLocation.path` и
/// `SessionInfo.cwd` — в форме ОС; слаг журнала — от пути ядра (`/c/...`).
/// На Linux тест подтверждает, что POSIX не сломан; на Windows он красный до
/// 3.4 (и, по чтению кода, до 2.2) и закрывает всю цепочку.
void main() {
  final windows = Platform.isWindows;
  final hostPaths = windows ? HostPaths.windows : HostPaths.posix;

  late Directory temp;
  late Directory project;
  late String sessionsDir;
  late RecordingLogger logger;
  EmbeddedAgent? agent;
  TestAcpClient? client;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('codelab_host_paths_');
    // Форма ОС как есть: без `resolveSymbolicLinksSync` (на macOS `/var` —
    // ссылка, на Windows короткие имена 8.3 — сервер канонизирует сам).
    project = Directory('${temp.path}${Platform.pathSeparator}proj')
      ..createSync();
    sessionsDir = '${temp.path}${Platform.pathSeparator}sessions';
    logger = RecordingLogger();
  });

  tearDown(() async {
    await client?.close();
    await agent?.dispose();
    agent = client = null;
    temp.deleteSync(recursive: true);
  });

  /// Корень сессии, как его видит сервер: `realpath` каталога запуска.
  String canonicalRoot() => project.resolveSymbolicLinksSync();

  /// Строка пути в форме ОС; на Windows регистр сегментов и буквы диска
  /// зависит от `realpath` и от клиента, поэтому сравнение без регистра
  /// (D14: клиент сравнивает пути `p.windows`).
  Matcher samePathAs(String expected) => windows
      ? predicate<Object?>(
          (actual) =>
              actual is String &&
              actual.replaceAll('/', r'\').toLowerCase() ==
                  expected.replaceAll('/', r'\').toLowerCase(),
          'is the host path $expected',
        )
      : equals(expected);

  Map<String, Object?> toolStep(String id, String name, Object arguments) => {
    'reply': [
      {
        'toolCall': {'id': id, 'name': name, 'arguments': arguments},
      },
    ],
  };

  test('read and write of a relative path, session/list and the journal '
      'slug in the host form', () async {
    File(
      '${project.path}${Platform.pathSeparator}in.txt',
    ).writeAsStringSync('marker-in');
    final opener = scriptedEmbeddedAgentOpener(
      llm: {
        'steps': [
          toolStep('call_w', 'write', {'path': 'out.txt', 'content': 'data'}),
          toolStep('call_r', 'read', {'path': 'in.txt'}),
          {
            'reply': [
              {'text': 'done'},
            ],
          },
        ],
      },
      codelabHome: '${temp.path}${Platform.pathSeparator}home',
      permissionMode: 'bypass',
      sessionsDir: sessionsDir,
      logger: logger,
    );
    agent = await opener(cwd: project.path, hostProfile: 'embedded-cli');
    client = TestAcpClient(agent!.clientTransport);
    await client!.start();
    await client!.initialize();
    final sessionId = await client!.newSession(project.path);

    final stop = await client!.prompt(sessionId, 'write then read');

    expect(stop, 'end_turn');
    // Файл записан на диск, а не в путь вроде `\c\proj\out.txt`.
    expect(
      File(
        '${project.path}${Platform.pathSeparator}out.txt',
      ).readAsStringSync(),
      'data',
    );
    expect(client!.lastUpdateOf('call_w')['status'], 'completed');
    expect(client!.lastUpdateOf('call_r')['status'], 'completed');
    expect('${client!.lastUpdateOf('call_r')}', contains('marker-in'));

    // `ToolCallLocation.path` — в форме ОС (D6, D14).
    final root = canonicalRoot();
    final sep = Platform.pathSeparator;
    for (final (id, name) in [('call_w', 'out.txt'), ('call_r', 'in.txt')]) {
      final locations = [
        for (final update in client!.updates)
          if (update['toolCallId'] == id)
            for (final location
                in (update['locations'] as List?) ?? const <Object?>[])
              (location as Map)['path'],
      ];
      expect(locations, isNotEmpty, reason: '$id has no locations');
      expect(locations, everyElement(samePathAs('$root$sep$name')));
    }
    if (windows) {
      // Буква диска есть, путь ядра `/c/...` клиенту не уходит.
      expect(client!.updates.map((u) => '$u').join(), isNot(contains('"/c/')));
    }

    // `SessionInfo.cwd` (`session/list`) — в форме ОС, как у `cwd` запроса.
    final listed = await client!.call('session/list', {});
    final sessions = (listed['sessions']! as List).cast<Map>();
    expect(sessions, hasLength(1));
    expect(sessions.single['cwd'], samePathAs(root));
    if (windows) {
      expect(sessions.single['cwd'], matches(RegExp(r'^[A-Za-z]:\\')));
    }

    // Слаг журнала — от пути ядра (`cwdSlug` ядра принимает только его).
    final core = switch (hostPaths.toCore(root)) {
      Ok(:final value) => value,
      Err(:final error) => fail('toCore($root) refused: ${error.reason}'),
    };
    final slugDir = Directory('$sessionsDir$sep${cwdSlug(core)}');
    expect(slugDir.existsSync(), isTrue, reason: 'journal dir ${slugDir.path}');
    expect(
      slugDir.listSync().whereType<File>().where(
        (f) => f.path.endsWith('$sessionId.jsonl'),
      ),
      hasLength(1),
    );
  });
}
