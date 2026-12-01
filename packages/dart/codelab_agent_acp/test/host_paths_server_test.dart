import 'dart:convert';
import 'dart:typed_data';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show JsonRpcError, JsonRpcRequest, JsonRpcResponse;
import 'package:codelab_agent_acp/codelab_agent_acp.dart';
import 'package:codelab_agent_acp/src/acp_client_env.dart';
import 'package:codelab_agent_acp/src/event_projection.dart' show acpDiff;
import 'package:codelab_agent_acp/src/session_paths.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart' show RecordingLogger;
import 'package:test/test.dart';

import 'support/client_channel.dart';
import 'support/host_paths_harness.dart';
import 'support/server_harness.dart'
    show JournalStore, ResponseParts, TestClient;

/// agent-acp-server: граница «путь хоста ↔ путь ядра» ACP-сервера (задачи
/// 2.1, 2.3, 2.5 change `unify-host-paths`; design.md D6, D7, D10, D14).
///
/// Тесты идут на любой ОС: сервер получает `hostPaths: HostPaths.windows`
/// шовом, а файлы и каталоги — `MemoryExecutionEnv` в путях ядра (`/c/proj`),
/// поэтому ОС процесса ничего не решает.
///
/// Красные до задач 2.2, 2.4, 2.6: `AcpServerConfig.hostPaths` и параметр
/// `hostPaths` у `AcpClientExecutionEnv` ещё не существуют.
///
/// Инвентаризация исходящих путей (задача 2.3) — поля, которые сервер этого
/// пакета отправляет клиенту, и тест каждого вида:
///
/// | Поле | Место в коде | Тест |
/// |---|---|---|
/// | `ToolCallLocation.path` в `tool_call` | `event_projection.dart` `acpLocations` | «исходящие пути в форме хоста» |
/// | `Diff.path` в `tool_call`/`tool_call_update` | `event_projection.dart` `acpDiff` | то же |
/// | `locations` и `Diff.path` в `session/request_permission` | `acp_permission_gate.dart` | то же и «регистр буквы диска» |
/// | `locations` и `Diff.path` при повторе `session/load` | `replay.dart` | «повтор истории» |
/// | `SessionInfo.cwd` в `session/list` | `agent_server.dart` `_sessionList` | «две записи одной папки» |
/// | `fs/read_text_file.path`, `fs/write_text_file.path` | `acp_client_env.dart` | «файлы и команды через клиента» |
/// | `terminal/create.cwd` | `acp_client_env.dart` | то же |
///
/// Расширения `_codelab/*` этого пакета (`_codelab/session/usage`,
/// `_codelab/session/usage/ledger`, `_meta.codelab.*` — `usage_accounting.dart`,
/// `subagent_chain.dart`, `acp_permission_gate.dart`) путей файловой системы не
/// несут: `_meta.codelab.subagent.path` — цепочка id потомков, не путь. Полей
/// `cwd` и путей spill в проекции расширений нет, поэтому отдельных тестов
/// расширений нет. Не переводятся и тексты, в которых путь — часть строки
/// (`title`, `rawInput`, `rawOutput`, текст результата): это данные модели,
/// спецификация их не касается.
void main() {
  // `C:\proj`; в коде Dart `\` — обычный символ в raw-строке.
  const winRoot = r'C:\proj';

  group('умолчание POSIX', () {
    late HostPathsHarness h;

    setUp(() async {
      h = await HostPathsHarness.start();
      await h.initialize();
    });

    tearDown(() => h.dispose());

    test('C:\\proj is -32602, /work/demo opens a session as is', () async {
      final windows = await h.sessionNew(winRoot);
      final posix = await h.sessionNew('/work/demo');

      expect(windows.errorCode, -32602);
      expect(windows.error?.message, 'cwd must be an absolute path');
      expect(posix.errorCode, isNull);
      expect(h.runtime.specs.single.cwd, '/work/demo');
    });
  });

  group('cwd Windows на Windows-хосте', () {
    late HostPathsHarness h;
    late List<String> envCalls;

    /// Фабрика `localEnv`: запоминает `cwd`, каталог `/c/proj` существует.
    ExecutionEnv localEnv(String cwd) {
      envCalls.add(cwd);
      return _DirEnv('/c/proj');
    }

    setUp(() async {
      envCalls = [];
      h = await HostPathsHarness.start(
        hostPaths: HostPaths.windows,
        localEnv: localEnv,
      );
      await h.initialize();
    });

    tearDown(() => h.dispose());

    /// Вызовы фабрики без пробного `/` при создании сервера (D6).
    List<String> envCwds() => [
      for (final cwd in envCalls)
        if (cwd != '/') cwd,
    ];

    test('session/new passes the core path to runtime and localEnv', () async {
      final response = await h.sessionNew(winRoot);

      expect(response.errorCode, isNull);
      expect(h.runtime.specs.single.cwd, '/c/proj');
      expect(envCwds(), isNotEmpty);
      expect(envCwds().toSet(), {'/c/proj'});
    });

    test('session/load and session/list translate the cwd', () async {
      final load = await h.client.request('session/load', {
        'sessionId': '01JB8Q2W6R9T3M5K7N1P4X8Z0C',
        'cwd': winRoot,
        'mcpServers': <Object?>[],
      });
      final list = await h.client.request('session/list', {'cwd': 'c:/proj'});

      // Сессии с таким id нет: важно, какой `cwd` дошёл до рантайма.
      expect(load.errorCode, -32002);
      expect(h.runtime.loads, ['/c/proj']);
      expect(list.errorCode, isNull);
      expect(h.runtime.lists, ['/c/proj']);
    });

    /// `cwd` → (сообщение `-32602`, причина в логе `acp.cwd.rejected`).
    final rejections = <(String, String, String)>[
      ('/c/proj', 'cwd must be an absolute path', 'rootRelative'),
      ('C:proj', 'cwd must be an absolute path', 'driveRelative'),
      ('demo', 'cwd must be an absolute path', 'notAbsolute'),
      (
        r'\\server\share\proj',
        'cwd is not supported: UNC and device paths',
        'unc',
      ),
      (r'\\?\C:\proj', 'cwd is not supported: UNC and device paths', 'device'),
      (
        r'C:\proj\nul',
        'cwd is not supported: invalid Windows path segment',
        'invalidSegment',
      ),
    ];

    test('rejected cwd: -32602, no session, no localEnv, log without the '
        'path', () async {
      for (final (cwd, message, reason) in rejections) {
        final response = await h.sessionNew(cwd);

        expect(response.errorCode, -32602, reason: cwd);
        expect(response.error?.message, message, reason: cwd);
        final record = h.logs('acp.cwd.rejected').last;
        expect(record.fields['method'], 'session/new', reason: cwd);
        expect(record.fields['reason'], reason, reason: cwd);
        expect(
          '${record.fields['request_id']}',
          '${response.id.toJsonValue()}',
          reason: cwd,
        );
        // Путь клиента — непроверенная строка: в лог он не пишется (D10).
        expect(
          [for (final v in record.fields.values) '$v'].join('|'),
          isNot(anyOf(contains('server'), contains('share'), contains(cwd))),
          reason: cwd,
        );
      }

      expect(h.logs('acp.cwd.rejected'), hasLength(rejections.length));
      expect(h.runtime.specs, isEmpty);
      expect(envCwds(), isEmpty);
    });

    test(
      'session/list with C:proj: -32602, listSessions is not called',
      () async {
        final response = await h.client.request('session/list', {
          'cwd': 'C:proj',
        });

        expect(response.errorCode, -32602);
        expect(response.error?.message, 'cwd must be an absolute path');
        expect(h.runtime.lists, isEmpty);
        final record = h.logs('acp.cwd.rejected').single;
        expect(record.fields['method'], 'session/list');
        expect(record.fields['reason'], 'driveRelative');
        expect(
          '${record.fields['request_id']}',
          '${response.id.toJsonValue()}',
        );
      },
    );
  });

  group('realpath существующего cwd не удался', () {
    test(
      '-32602 cannot resolve real path, createSession is not called',
      () async {
        final h = await HostPathsHarness.start(
          hostPaths: HostPaths.windows,
          localEnv: (_) => _DirEnv(
            '/c/proj',
            resolved: const Err(
              FileError(FileErrorCode.unsupported, '/c/proj'),
            ),
          ),
        );
        addTearDown(h.dispose);
        await h.initialize();

        final response = await h.sessionNew(winRoot);

        expect(response.errorCode, -32602);
        expect(
          response.error?.message,
          'cwd is not supported: cannot resolve real path',
        );
        expect(h.runtime.specs, isEmpty);
        final record = h.logs('acp.cwd.rejected').single;
        expect(record.fields['reason'], 'realpath');
        expect(record.fields['method'], 'session/new');
        expect(
          '${record.fields['request_id']}',
          '${response.id.toJsonValue()}',
        );
        expect(
          [for (final v in record.fields.values) '$v'].join('|'),
          isNot(contains('proj')),
        );
      },
    );

    // Junction или symlink на UNC: `stat` видит ссылку, `realpath` не может
    // её раскрыть (spec agent-acp-server «realpath ссылки-cwd не удался»; D6).
    test('cwd is a link: the same -32602, not "cwd does not exist"', () async {
      final h = await HostPathsHarness.start(
        hostPaths: HostPaths.windows,
        localEnv: (_) => _DirEnv(
          '/c/other',
          linkAt: '/c/proj',
          resolved: const Err(FileError(FileErrorCode.unsupported, '/c/proj')),
        ),
      );
      addTearDown(h.dispose);
      await h.initialize();

      final response = await h.sessionNew(winRoot);

      expect(response.errorCode, -32602);
      expect(
        response.error?.message,
        'cwd is not supported: cannot resolve real path',
      );
      expect(h.runtime.specs, isEmpty);
      final record = h.logs('acp.cwd.rejected').single;
      expect(record.fields['reason'], 'realpath');
      expect(record.fields['method'], 'session/new');
      expect('${record.fields['request_id']}', '${response.id.toJsonValue()}');
    });

    test('stat fails too: the previous "cwd does not exist"', () async {
      final h = await HostPathsHarness.start(
        hostPaths: HostPaths.windows,
        localEnv: (_) => _DirEnv(
          '/c/other',
          resolved: const Err(FileError(FileErrorCode.unsupported, '/c/proj')),
        ),
      );
      addTearDown(h.dispose);
      await h.initialize();

      final response = await h.sessionNew(winRoot);

      expect(response.errorCode, -32602);
      expect(response.error?.message, startsWith('cwd does not exist'));
    });
  });

  group('исходящие пути в форме хоста', () {
    late HostPathsHarness h;

    /// Файлы клиента в путях ядра: обработчики `fs/*` переводят путь хоста
    /// `toCore`, как делал бы клиент на Windows.
    late MemoryExecutionEnv files;
    late List<Map<String, Object?>> permissions;

    Map<String, Object?> toolStep(String id, String name, Object arguments) => {
      'reply': [
        {
          'toolCall': {'id': id, 'name': name, 'arguments': arguments},
        },
      ],
    };

    final text = {
      'reply': [
        {'text': 'Done'},
      ],
    };

    Future<void> open({
      required List<Map<String, Object?>> steps,
      JournalStore? sessions,
      MemoryExecutionEnv? seed,
    }) async {
      files =
          seed ?? _seeded('/c/proj', {'/c/proj/src/a.dart': 'void a() {}\n'});
      permissions = [];
      h = await HostPathsHarness.start(
        hostPaths: HostPaths.windows,
        steps: steps,
        sessions: sessions,
      );
      await h.initialize();
      _serveHostFiles(h.client, files);
      _serveTerminals(h.client);
      h.client.handlers['session/request_permission'] = (request) {
        permissions.add(request.params! as Map<String, Object?>);
        return {
          'outcome': {'outcome': 'selected', 'optionId': 'allow_once'},
        };
      };
    }

    tearDown(() => h.dispose());

    /// Правка `src/a.dart`, затем команда: все исходящие пути одного хода.
    final editAndExec = [
      toolStep('call_1', 'edit', {
        'path': 'src/a.dart',
        'oldText': 'void a() {}',
        'newText': 'void b() {}',
      }),
      toolStep('call_2', 'exec', {'command': 'echo hi'}),
      text,
    ];

    /// Пути `locations` и `diff` вызова [toolCallId] во всех его кадрах.
    List<String> updatePaths(String toolCallId) {
      final paths = <String>[];
      for (final update in TestClient.updates(h.client.received)) {
        if (update['toolCallId'] == toolCallId) {
          paths.addAll(_pathsOf(update));
        }
      }
      return paths;
    }

    /// Пути `locations` и `diff` всех запросов разрешения.
    List<String> permissionPaths() => [
      for (final params in permissions)
        ..._pathsOf(params['toolCall']! as Map<String, Object?>),
    ];

    test('edit: locations and diff in session/update are host paths', () async {
      await open(steps: editAndExec);
      final sessionId = await h.newSession(winRoot);

      final response = await h.prompt(sessionId, 'Edit and run');

      expect(response.resultMap, {'stopReason': 'end_turn'});
      final paths = updatePaths('call_1');
      // Кадры tool_call и tool_call_update: места и правка.
      expect(paths, isNotEmpty);
      expect(paths.toSet(), {r'C:\proj\src\a.dart'});
      expect([
        for (final update in TestClient.updates(h.client.received))
          if (update['toolCallId'] == 'call_1' && update['locations'] != null)
            ((update['locations']! as List).first as Map)['path'],
      ], everyElement(r'C:\proj\src\a.dart'));
    });

    test('session/request_permission carries the same host paths', () async {
      await open(steps: editAndExec);
      final sessionId = await h.newSession(winRoot);

      await h.prompt(sessionId, 'Edit and run');

      final editPermission = permissions.firstWhere(
        (p) => (p['toolCall']! as Map)['toolCallId'] == 'call_1',
      );
      expect(_pathsOf(editPermission['toolCall']! as Map<String, Object?>), [
        r'C:\proj\src\a.dart',
        r'C:\proj\src\a.dart',
      ]);
    });

    test('files and commands via the client use host paths', () async {
      await open(steps: editAndExec);
      final sessionId = await h.newSession(winRoot);

      await h.prompt(sessionId, 'Edit and run');

      final reads = h.agentRequests('fs/read_text_file');
      final writes = h.agentRequests('fs/write_text_file');
      final terminals = h.agentRequests('terminal/create');
      expect(reads, isNotEmpty);
      expect([
        for (final r in reads) _param(r, 'path'),
      ], everyElement(r'C:\proj\src\a.dart'));
      expect(
        [for (final r in writes) _param(r, 'path')],
        [r'C:\proj\src\a.dart'],
      );
      expect([for (final r in terminals) _param(r, 'cwd')], [r'C:\proj']);
      // Круг: путь хоста переводится обратно в тот же путь ядра.
      expect(
        HostPaths.windows.toCore(_param(writes.single, 'path')),
        const Ok<String, HostPathError>('/c/proj/src/a.dart'),
      );
      expect(
        HostPaths.windows.toCore(_param(terminals.single, 'cwd')),
        const Ok<String, HostPathError>('/c/proj'),
      );
    });

    test('a lower-case drive letter of the cwd goes to every path', () async {
      await open(steps: editAndExec);
      final sessionId = await h.newSession(r'c:\proj');

      await h.prompt(sessionId, 'Edit and run');

      const expected = r'c:\proj\src\a.dart';
      expect(updatePaths('call_1').toSet(), {expected});
      expect(permissionPaths().toSet(), {expected});
      expect(
        [
          for (final r in h.agentRequests('fs/write_text_file'))
            _param(r, 'path'),
        ],
        [expected],
      );
      expect(
        {
          for (final r in h.agentRequests('fs/read_text_file'))
            _param(r, 'path'),
        },
        {expected},
      );
      expect(
        [for (final r in h.agentRequests('terminal/create')) _param(r, 'cwd')],
        [r'c:\proj'],
      );
      // Круг для каждой строки: буква диска не меняет путь ядра.
      for (final path in {...updatePaths('call_1'), ...permissionPaths()}) {
        expect(
          HostPaths.windows.toCore(path),
          const Ok<String, HostPathError>('/c/proj/src/a.dart'),
          reason: path,
        );
      }
      expect(
        HostPaths.windows.toCore(r'c:\proj'),
        const Ok<String, HostPathError>('/c/proj'),
      );
    });

    test(
      'paths outside the session root: the drive letter of toHost',
      () async {
        await open(
          steps: [
            toolStep('call_d', 'read', {'path': '/d/x.txt'}),
            toolStep('call_o', 'read', {'path': '/c/other/y.txt'}),
            text,
          ],
        );
        final sessionId = await h.newSession(r'c:\proj');

        await h.prompt(sessionId, 'Read outside');

        expect(updatePaths('call_d').toSet(), {r'D:\x.txt'});
        expect(updatePaths('call_o').toSet(), {r'C:\other\y.txt'});
        // Круг и для путей вне корня.
        expect(
          HostPaths.windows.toCore(r'D:\x.txt'),
          const Ok<String, HostPathError>('/d/x.txt'),
        );
        expect(
          HostPaths.windows.toCore(r'C:\other\y.txt'),
          const Ok<String, HostPathError>('/c/other/y.txt'),
        );
      },
    );

    test('an unrepresentable path in the projection goes as is, with a '
        'warning', () async {
      await open(
        steps: [
          toolStep('call_s', 'read', {'path': '/server/share/a.txt'}),
          text,
        ],
      );
      final sessionId = await h.newSession(winRoot);

      await h.prompt(sessionId, 'Read the share');

      expect(updatePaths('call_s').toSet(), {'/server/share/a.txt'});
      final record = h.logs('acp.path.unrepresentable').first;
      expect(record.level, LogLevel.warning);
      expect(record.fields['field'], 'ToolCallLocation.path');
      expect(record.fields['session_id'], sessionId);
      expect(
        [for (final v in record.fields.values) '$v'].join('|'),
        isNot(anyOf(contains('server'), contains('share'))),
      );
    });

    test('a path with a backslash segment never reaches the client', () async {
      await open(
        steps: [
          toolStep('call_w', 'write', {'path': r'a\..\..\x', 'content': 'x'}),
          text,
        ],
      );
      final sessionId = await h.newSession(winRoot);

      await h.prompt(sessionId, 'Write a tricky path');

      // Ни чтение старого текста, ни запись не уходят клиенту.
      expect(h.agentRequests('fs/write_text_file'), isEmpty);
      expect(h.agentRequests('fs/read_text_file'), isEmpty);
      final fields = [
        for (final record in h.logs('acp.path.unrepresentable'))
          record.fields['field'],
      ];
      // Тот же непредставимый путь есть и в `locations` вызова: проекция
      // пишет своё событие (D6), поэтому поля проекции тоже допустимы.
      expect(fields, contains('fs/read_text_file.path'));
      expect(
        fields,
        everyElement(
          anyOf(
            'fs/read_text_file.path',
            'fs/write_text_file.path',
            'ToolCallLocation.path',
            'Diff.path',
          ),
        ),
      );
      expect(await files.readText('/c/x'), isA<Err<String, FileError>>());
    });

    test(
      'session/load into a live session takes the new drive letter',
      () async {
        await open(steps: editAndExec);
        final sessionId = await h.newSession(winRoot);

        final load = await h.client.request('session/load', {
          'sessionId': sessionId,
          'cwd': r'c:\proj',
          'mcpServers': <Object?>[],
        });
        await h.prompt(sessionId, 'Edit and run');

        expect(load.errorCode, isNull);
        const expected = r'c:\proj\src\a.dart';
        expect(updatePaths('call_1').toSet(), {expected});
        expect(permissionPaths().toSet(), {expected});
        expect(
          [
            for (final r in h.agentRequests('fs/write_text_file'))
              _param(r, 'path'),
          ],
          [expected],
        );
        expect(
          [
            for (final r in h.agentRequests('terminal/create'))
              _param(r, 'cwd'),
          ],
          [r'c:\proj'],
        );
      },
    );

    test(
      'history replay: session/load with the request drive letter',
      () async {
        await open(steps: [editAndExec.first, text]);
        final sessionId = await h.newSession(winRoot);
        await h.prompt(sessionId, 'Edit');
        await h.client.drain();
        final store = h.store;

        final second = await HostPathsHarness.start(
          hostPaths: HostPaths.windows,
          sessions: store,
        );
        addTearDown(second.dispose);
        await second.initialize();
        final response = await second.client.request('session/load', {
          'sessionId': sessionId,
          'cwd': r'c:\proj',
          'mcpServers': <Object?>[],
        });

        expect(response.errorCode, isNull);
        expect(second.runtime.loads, ['/c/proj']);
        final calls = [
          for (final update in TestClient.updates(
            second.client.received.take(
              second.client.received.indexOf(response),
            ),
          ))
            if (update['sessionUpdate'] == 'tool_call' &&
                update['toolCallId'] == 'call_1')
              update,
        ];
        expect(calls, hasLength(1));
        final paths = _pathsOf(calls.single);
        expect(paths, isNotEmpty);
        expect(paths.toSet(), {r'c:\proj\src\a.dart'});
      },
    );
  });

  group('две записи одной папки', () {
    test('session/list returns the drive letter of the request cwd', () async {
      final h = await HostPathsHarness.start(hostPaths: HostPaths.windows);
      addTearDown(h.dispose);
      await h.initialize();
      final first = await h.newSession(winRoot);
      final second = await h.newSession('c:/proj/');

      final upper = await h.client.request('session/list', {'cwd': winRoot});
      final lower = await h.client.request('session/list', {'cwd': r'c:\proj'});
      final all = await h.client.request('session/list', {});

      // Оба `cwd` — одна папка ядра и один каталог журналов.
      expect([for (final s in h.runtime.specs) s.cwd], ['/c/proj', '/c/proj']);
      expect({for (final s in h.runtime.specs) cwdSlug(s.cwd)}, hasLength(1));
      List<Object?> cwds(JsonRpcResponse r) => [
        for (final s in r.resultMap['sessions']! as List) (s! as Map)['cwd'],
      ];
      List<Object?> ids(JsonRpcResponse r) => [
        for (final s in r.resultMap['sessions']! as List)
          (s! as Map)['sessionId'],
      ];
      expect(ids(upper), unorderedEquals([first, second]));
      expect(cwds(upper), [winRoot, winRoot]);
      // Буква берётся из `cwd` запроса, если путь ядра совпал.
      expect(cwds(lower), [r'c:\proj', r'c:\proj']);
      // Без `cwd` в запросе — заглавная буква `toHost`.
      expect(cwds(all), [winRoot, winRoot]);
      for (final cwd in [...cwds(upper), ...cwds(lower)]) {
        expect(
          HostPaths.windows.toCore('$cwd'),
          const Ok<String, HostPathError>('/c/proj'),
        );
      }
    });
  });

  // Сквозной сценарий недостижим: `Diff` строится по старому тексту, а чтение
  // файла с непредставимым путём через клиента отказывает до запроса. Поэтому
  // правило D6 для `Diff.path` проверяется на функции проекции.
  group('Diff.path, непредставимый на хосте', () {
    test('goes as is, with a warning without the path', () {
      final logger = RecordingLogger();
      final paths = SessionPaths(
        hostPaths: HostPaths.windows,
        root: '/c/proj',
        logger: logger,
        sessionId: () => 'sess_1',
        driveLetter: 'c',
      );

      final inside = acpDiff(
        const FileDiff(path: '/c/proj/a.dart', oldText: null, newText: 'x'),
        paths,
      );
      final odd = acpDiff(
        const FileDiff(path: r'/c/proj/a\b.txt', oldText: null, newText: 'x'),
        paths,
      );

      expect((inside.toJson() as Map)['path'], r'c:\proj\a.dart');
      expect((odd.toJson() as Map)['path'], r'/c/proj/a\b.txt');
      final record = logger.eventsOf('acp.path.unrepresentable').single;
      expect(record.level, LogLevel.warning);
      expect(record.fields, {'field': 'Diff.path', 'session_id': 'sess_1'});
    });
  });

  group('SessionInfo.cwd, непредставимый на хосте', () {
    test('goes as is, with a warning without the path', () async {
      // Журнал создан POSIX-хостом: `cwd` `/work/demo` на Windows-хосте
      // непредставим (у ядра нет диска).
      final first = await HostPathsHarness.start();
      await first.initialize();
      final sessionId = await first.newSession('/work/demo');
      await first.client.drain();
      final h = await HostPathsHarness.start(
        hostPaths: HostPaths.windows,
        sessions: first.store,
      );
      addTearDown(h.dispose);
      addTearDown(first.dispose);
      await h.initialize();

      final all = await h.client.request('session/list', {});

      final sessions = all.resultMap['sessions']! as List;
      expect(sessions, hasLength(1));
      expect((sessions.single! as Map)['sessionId'], sessionId);
      expect((sessions.single! as Map)['cwd'], '/work/demo');
      final record = h.logs('acp.path.unrepresentable').single;
      expect(record.level, LogLevel.warning);
      expect(record.fields['field'], 'SessionInfo.cwd');
      expect(record.fields['session_id'], sessionId);
      expect(
        [for (final v in record.fields.values) '$v'].join('|'),
        isNot(contains('demo')),
      );
    });
  });

  group('AcpClientExecutionEnv с HostPaths.windows', () {
    late ClientChannel ch;
    late AcpClientExecutionEnv env;

    setUp(() async {
      ch = await ClientChannel.open();
      env = AcpClientExecutionEnv(
        link: ch.link,
        cwd: '/c/proj',
        timeouts: const AcpTimeouts(),
        clock: ch.clock,
        logger: ch.logger,
        paths: SessionPaths(
          hostPaths: HostPaths.windows,
          root: '/c/proj',
          logger: ch.logger,
          sessionId: () => ch.link.sessionId,
        ),
      );
    });

    tearDown(() => ch.client.close());

    test('a representable path goes to the client as a host path', () async {
      ch.client.handlers['fs/read_text_file'] = (_) => {'content': 'x'};

      final read = await env.readText('src/a.dart');

      expect(read, const Ok<String, FileError>('x'));
      expect(
        ch.client.paramsOf('fs/read_text_file')['path'],
        r'C:\proj\src\a.dart',
      );
    });

    test('unrepresentable paths are rejected before any request', () async {
      final read = await env.readText('/server/share/a.txt');
      final write = await env.writeText(r'/c/proj/a\..\..\x', 'x');
      final exec = await env.exec('true', ExecOptions(cwd: '/'));

      expect(
        read,
        isA<Err<String, FileError>>().having(
          (r) => r.error.code,
          'code',
          FileErrorCode.unsupported,
        ),
      );
      expect(
        write,
        isA<Err<void, FileError>>().having(
          (r) => r.error.code,
          'code',
          FileErrorCode.unsupported,
        ),
      );
      expect(
        exec,
        isA<Err<ExecResult, ExecError>>().having(
          (r) => r.error.code,
          'code',
          ExecErrorCode.spawnFailed,
        ),
      );
      expect(ch.client.requests, isEmpty);
      final records = ch.logger.eventsOf('acp.path.unrepresentable');
      expect(
        [for (final r in records) r.fields['field']],
        [
          'fs/read_text_file.path',
          'fs/write_text_file.path',
          'terminal/create.cwd',
        ],
      );
      for (final record in records) {
        expect(record.level, LogLevel.warning);
        expect(record.fields['session_id'], 'sess_1');
        expect(
          [for (final v in record.fields.values) '$v'].join('|'),
          isNot(anyOf(contains('server'), contains('share'), contains(r'\'))),
        );
      }
    });
  });
}

/// Пути `locations` и `diff` кадра инструмента или `toolCall` запроса
/// разрешения: сначала `locations`, затем `diff` из `content`.
List<String> _pathsOf(Map<String, Object?> frame) => [
  for (final location in (frame['locations'] as List?) ?? const [])
    (location! as Map)['path']! as String,
  for (final item in (frame['content'] as List?) ?? const [])
    if ((item! as Map)['type'] == 'diff') (item as Map)['path']! as String,
];

String _param(JsonRpcRequest request, String key) =>
    (request.params! as Map<String, Object?>)[key]! as String;

/// `fs/*` клиента на Windows: путь хоста переводится в путь ядра `toCore`,
/// файлы лежат в [files] в путях ядра. Путь, который не переводится, —
/// ошибка клиента, как у настоящего клиента.
void _serveHostFiles(TestClient client, MemoryExecutionEnv files) {
  String core(Object? path) => switch (HostPaths.windows.toCore('$path')) {
    Ok(:final value) => value,
    Err() => throw JsonRpcError(
      code: -32602,
      message: 'not a host path: $path',
    ),
  };
  client.handlers['fs/read_text_file'] = (request) async {
    final params = request.params! as Map<String, Object?>;
    final read = await files.readText(
      core(params['path']),
      line: params['line'] as int?,
      limit: params['limit'] as int?,
    );
    return switch (read) {
      Ok(:final value) => {'content': value},
      Err(:final error) => throw JsonRpcError(
        code: error.code == FileErrorCode.notFound ? -32002 : -32603,
        message: '${error.code.name}: ${error.path}',
      ),
    };
  };
  client.handlers['fs/write_text_file'] = (request) async {
    final params = request.params! as Map<String, Object?>;
    await files.writeText(core(params['path']), params['content']! as String);
    return <String, Object?>{};
  };
}

/// Терминалы клиента: команда сразу завершается с кодом 0.
void _serveTerminals(TestClient client) {
  client.handlers['terminal/create'] = (_) => {'terminalId': 'term_1'};
  client.handlers['terminal/wait_for_exit'] = (_) => {'exitCode': 0};
  client.handlers['terminal/output'] = (_) => {
    'output': '',
    'truncated': false,
    'exitStatus': {'exitCode': 0},
  };
  client.handlers['terminal/release'] = (_) => <String, Object?>{};
}

/// Env `localEnv` теста: каталог [dir] существует, `realpath` — [realpath].
///
/// Почему не `MemoryExecutionEnv` напрямую: сервер требует от `localEnv`
/// `DirectoryListing`, а сценарию «realpath не удался» нужен `PathResolver`
/// с заданным ответом (D6, «Ошибка `realpath`»).
final class _DirEnv implements ExecutionEnv, DirectoryListing, PathResolver {
  _DirEnv(this.dir, {this.resolved, this.linkAt})
    : _files = _seeded(dir, {'$dir/.keep': ''});

  final String dir;

  /// Путь, у которого `stat` отвечает `FileType.link` (junction на UNC).
  final String? linkAt;

  /// Ответ `realpath`; `null` — путь возвращается как есть.
  final Result<String, FileError>? resolved;
  final MemoryExecutionEnv _files;

  @override
  String get cwd => _files.cwd;

  @override
  Future<Result<String, FileError>> readText(
    String path, {
    int? line,
    int? limit,
  }) => _files.readText(path, line: line, limit: limit);

  @override
  Future<Result<void, FileError>> writeText(String path, String content) =>
      _files.writeText(path, content);

  @override
  Future<Result<FileStat, FileError>> stat(String path) async => path == linkAt
      ? Ok(FileStat(path: path, type: FileType.link))
      : _files.stat(path);

  @override
  Future<Result<ExecResult, ExecError>> exec(
    String command,
    ExecOptions options,
  ) => _files.exec(command, options);

  @override
  Future<Result<List<FileStat>, FileError>> listDir(String path) =>
      _files.listDir(path);

  @override
  Future<Result<String, FileError>> realpath(String path) async =>
      resolved ?? Ok(path);
}

/// `MemoryExecutionEnv` с корнем [cwd] и готовыми файлами (путь → текст).
MemoryExecutionEnv _seeded(String cwd, Map<String, String> texts) {
  final env = MemoryExecutionEnv(cwd: cwd);
  for (final MapEntry(:key, :value) in texts.entries) {
    env.putBytes(key, Uint8List.fromList(utf8.encode(value)));
  }
  return env;
}
