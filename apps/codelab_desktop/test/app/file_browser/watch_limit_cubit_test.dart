// Тесты `WatchLimitCubit` — единственного владельца лимита наблюдения панели
// Files (задача 4.7 change `add-file-tree-ignore-watch-follow`; design.md D6;
// spec app-settings «Лимит наблюдения файлового браузера на странице
// «General»»).

import 'package:codelab_desktop/app/file_browser/watch_limit_cubit.dart';
import 'package:codelab_desktop/core/platform/file_browser_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/recording_logger.dart';

final class _Preferences implements FileBrowserPreferences {
  _Preferences({this.stored = 256, this.failSave = false});

  int stored;
  bool failSave;
  final saves = <int>[];

  @override
  Future<int> loadWatchLimit() async => stored;

  @override
  Future<void> setWatchLimit(int value) async {
    saves.add(value);
    if (failSave) throw StateError('disk is read-only: /secret/path');
    stored = value;
  }
}

void main() {
  test('starts at 256 and then shows the stored value', () async {
    final cubit = WatchLimitCubit(preferences: _Preferences(stored: 8));
    addTearDown(cubit.close);
    expect(cubit.state, 256);

    await pumpEventQueue();

    expect(cubit.state, 8);
  });

  test('select applies the value at once and writes it', () async {
    final preferences = _Preferences();
    final cubit = WatchLimitCubit(preferences: preferences);
    addTearDown(cubit.close);
    await pumpEventQueue();

    final write = cubit.select(32);
    expect(cubit.state, 32, reason: 'applied before the write');
    await write;

    expect(preferences.saves, [32]);
  });

  test('values out of range are normalized', () async {
    final preferences = _Preferences();
    final cubit = WatchLimitCubit(preferences: preferences);
    addTearDown(cubit.close);
    await pumpEventQueue();

    await cubit.select(5000);
    expect(cubit.state, 1024);
    await cubit.select(0);
    expect(cubit.state, 256);
    expect(preferences.saves, [1024, 256]);
  });

  test(
    'a write failure keeps the value and logs only the error type',
    () async {
      final logger = RecordingLogger();
      final cubit = WatchLimitCubit(
        preferences: _Preferences(failSave: true),
        logger: logger,
      );
      addTearDown(cubit.close);
      await pumpEventQueue();

      await cubit.select(8);

      expect(cubit.state, 8);
      final entry = logger.entries.singleWhere(
        (e) => e['event'] == 'settings.watch_limit_save_failed',
      );
      expect(entry['error_type'], 'StateError');
      expect('$entry', isNot(contains('/secret')));
    },
  );

  test('a selection made before the load finishes wins', () async {
    final cubit = WatchLimitCubit(preferences: _Preferences(stored: 8));
    addTearDown(cubit.close);

    await cubit.select(64);
    await pumpEventQueue();

    expect(cubit.state, 64);
  });
}
