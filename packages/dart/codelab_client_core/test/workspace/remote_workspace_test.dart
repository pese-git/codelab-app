// D4. Смена назначения и повторная привязка к тому же агенту различаются
// даже при совпадении id профиля, пути и id сессии.
import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

import '../support/gated_workspace.dart';
import '../support/kit_agent.dart';

const _id = SessionId('same');
const _withLoad = AgentCapabilities(loadSession: true);
final _remote = StdioProfile(
  id: 'agent',
  label: 'SSH',
  command: 'ssh',
  args: const ['-T', 'one'],
  remoteCwd: RemoteCwd.parse('/work'),
);
final _other = _remote.copyWith(args: ['-T', 'two']);

void main() {
  test(
    'у WebSocket метка меняется без смены цели, адрес, ссылка и экземпляр — со сменой',
    () {
      final profile = WebSocketProfile(
        id: 'agent',
        label: 'remote',
        uri: Uri.parse('wss://one.test/acp'),
        remoteCwd: _remote.remoteCwd,
        instanceId: '0123456789abcdef0123456789abcdef',
      );
      expect(profile.sameWorkspaceAs(profile.copyWith(label: 'new')), isTrue);
      for (final target in [
        profile.copyWith(uri: Uri.parse('wss://two.test/acp')),
        profile.copyWith(tokenRef: 'env:TEST'),
        profile.copyWith(id: 'other'),
        profile.copyWith(instanceId: 'abcdef0123456789abcdef0123456789'),
        profile.copyWith(remoteCwd: RemoteCwd.parse('/other')),
        profile.copyWith(remoteCwd: null, instanceId: null),
        _remote,
      ]) {
        expect(profile.sameWorkspaceAs(target), isFalse);
        expect(target.sameWorkspaceAs(profile), isFalse);
      }
    },
  );

  test(
    'принятые параметры ssh нельзя заменить через исходный список и окружение',
    () async {
      final rig = GatedWorkspace();
      addTearDown(rig.dispose);
      final args = ['one'];
      final env = {'host': 'one'};
      final target = _remote.copyWith(args: args, env: env);
      await rig.workspace.connect(target, projectDirectory: '/work');
      args[0] = 'two';
      env['host'] = 'two';
      final accepted = rig.workspace.current.profile! as StdioProfile;
      expect(accepted.args, ['one']);
      expect(accepted.env, {'host': 'one'});
      await rig.workspace.ensureAgent('/work', profile: target);
      expect(rig.resolver.directories, hasLength(2));
    },
  );

  test('смена на локальный профиль требует явного выбора папки', () async {
    final rig = GatedWorkspace();
    addTearDown(rig.dispose);
    await rig.workspace.connect(_remote, projectDirectory: '/work');
    await expectLater(
      rig.workspace.reconnect(profile: gatedProfile),
      throwsA(isA<ClientWorkspaceException>()),
    );
    expect(rig.workspace.current.profile, _remote);
    expect(rig.resolver.directories, ['/work']);
  });

  test(
    'разные цели не делят ensureAgent и позднее открытие не возвращает старую',
    () async {
      final rig = GatedWorkspace();
      addTearDown(rig.dispose);
      final gate = rig.resolver.next();
      final a = rig.workspace.ensureAgent('/work', profile: _remote);
      final b = rig.workspace.ensureAgent('/work', profile: _other);
      expect(identical(a, b), isFalse);
      await b.timeout(const Duration(seconds: 3));
      gate.complete(rig.resolver.transport());
      await a;
      expect(rig.workspace.current.profile, _other);
      expect(rig.workspace.current.projectDirectory, '/work');
      expect(rig.resolver.directories, ['/work', '/work']);
      await rig.workspace.ensureAgent(
        '/work',
        profile: _other.copyWith(label: 'renamed'),
      );
      expect(rig.resolver.directories, hasLength(2));
      await rig.workspace.ensureAgent('/work', profile: _remote);
      expect(rig.resolver.directories, hasLength(3));
    },
  );

  test('второй connect вытесняет первый без передачи старых вкладок', () async {
    final rig = GatedWorkspace();
    addTearDown(rig.dispose);
    final gate = rig.resolver.next();
    final a = rig.workspace.connect(_remote, projectDirectory: '/work');
    await rig.workspace
        .connect(_other, projectDirectory: '/work')
        .timeout(const Duration(seconds: 3));
    final first = rig.resolver.transport();
    gate.complete(first);
    await a;
    expect(first.sentMessages, isEmpty);
    expect(rig.workspace.current.profile, _other);
    expect(rig.workspace.current.sessions, isEmpty);
  });

  test('профиль ограничивает запуск, создание и выбор другой папки', () async {
    final rig = GatedWorkspace();
    addTearDown(rig.dispose);
    final kit = rig.workspace;
    final denied = throwsA(isA<ClientWorkspaceException>());
    await expectLater(kit.connect(_remote, projectDirectory: '/other'), denied);
    expect(rig.resolver.opened, isEmpty);
    await kit.connect(_remote, projectDirectory: '/work');
    await expectLater(kit.ensureAgent('/other'), denied);
    await expectLater(kit.reconnect(agentDirectory: '/other'), denied);
    await expectLater(kit.newSession(cwd: '/other'), denied);
    expect(() => kit.selectProject('/other'), denied);
    expect(rig.requests(sessionNewMethod), isEmpty);
    expect(kit.current.projectDirectory, '/work');
  });

  test(
    'старый список завершается уже после перехода на нового агента',
    () async {
      final agent = KitAgent(
        capabilities: const AgentCapabilities(
          sessionCapabilities: SessionCapabilities(
            list: SessionListCapabilities(),
          ),
        ),
      );
      addTearDown(agent.dispose);
      final kit = agent.workspace;
      final requested = agent.next(sessionListMethod);
      final first = kit.connect(_remote, projectDirectory: '/work');
      await requested;
      agent.restartAgent();
      await kit.connect(_other, projectDirectory: '/work');
      await first;
      expect(kit.current.profile, _other);
      expect(kit.current.hasMoreSessions, isFalse);
      expect(kit.current.sessions, isEmpty);
      expect(agent.diagnostics, isEmpty);
    },
  );

  test(
    'запись локального снимка завершается до открытия удалённого транспорта',
    () async {
      final store = _LocalStore()..writeGate = Completer<void>();
      final agent = KitAgent(snapshots: store);
      addTearDown(agent.dispose);
      final kit = agent.workspace;
      kit.startWithoutRestore();
      await agent.start();
      expect(store.calls, ['write']);
      agent.restartAgent();
      final switching = kit.connect(_remote, projectDirectory: '/work');
      expect(agent.transport.sentMessages, isEmpty);
      store.writeGate!.complete();
      await switching;
      expect(store.calls, ['write']);
      expect(kit.current.profile, _remote);
    },
  );

  test('чужая страница не даёт прав на id и не теряет курсор', () async {
    final agent = KitAgent(
      capabilities: const AgentCapabilities(
        loadSession: true,
        sessionCapabilities: SessionCapabilities(
          list: SessionListCapabilities(),
        ),
      ),
    );
    addTearDown(agent.dispose);
    final kit = agent.workspace;
    final page = agent.next(sessionListMethod);
    final connecting = kit.ensureAgent('/work', profile: _remote);
    final first = await page.timeout(const Duration(seconds: 3));
    expect(first.params, containsPair('cwd', '/work'));
    agent.respond(first, {
      'sessions': [
        {'sessionId': 'same', 'cwd': '/other'},
      ],
      'nextCursor': 'next',
    });
    await connecting;
    expect(kit.current.sessions, isEmpty);
    expect(kit.current.hasMoreSessions, isTrue);
    final next = agent.next(sessionListMethod);
    final more = kit.loadMoreSessions();
    final second = await next;
    expect(second.params, containsPair('cursor', 'next'));
    expect(second.params, containsPair('cwd', '/work'));
    agent.respond(second, {
      'sessions': [
        {'sessionId': 'ok', 'cwd': '/work/'},
      ],
    });
    await more;
    expect(kit.current.sessions.single.id, const SessionId('ok'));
    final denied = throwsA(isA<ClientWorkspaceException>());
    await expectLater(kit.loadSession(_id, cwd: '/work'), denied);
    await expectLater(
      kit.loadSession(const SessionId('ok'), cwd: '/other'),
      denied,
    );
    await expectLater(kit.setSessionPinned(_id, true), denied);
    await expectLater(kit.archiveSession(_id, true), denied);
    await expectLater(kit.renameSession(_id, 'x'), denied);
    await expectLater(kit.deleteSession(_id), denied);
    kit.activate(_id);
    expect(kit.current.activeSessionId, isNull);
    final load = agent.next(sessionLoadMethod);
    final loading = kit.loadSession(const SessionId('ok'), cwd: '/work/');
    final request = await load;
    expect(request.params, containsPair('cwd', '/work'));
    agent.respond(request, const LoadSessionResponse().toJson());
    await loading;
  });

  test(
    'повторное подключение к той же цели начинает с активной сессии',
    () async {
      final agent = KitAgent(capabilities: _withLoad);
      addTearDown(agent.dispose);
      final kit = agent.workspace;
      await kit.connect(_remote, projectDirectory: '/work');
      await agent.newSession('same');
      await agent.newSession('later');
      kit.activate(_id);
      agent.restartAgent(capabilities: _withLoad);
      final first = agent.next(sessionLoadMethod);
      final reconnecting = kit.reconnect(
        profile: _remote.copyWith(label: 'changed'),
      );
      final request = await first;
      expect(request.params, containsPair('sessionId', 'same'));
      expect(request.params, containsPair('cwd', '/work'));
      final second = agent.next(sessionLoadMethod);
      agent.respond(request, {});
      final last = await second;
      expect(last.params, containsPair('sessionId', 'later'));
      agent.respond(last, {});
      await reconnecting;
      expect(kit.current.activeSessionId, _id);
      expect(kit.current.sessions, hasLength(2));
    },
  );

  test(
    'подтверждённая смена адресата сбрасывает фокус, ход и очередь',
    () async {
      final agent = KitAgent();
      addTearDown(agent.dispose);
      final kit = agent.workspace;
      await kit.connect(_remote, projectDirectory: '/work');
      final old = await agent.newSession('same');
      final operations = kit.sessionOperations;
      final turn = await agent.prompt(old, 'running');
      expect(await old.send('queued'), isA<PromptQueued>());
      agent.restartAgent(capabilities: _withLoad);
      await kit.reconnect(profile: _other).timeout(const Duration(seconds: 3));
      await turn.done;
      expect(kit.current.sessions, isEmpty);
      expect(kit.current.activeSessionId, isNull);
      expect(kit.session(_id), isNull);
      final fresh = await agent.newSession('same');
      expect(fresh, isNot(same(old)));
      expect(fresh.current.queue, isEmpty);
      final denied = throwsA(isA<ClientWorkspaceException>());
      await expectLater(old.send('stale'), denied);
      await expectLater(old.cancel(), denied);
      await expectLater(operations.load(_id, cwd: '/work'), denied);
      await expectLater(kit.sessionOperations.load(_id, cwd: '/other'), denied);
      await expectLater(
        kit.sessionOperations.delete(const SessionId('foreign'), cwd: '/work'),
        denied,
      );

      expect(
        agent.transport.sentMessages.whereType<JsonRpcRequest>().map(
          (r) => r.method,
        ),
        [initializeMethod, sessionNewMethod],
      );
    },
  );

  test(
    'удалённый профиль не читает локальный снимок и записи организации',
    () async {
      final store = _LocalStore();
      final agent = KitAgent(snapshots: store, organization: store);
      addTearDown(agent.dispose);
      final kit = agent.workspace;
      await kit.connect(_remote, projectDirectory: '/work');
      expect(await kit.restoreProject(), isNull);
      await agent.newSession('same');
      await kit.setSessionPinned(_id, true);
      expect(kit.current.sessions.single.isPinned, isTrue);
      await kit.flushSnapshot();
      expect(store.calls, isEmpty);
    },
  );

  test(
    'локальный снимок и закрепления не попадают к одноимённому агенту',
    () async {
      final store = InMemoryWorkspaceSnapshotStore();
      final org = InMemorySessionOrganizationStore();
      final agent = KitAgent(snapshots: store, organization: org);
      addTearDown(agent.dispose);
      final kit = agent.workspace;
      kit.startWithoutRestore();
      await agent.start();
      await agent.newSession('same');
      await kit.setSessionPinned(_id, true);
      await kit.flushSnapshot();
      final snapshot = store.value;
      expect(snapshot, contains('same'));
      agent.restartAgent();
      await kit.connect(_remote, projectDirectory: '/work');
      expect(kit.current.sessions, isEmpty);
      await agent.newSession('same');
      expect(kit.current.sessions.single.isPinned, isFalse);
      await agent.newSession('remote-only');
      await kit.flushSnapshot();
      expect(store.value, snapshot);
      expect((await org.load('agent')).single.pinned, isTrue);
    },
  );

  test(
    'таймаут чтения и поздний локальный снимок не возвращают вкладки',
    () async {
      final store = _LocalStore()..readGate = Completer<String?>();
      final agent = KitAgent(snapshots: store);
      addTearDown(agent.dispose);
      final kit = agent.workspace;
      final reading = kit.restoreProject();
      await kit
          .connect(_remote, projectDirectory: '/work')
          .timeout(const Duration(seconds: 4));
      await agent.newSession('remote');
      store.readGate!.complete(
        '{"version":1,"windows":{"main":{"projectDirectory":"/work","activeSessionId":"same","openSessions":[{"id":"same","cwd":"/work"}]}}}',
      );
      expect(await reading, isNull);
      await kit.flushSnapshot();
      expect(store.calls, ['read']);
      expect(kit.current.sessions.single.id, const SessionId('remote'));
    },
  );
}

final class _LocalStore
    implements WorkspaceSnapshotStore, SessionOrganizationStore {
  final calls = <String>[];
  Completer<String?>? readGate;
  Completer<void>? writeGate;
  @override
  Future<String?> read() async {
    calls.add('read');
    return readGate?.future;
  }

  @override
  Future<void> write(String snapshot) async {
    calls.add('write');
    await writeGate?.future;
  }

  @override
  Future<void> clear() async => calls.add('clear');
  @override
  Future<List<SessionOrganizationEntry>> load(String identity) async {
    calls.add('load');
    return [];
  }

  @override
  Future<void> put(SessionOrganizationEntry entry) async => calls.add('put');
  @override
  Future<void> remove(String identity, SessionId sessionId) async =>
      calls.add('remove');
}
