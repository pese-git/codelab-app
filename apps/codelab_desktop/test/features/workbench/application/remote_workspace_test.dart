// add-client-remote-workspace D2, D4, D6. Настройки, снимок и окно связывает
// настоящий граф приложения. Все обращения к диску и сети заменены портами.
import 'dart:convert';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_core/codelab_client_core.dart'
    show ClientWorkspace, ConnectionProfile, RemoteCwd;
import 'package:codelab_desktop/core/platform/connection_preferences.dart';
import 'package:codelab_desktop/core/platform/project_folder_picker.dart';
import 'package:codelab_desktop/core/platform/shared_preferences_workspace_snapshot_store.dart';
import 'package:codelab_desktop/core/platform/startup_preferences.dart';
import 'package:codelab_desktop/features/workbench/application/shell_cubit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/in_memory_profile_store.dart';
import '../../../support/test_app_scope.dart';
import 'shell_cubit_characterization/harness.dart';

const _folder = '/server/project';
const _instance = '0123456789abcdef0123456789abcdef';
final _remote = ConnectionProfile.webSocket(
  id: 'build',
  label: 'Build',
  uri: Uri.parse('wss://build.example.test/acp'),
  remoteCwd: RemoteCwd.parse(_folder),
  instanceId: _instance,
);

final class _Picker implements ProjectFolderPicker {
  int calls = 0;

  @override
  Future<String?> pickFolder({String? initialDirectory}) async {
    calls++;
    return null;
  }
}

Iterable<JsonRpcRequest> _requests(FakeAcpTransport transport, String method) =>
    transport.sentMessages.whereType<JsonRpcRequest>().where(
      (r) => r.method == method,
    );

/// Ответы задаются сразу, чтобы отсутствие запроса при ошибке выбора цели
/// проявлялось в проверке отправленных кадров, а не в таймауте теста.
FakeAcpTransport _server({bool reject = false}) {
  final transport = FakeAcpTransport()
    ..initializeAgentCapabilities = const AgentCapabilities(
      loadSession: true,
      sessionCapabilities: SessionCapabilities(list: SessionListCapabilities()),
    );
  final subscription = transport.sent.listen((message) {
    if (message is! JsonRpcRequest) return;
    switch (message.method) {
      case sessionListMethod:
        transport.emitInbound(
          JsonRpcMessage.response(
            id: message.id,
            result: {
              'sessions': [
                {'sessionId': 'saved', 'cwd': _folder},
                {'sessionId': 'foreign', 'cwd': '/local'},
              ],
            },
          ),
        );
      case sessionNewMethod:
        transport.emitInbound(
          JsonRpcMessage.response(
            id: message.id,
            result: reject ? null : {'sessionId': 'first'},
            error: reject
                ? const JsonRpcError(code: -32602, message: 'Denied')
                : null,
          ),
        );
      case sessionLoadMethod:
        transport.emitInbound(
          JsonRpcMessage.response(
            id: message.id,
            result: const <String, Object?>{},
          ),
        );
    }
  });
  addTearDown(subscription.cancel);
  return transport;
}

void main() {
  setUp(setUpCharacterization);

  for (final snapshot in [true, false]) {
    for (final reopen in [true, false]) {
      test(
        'remote startup snapshot=$snapshot reopen=$reopen isolates local state',
        () async {
          final old = jsonEncode({
            'version': 1,
            'windows': {
              'main': {
                'projectDirectory': '/local',
                'activeSessionId': 'saved',
                'openSessions': [
                  {'id': 'saved', 'cwd': '/local'},
                ],
              },
            },
          });
          final checked = <String>[];
          final picker = _Picker();
          final server = _server();
          var opened = 0;
          final binding = CodeLabTestBinding(
            stdioDefault: false,
            profileStore: InMemoryProfileStore([_remote]),
            projectFolderPicker: picker,
            directoryExists: (path) async {
              checked.add(path);
              return false;
            },
            preferences: {
              kConnectionDefaultProfileKey: 'remote:build:$_instance',
              kReopenLastProjectKey: reopen,
              if (snapshot) kWorkspaceSnapshotPrefsKey: old,
            },
            webSocketTransportFactory: (_) {
              opened++;
              return server;
            },
          );
          final shell = binding.scope.resolve<CodeLabShellCubit>();
          await shell.startOnLaunch();
          await pumpEventQueue();
          expect(opened, reopen ? 1 : 0);
          expect(_requests(server, sessionLoadMethod), isEmpty);
          if (reopen) {
            final list = _requests(server, sessionListMethod).first;
            expect(ListSessionsRequest.fromJson(list.params).cwd, _folder);
            expect(shell.state.activeSessionId, isNull);
            expect(shell.state.sessions, hasLength(1));
            shell.selectSession('saved');
            await pumpEventQueue();
            expect(
              LoadSessionRequest.fromJson(
                _requests(server, sessionLoadMethod).single.params,
              ).cwd,
              _folder,
            );
            expect(shell.state.activeSessionId, 'saved');
          }
          await shell.createSession();
          await pumpEventQueue();
          final request = NewSessionRequest.fromJson(
            _requests(server, sessionNewMethod).single.params,
          );
          expect(request.cwd, _folder);
          expect(request.mcpServers, isEmpty);
          expect(shell.state.activeSessionId, 'first');
          expect(shell.state.selectedProjectPath, _folder);
          expect(opened, 1);
          expect(checked, isEmpty);
          expect(picker.calls, 0);
          final prefs = await SharedPreferences.getInstance();
          expect(
            prefs.getString(kWorkspaceSnapshotPrefsKey),
            snapshot ? old : null,
          );
        },
      );
    }
  }

  test(
    'missing remote default blocks launch including fallback to the embedded agent',
    () async {
      var opened = 0;
      final binding = CodeLabTestBinding(
        project: '/local',
        preferences: {kConnectionDefaultProfileKey: 'remote:build:$_instance'},
        embeddedOpener: ({required cwd, required hostProfile}) async {
          opened++;
          throw StateError('unexpected local agent');
        },
        stdioTransportFactory: (_) {
          opened++;
          return FakeAcpTransport();
        },
      );
      final shell = binding.scope.resolve<CodeLabShellCubit>();
      await shell.startOnLaunch();
      await shell.retryStart();
      expect(opened, 0);
      expect(shell.state.connectionMessage, isNotEmpty);
    },
  );

  test(
    'remote Restart without a local project and rejected session stay remote',
    () async {
      final server = _server(reject: true);
      final binding = CodeLabTestBinding(
        webSocketTransportFactory: (_) => server,
      );
      final shell = binding.scope.resolve<CodeLabShellCubit>();
      await shell.useProfile(_remote);
      await shell.restartAgent();
      expect(_requests(server, initializeMethod), hasLength(1));
      await shell.createSession();
      await pumpEventQueue();
      expect(_requests(server, sessionNewMethod), hasLength(1));
      expect(shell.state.activeSessionId, isNull);
      expect(shell.state.connectionMessage, isNotEmpty);
      expect(binding.scope.resolve<ClientWorkspace>().current.profile, _remote);
    },
  );

  test('a failed remote switch retires the previous local context', () async {
    final h = ShellHarness(
      webSocketTransportFactory: (_) {
        throw StateError('unavailable');
      },
    );
    await h.connect();
    await h.createSession('local');
    await h.cubit.useProfile(_remote);
    await h.cubit.restartAgent();
    await h.settle();

    final parts = h.binding.scope.resolve<CodeLabShellParts>();
    expect(parts.connection.runningProfile, isNull);
    expect(parts.connection.restartTarget, _remote);
    expect(h.cubit.state.connectionMessage, isNotEmpty);
    expect(h.cubit.state.activeSessionId, isNull);
    expect(h.cubit.state.sessions, isEmpty);
    expect(h.cubit.state.selectedProjectPath, _folder);
    expect(h.cubit.state.isRemote, isTrue);
    expect(h.stdioStarts, 1);
  });

  test(
    'a draft keeps the old project until confirmation, then clears on switch',
    () async {
      final server = _server();
      final local = FakeAcpTransport();
      var starts = 0;
      final h = ShellHarness(
        agent: local,
        stdioTransportFactory: (_) =>
            starts++ == 0 ? local : FakeAcpTransport(),
        webSocketTransportFactory: (_) => server,
      );
      await h.connect();
      await h.createSession('old');
      final parts = h.binding.scope.resolve<CodeLabShellParts>();
      parts.activeSession.setComposerDraft('draft');
      await h.cubit.useProfile(_remote);
      await h.cubit.restartAgent();
      expect(h.cubit.state.pendingRestart, isNotNull);
      h.cubit.cancelRestart();
      expect(h.cubit.state.activeSessionId, 'old');
      expect(h.cubit.state.composerDraft, 'draft');
      expect(h.cubit.state.selectedProjectPath, h.project);
      expect(server.sentMessages, isEmpty);
      await h.cubit.restartAgent();
      await h.cubit.confirmRestart();
      await h.settle();
      expect(h.cubit.state.composerDraft, isEmpty);
      expect(h.cubit.state.selectedProjectPath, _folder);
      expect(_requests(server, sessionLoadMethod), isEmpty);
      await h.cubit.useProfile(testStdioProfile);
      await h.cubit.selectProject('/another');
      await h.settle();
      expect(h.cubit.state.selectedProjectPath, '/another');
      expect(
        h.binding.scope.resolve<ClientWorkspace>().current.agentDirectory,
        '/another',
      );
    },
  );

  test(
    'a changed selection cannot redirect a pending restart or permission',
    () async {
      final server = _server();
      final h = ShellHarness(webSocketTransportFactory: (_) => server);
      await h.connect();
      await h.createSession('old');
      final turn = await h.startTurn('run');
      h.requestPermission(
        id: 7,
        sessionId: 'old',
        toolCallId: 'tool',
        title: 'Run',
      );
      await h.cubit.useProfile(_remote);
      await h.cubit.restartAgent();
      expect(h.cubit.state.pendingRestart, isNotNull);
      h.cubit.cancelRestart();
      expect(h.pendingApprovalTexts(), isNotEmpty);
      await h.cubit.restartAgent();
      await h.cubit.useProfile(testStdioProfile);
      await h.cubit.confirmRestart();
      expect(server.sentMessages, isEmpty);
      expect(h.pendingApprovalTexts(), isNotEmpty);
      await h.cubit.useProfile(_remote);
      await h.cubit.restartAgent();
      await h.cubit.confirmRestart();
      await turn.done;
      await h.settle();
      expect(h.pendingApprovalTexts(), isEmpty);
      expect(server.sentMessages.whereType<JsonRpcResponse>(), isEmpty);
      expect(h.cubit.state.selectedProjectPath, _folder);
    },
  );
}
