// Строка «Keep the computer awake while a session is working» в
// `StartupSettingsCubit` (задача 3.3 change `add-session-management-actions`;
// spec app-settings «Запрет сна во время активной сессии на странице General»;
// design.md D6).
//
// Cubit владеет значением строки и сбоем записи; применение к локу — дело
// `KeepAwakeController`, запись — порт `KeepAwakePreferences`. Переключение
// применяется немедленно, сбой записи оставляет выбранное положение и
// показывает `Retry`.

import 'package:codelab_client_core/codelab_client_core.dart'
    show WorkspaceState;
import 'package:codelab_desktop/core/platform/keep_awake_preferences.dart';
import 'package:codelab_desktop/core/platform/startup_preferences.dart';
import 'package:codelab_desktop/features/settings/application/startup_settings_cubit.dart';
import 'package:codelab_desktop/features/workbench/application/keep_awake_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/fake_client_workspace.dart';
import '../../../support/fake_system_sleep_blocker.dart';
import '../../../support/recording_logger.dart';

final class _StartupPort implements StartupPreferences {
  @override
  Future<StartupLoad> load() async => const StartupLoad(true);

  @override
  Future<void> save(bool reopenLastProject) async {}
}

final class _KeepAwakePort implements KeepAwakePreferences {
  _KeepAwakePort({this.stored = true});

  bool stored;
  final saves = <bool>[];
  Object? saveError;

  @override
  Future<bool> load() async => stored;

  @override
  Future<void> save(bool enabled) async {
    saves.add(enabled);
    if (saveError case final error?) {
      throw error;
    }
  }
}

void main() {
  late FakeClientWorkspace workspace;
  late FakeSystemSleepBlocker blocker;
  late _KeepAwakePort port;
  late RecordingLogger logger;
  late KeepAwakeController controller;
  late StartupSettingsCubit cubit;

  Future<void> make({bool supported = true, bool stored = true}) async {
    workspace = FakeClientWorkspace(const WorkspaceState());
    blocker = FakeSystemSleepBlocker(isSupported: supported);
    port = _KeepAwakePort(stored: stored);
    logger = RecordingLogger();
    controller = KeepAwakeController(
      workspace: workspace,
      blocker: blocker,
      preferences: port,
      logger: logger,
    );
    await controller.ready;
    cubit = StartupSettingsCubit(
      preferences: _StartupPort(),
      keepAwake: controller,
      keepAwakePreferences: port,
      logger: logger,
    );
    addTearDown(() async {
      await cubit.close();
      await controller.dispose();
      await workspace.close();
    });
  }

  test('without the collaborators the row is unsupported and on', () async {
    final bare = StartupSettingsCubit(preferences: _StartupPort());
    addTearDown(bare.close);

    await bare.load();

    expect(bare.state.keepAwake, isTrue);
    expect(bare.state.keepAwakeSupported, isFalse);
  });

  test('load reads the stored value and the platform support', () async {
    await make(stored: false);

    await cubit.load();

    expect(cubit.state.keepAwake, isFalse);
    expect(cubit.state.keepAwakeSupported, isTrue);
    expect(cubit.state.reopenLastProject, isTrue);
  });

  test('selecting writes at once and applies to the controller', () async {
    await make();

    await cubit.selectKeepAwake(false);

    expect(cubit.state.keepAwake, isFalse);
    expect(cubit.state.keepAwakeSaveFailed, isFalse);
    expect(port.saves, [false]);
    expect(controller.enabled, isFalse);
  });

  test('a save failure keeps the chosen position, shows the failure and '
      'logs only the error type', () async {
    await make();
    port.saveError = StateError('/secret/path');

    await cubit.selectKeepAwake(false);

    expect(cubit.state.keepAwake, isFalse);
    expect(cubit.state.keepAwakeSaveFailed, isTrue);
    expect(controller.enabled, isFalse);
    expect(
      logger.entries.where(
        (e) => e['event'] == 'settings.keep_awake_save_failed',
      ),
      hasLength(1),
    );
    expect(logger.entries.toString(), isNot(contains('secret')));
  });

  test('retry repeats the write of the chosen value', () async {
    await make();
    port.saveError = StateError('disk');
    await cubit.selectKeepAwake(false);

    port.saveError = null;
    await cubit.retryKeepAwake();

    expect(port.saves, [false, false]);
    expect(cubit.state.keepAwakeSaveFailed, isFalse);
  });

  test(
    'the reopen row and the keep-awake row do not overwrite each other',
    () async {
      await make();
      await cubit.load();

      await cubit.select(false);
      await cubit.selectKeepAwake(false);

      expect(cubit.state.reopenLastProject, isFalse);
      expect(cubit.state.keepAwake, isFalse);
    },
  );

  test('an unsupported platform: selecting is ignored', () async {
    await make(supported: false);

    await cubit.selectKeepAwake(false);

    expect(port.saves, isEmpty);
  });
}
