import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show JsonRpcResponse, jsonRpcInvalidParamsCode;
import 'package:codelab_agent_acp/codelab_agent_acp.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/server_harness.dart';

/// Корни сервера (add-agent-remote-exec, D2): проверка запроса предшествует
/// работе с ФС, а у загружаемого журнала есть собственная папка.
void main() {
  const roots = [WorkspaceRoot(path: '/w', resolved: '/w')];
  const linked = WorkspaceRoot(path: '/tmp/w', resolved: '/private/tmp/w');
  late _Paths paths;
  late ServerHarness h;

  setUp(() {
    paths = _Paths();
  });

  Future<void> open({
    List<WorkspaceRoot> allowed = roots,
    bool actions = false,
  }) async {
    h = await ServerHarness.start(
      localEnv: paths.env,
      configure: (base) => AcpServerConfig(
        agentInfo: base.agentInfo,
        localEnv: base.localEnv,
        workspaceRoots: allowed,
      ),
    );
    addTearDown(h.dispose);
    await h.initialize(
      clientCapabilities: actions
          ? const {
              '_meta': {
                'codelab': {
                  'sessionActions': {'version': 1},
                },
              },
            }
          : null,
    );
    paths.calls.clear();
  }

  Future<JsonRpcResponse> request(String cwd, {String? id}) => h.client.request(
    id == null ? 'session/new' : 'session/load',
    {'sessionId': ?id, 'cwd': cwd, 'mcpServers': <Object?>[]},
  );

  void expectOutside(
    JsonRpcResponse response, {
    String? id,
    bool journal = false,
  }) {
    expect(response.errorCode, jsonRpcInvalidParamsCode);
    expect(
      response.error!.message,
      'cwd is outside the workspace roots of the agent',
    );
    expect(response.error!.data, {
      'codelab': {'reason': 'cwdOutsideWorkspaceRoots'},
    });
    final record = h.logger.eventsOf('acp.session.cwd_rejected').single;
    expect(record.level, LogLevel.warning);
    expect(
      record.fields['reason'],
      journal ? 'journal_outside_workspace_roots' : 'outside_workspace_roots',
    );
    if (id != null) expect(record.fields['session_id'], id);
    expect(
      (record.fields['cwd']! as String).runes.length,
      lessThanOrEqualTo(256),
    );
  }

  Future<String> seed(int i, String cwd) async {
    final id = i.toString().padLeft(26, '0');
    await h.store.create(
      SessionHeader(
        id: SessionId(id),
        cwd: cwd,
        created: DateTime.utc(2026, 1, 1, 0, i),
        agent: const AgentInfo(name: 'codelab-agent', version: '0.1.0'),
      ),
    );
    return id;
  }

  test('a root and its descendant are admitted', () async {
    await open();
    for (final cwd in ['/w', '/w/proj']) {
      expect((await request(cwd)).resultMap['sessionId'], isA<String>());
    }
  });

  for (final cwd in ['/etc', '/w/../etc', '/work', '/${'🚀' * 260}']) {
    test(
      'lexical rejection precedes IO: ${cwd.runes.take(12).length == 12 ? "long cwd" : cwd}',
      () async {
        await open();
        expectOutside(await request(cwd));
        expect(paths.calls, isEmpty);
        expect((await h.store.list()).items, isEmpty);
      },
    );
  }

  test(
    'the operator path and resolved path of a second root both work',
    () async {
      paths.links['/tmp/w/proj'] = '/private/tmp/w/proj';
      await open(allowed: [...roots, linked]);
      for (final cwd in ['/tmp/w/proj', '/private/tmp/w/proj']) {
        expect((await request(cwd)).resultMap['sessionId'], isA<String>());
      }
    },
  );

  test(
    'a link to an existing directory outside the roots is rejected',
    () async {
      paths.links['/w/link'] = '/outside';
      await open();
      expectOutside(await request('/w/link'));
      expect(paths.calls, contains('realpath /w/link'));
      expect((await h.store.list()).items, isEmpty);
    },
  );

  test('a failed realpath rejects an existing directory', () async {
    paths.errors['/w/proj'] = FileErrorCode.io;
    await open();
    final response = await request('/w/proj');
    expect(response.errorCode, jsonRpcInvalidParamsCode);
    expect(response.error!.message, 'cwd does not exist: /w/proj');
    expect((await h.store.list()).items, isEmpty);
  });

  test('load validates cwd even before reattaching a live session', () async {
    await open();
    final id = await h.newSession(cwd: '/w/proj');
    paths.calls.clear();
    expectOutside(await request('/other', id: id), id: id);
    expect(paths.calls, isEmpty);
  });

  for (final original in ['/old', '/w/link']) {
    test('load rejects a journal outside the roots: $original', () async {
      paths.links['/w/link'] = '/outside';
      await open();
      final id = await seed(1, original);
      final start = h.client.received.length;
      expectOutside(await request('/w/proj', id: id), id: id, journal: true);
      expect(TestClient.updates(h.client.received.skip(start)), isEmpty);
      expect((await h.store.open(SessionId(id))).records, isEmpty);
    });
  }

  test('load rejects an inaccessible journal directory', () async {
    paths.errors['/w/private'] = FileErrorCode.permissionDenied;
    await open();
    final id = await seed(1, '/w/private');
    expectOutside(await request('/w/proj', id: id), id: id, journal: true);
    expect(paths.calls, contains('realpath /w/private'));
    expect((await h.store.open(SessionId(id))).records, isEmpty);
  });

  test('load admits a deleted journal directory inside the root', () async {
    paths.errors['/w/deleted'] = FileErrorCode.notFound;
    await open();
    final id = await seed(1, '/w/deleted');
    final response = await request('/w/proj', id: id);
    expect(response.error, isNull);
    expect(paths.calls, contains('realpath /w/deleted'));
    expect(h.logger.eventsOf('acp.session.cwd_rejected'), isEmpty);
  });

  test(
    'list filters a page without consuming or changing its cursor',
    () async {
      await open(allowed: [linked]);
      final last = await seed(1, '/tmp/w/older');
      for (var i = 2; i <= 50; i++) {
        await seed(i, '/old');
      }
      final newest = await seed(51, '/private/tmp/w/project');
      final cursor = (await h.store.list()).nextCursor!;
      final page = (await h.client.request('session/list', {})).resultMap;
      expect(page['nextCursor'], cursor);
      expect(page['sessions'], [containsPair('sessionId', newest)]);
      final next = (await h.client.request('session/list', {
        'cursor': cursor,
      })).resultMap;
      expect(next['sessions'], [containsPair('sessionId', last)]);
      expect(next, isNot(contains('nextCursor')));
      expect(paths.calls, isEmpty);
    },
  );

  for (final action in ['rename', 'archive', 'unarchive', 'delete']) {
    final method = action == 'unarchive' ? 'archive' : action;
    Future<JsonRpcResponse> mutate(String id, {String cwd = '/w/proj'}) =>
        h.client.request('_codelab/session/$method', {
          'sessionId': id,
          'cwd': cwd,
          if (method == 'rename') 'title': 'New title',
          if (method == 'archive') 'archived': action == 'archive',
        });

    group('sessionActions: $action', () {
      test('rejects an invalid id before filesystem access', () async {
        await open(actions: true);
        expect((await mutate('../x')).errorCode, jsonRpcInvalidParamsCode);
        expect(paths.calls, isEmpty);
      });

      test(
        'rejects the request directory before opening the journal',
        () async {
          await open(actions: true);
          final id = await seed(1, '/w/proj');
          h.store.openFailure = StateError('unexpected read');
          expectOutside(await mutate(id, cwd: '/other'), id: id);
          expect(paths.calls, isEmpty);
        },
      );

      test('does not expose an inaccessible request directory', () async {
        await open(actions: true);
        final id = await seed(1, '/w/proj');
        paths.errors['/w/private'] = FileErrorCode.notFound;
        final response = await mutate(id, cwd: '/w/private');
        expect(response.errorCode, jsonRpcInvalidParamsCode);
        expect(response.error!.message, isNot(contains('/w/private')));
        expect((await h.store.open(SessionId(id))).records, isEmpty);
      });

      test('an allowed request cannot mutate an outside journal', () async {
        await open(actions: true);
        final id = await seed(1, '/outside');
        expectOutside(await mutate(id), id: id, journal: true);
        expect((await h.store.open(SessionId(id))).records, isEmpty);
      });

      test('rechecks the original directory after session/load', () async {
        await open(actions: true);
        final id = await seed(1, '/w/link');
        expect((await request('/w/proj', id: id)).error, isNull);
        final before = (await h.store.open(SessionId(id))).records.length;
        paths.links['/w/link'] = '/outside';

        expectOutside(await mutate(id), id: id, journal: true);
        expect((await h.store.open(SessionId(id))).records, hasLength(before));

        paths.links.clear();
        expect((await mutate(id)).error, isNull);
      });

      test('fails closed on unreadable journals', () async {
        await open(actions: true);
        final id = await seed(1, '/w/proj');
        h.store.openFailure = StateError('secret-path');
        final response = await mutate(id);
        h.store.openFailure = null;
        expect(response.errorCode, -32603);
        expect(response.error!.message, isNot(contains('secret-path')));
        expect((await h.store.open(SessionId(id))).records, isEmpty);
      });

      test('preserves missing-session semantics without deletion', () async {
        await open(actions: true);
        h.store.deleteFailure = StateError('unexpected delete');
        final response = await mutate('01JB8Q2W6R9T3M5K7N1P4X8Z0C');
        if (method == 'delete') {
          expect(response.resultMap, isEmpty);
        } else {
          expect(response.errorCode, -32002);
        }
      });
    });
  }

  test('roots require localEnv, PathResolver and at least one entry', () async {
    Future<ServerHarness> build(
      ExecutionEnv Function(String)? env,
      List<WorkspaceRoot> allowed,
    ) => ServerHarness.start(
      localEnv: env,
      configure: (base) => AcpServerConfig(
        agentInfo: base.agentInfo,
        localEnv: base.localEnv,
        workspaceRoots: allowed,
      ),
    );
    final wiring = throwsA(isA<HostWiringException>());
    await expectLater(build(null, roots), wiring);
    await expectLater(
      build((cwd) => MemoryExecutionEnv(cwd: cwd), roots),
      wiring,
    );
    await expectLater(build(paths.env, const []), wiring);
  });
}

/// Состояние шпиона общее для всех env, в том числе для проверки журнала.
final class _Paths {
  final calls = <String>[];
  final links = <String, String>{};
  final errors = <String, FileErrorCode>{};

  ExecutionEnv env(String cwd) => _Env(this, cwd);
}

final class _Env implements ExecutionEnv, DirectoryListing, PathResolver {
  _Env(this.paths, String cwd) : files = MemoryExecutionEnv(cwd: cwd);
  final _Paths paths;
  final MemoryExecutionEnv files;

  @override
  String get cwd => files.cwd;

  @override
  Future<Result<String, FileError>> realpath(String path) async {
    paths.calls.add('realpath $path');
    if (paths.errors[path] case final code?) return Err(FileError(code, path));
    return Ok(paths.links[path] ?? path);
  }

  @override
  Future<Result<FileStat, FileError>> stat(String path) async {
    paths.calls.add('stat $path');
    if (paths.errors[path] == FileErrorCode.notFound) {
      return Err(FileError(FileErrorCode.notFound, path));
    }
    if (paths.links.containsValue(path)) {
      return Ok(FileStat(path: path, type: FileType.directory));
    }
    return files.stat(path);
  }

  @override
  Future<Result<String, FileError>> readText(
    String path, {
    int? line,
    int? limit,
  }) => files.readText(path, line: line, limit: limit);

  @override
  Future<Result<void, FileError>> writeText(String path, String content) =>
      files.writeText(path, content);

  @override
  Future<Result<List<FileStat>, FileError>> listDir(String path) =>
      files.listDir(path);

  @override
  Future<Result<ExecResult, ExecError>> exec(
    String command,
    ExecOptions options,
  ) => files.exec(command, options);
}
