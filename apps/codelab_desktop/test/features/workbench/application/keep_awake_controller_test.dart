// Контроллер запрета сна (задача 3.1 change `add-session-management-actions`;
// spec app-settings «Запрет сна во время активной сессии на странице General»;
// design.md D6, Q2; platform-integration §40а).
//
// Контроллер ref-counted: один системный лок на любое число активных сессий
// (идущий ход или ожидание approval — `SessionStatusView.isBusy`), берётся на
// переходе 0 -> N, отпускается на N -> 0, при выключении настройки, разрыве
// соединения, удалении сессии и закрытии. Сбой порта — только журнал
// `keepawake.acquire.failed`, ход не падает.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' show SessionId;
import 'package:codelab_client_acp/codelab_client_acp.dart'
    show ConnectionFailureReason;
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:codelab_desktop/core/platform/keep_awake_preferences.dart';
import 'package:codelab_desktop/features/workbench/application/keep_awake_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/fake_client_workspace.dart';
import '../../../support/fake_system_sleep_blocker.dart';
import '../../../support/recording_logger.dart';

final class _MemoryPreferences implements KeepAwakePreferences {
  _MemoryPreferences([this.stored = true]);

  bool stored;

  @override
  Future<bool> load() async => stored;

  @override
  Future<void> save(bool enabled) async => stored = enabled;
}

SessionSummaryView _session(String id, SessionStatusView status) =>
    SessionSummaryView(id: SessionId(id), cwd: '/work', status: status);

WorkspaceState _state(
  List<SessionSummaryView> sessions, {
  ConnectionView connection = const ConnectionView.connected(),
}) => WorkspaceState(connection: connection, sessions: sessions);

void main() {
  late FakeClientWorkspace workspace;
  late FakeSystemSleepBlocker blocker;
  late RecordingLogger logger;
  late _MemoryPreferences preferences;
  late KeepAwakeController controller;

  Future<void> start({bool stored = true, bool supported = true}) async {
    workspace = FakeClientWorkspace(_state(const []));
    blocker = FakeSystemSleepBlocker(isSupported: supported);
    logger = RecordingLogger();
    preferences = _MemoryPreferences(stored);
    controller = KeepAwakeController(
      workspace: workspace,
      blocker: blocker,
      preferences: preferences,
      logger: logger,
    );
    await controller.ready;
  }

  Future<void> emit(
    List<SessionSummaryView> sessions, {
    ConnectionView connection = const ConnectionView.connected(),
  }) async {
    workspace.emit(_state(sessions, connection: connection));
    await pumpEventQueue();
  }

  tearDown(() async {
    await controller.dispose();
    await workspace.close();
  });

  test(
    'a turn takes the lock once; when it ends the lock is released',
    () async {
      await start();

      await emit([_session('a', SessionStatusView.running)]);
      expect(blocker.calls, ['acquire']);

      await emit([_session('a', SessionStatusView.idle)]);
      expect(blocker.calls, ['acquire', 'release']);
    },
  );

  test('two sessions: one lock; it stays until the second turn ends', () async {
    await start();

    await emit([
      _session('a', SessionStatusView.running),
      _session('b', SessionStatusView.running),
    ]);
    await emit([
      _session('a', SessionStatusView.idle),
      _session('b', SessionStatusView.running),
    ]);

    expect(blocker.calls, ['acquire']);
    expect(controller.activeSessions, 1);

    await emit([
      _session('a', SessionStatusView.idle),
      _session('b', SessionStatusView.idle),
    ]);
    expect(blocker.calls, ['acquire', 'release']);
  });

  test('cancelling counts as active, a not-loaded session does not', () async {
    await start();

    await emit([
      _session('a', SessionStatusView.cancelling),
      _session('b', SessionStatusView.notLoaded),
    ]);

    expect(blocker.calls, ['acquire']);
    expect(controller.activeSessions, 1);
  });

  test('switching the setting off releases at once; on takes it again while '
      'a turn runs', () async {
    await start();
    await emit([_session('a', SessionStatusView.running)]);

    await controller.setEnabled(false);
    expect(blocker.calls, ['acquire', 'release']);

    await controller.setEnabled(true);
    expect(blocker.calls, ['acquire', 'release', 'acquire']);
  });

  test('the setting is off by the stored value: no lock', () async {
    await start(stored: false);

    await emit([_session('a', SessionStatusView.running)]);

    expect(blocker.calls, isEmpty);
    expect(controller.enabled, isFalse);
  });

  test('the connection is lost: the lock is released', () async {
    await start();
    await emit([_session('a', SessionStatusView.running)]);

    await emit(
      [_session('a', SessionStatusView.running)],
      connection: const ConnectionView.lost(
        reason: ConnectionFailureReason.disconnected,
        message: 'x',
      ),
    );

    expect(blocker.calls, ['acquire', 'release']);
  });

  test('the session is deleted: the lock is released', () async {
    await start();
    await emit([_session('a', SessionStatusView.running)]);

    await emit(const []);

    expect(blocker.calls, ['acquire', 'release']);
  });

  test('dispose releases a held lock and ignores later states', () async {
    await start();
    await emit([_session('a', SessionStatusView.running)]);

    await controller.dispose();
    await emit([_session('a', SessionStatusView.running)]);

    expect(blocker.calls, ['acquire', 'release']);
  });

  test('an acquire failure is logged without the error text and does not '
      'throw; the next turn tries again', () async {
    await start();
    blocker.failAcquire = true;

    await emit([_session('a', SessionStatusView.running)]);

    final entries = logger.entries
        .where((e) => e['event'] == 'keepawake.acquire.failed')
        .toList();
    expect(entries, hasLength(1));
    expect(entries.single.toString(), isNot(contains('secret')));
    expect(blocker.held, 0);

    blocker.failAcquire = false;
    await emit([_session('a', SessionStatusView.idle)]);
    await emit([_session('a', SessionStatusView.running)]);
    expect(blocker.held, 1);
  });

  test('a failed acquire is not retried on every state while the turn '
      'goes on (one log per episode)', () async {
    await start();
    blocker.failAcquire = true;

    await emit([_session('a', SessionStatusView.running)]);
    await emit([
      _session('a', SessionStatusView.running),
      _session('b', SessionStatusView.notLoaded),
    ]);

    expect(
      logger.entries.where((e) => e['event'] == 'keepawake.acquire.failed'),
      hasLength(1),
    );
  });

  test('an unsupported platform: the port is never called', () async {
    await start(supported: false);

    await emit([_session('a', SessionStatusView.running)]);

    expect(controller.isSupported, isFalse);
    expect(blocker.calls, isEmpty);
  });

  test('a release failure is logged and does not throw', () async {
    await start();
    await emit([_session('a', SessionStatusView.running)]);
    blocker.failRelease = true;

    await emit([_session('a', SessionStatusView.idle)]);

    expect(
      logger.entries.where((e) => e['event'] == 'keepawake.release.failed'),
      hasLength(1),
    );
  });
}
