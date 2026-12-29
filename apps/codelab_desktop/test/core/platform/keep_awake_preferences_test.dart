// Хранение настройки «Keep the computer awake while a session is working»
// (задача 3.3 change `add-session-management-actions`; spec app-settings
// «Запрет сна во время активной сессии на странице General»).
//
// Ключ `codelab.keep_awake.during_turn` (`bool`): включённое значение (по
// умолчанию) — ключа нет, как у `codelab.workspace.reopen_last_project`.
// Нечитаемое значение читается как включённое и не перезаписывается.

import 'package:codelab_desktop/core/platform/keep_awake_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const preferences = SharedPreferencesKeepAwakePreferences();

  test('the key is codelab.keep_awake.during_turn', () {
    expect(kKeepAwakeKey, 'codelab.keep_awake.during_turn');
  });

  test('no key: enabled by default', () async {
    SharedPreferences.setMockInitialValues({});

    expect(await preferences.load(), isTrue);
  });

  test('false reads as disabled, true as enabled', () async {
    SharedPreferences.setMockInitialValues({kKeepAwakeKey: false});
    expect(await preferences.load(), isFalse);

    SharedPreferences.setMockInitialValues({kKeepAwakeKey: true});
    expect(await preferences.load(), isTrue);
  });

  test('a non-bool value reads as enabled and is not overwritten', () async {
    SharedPreferences.setMockInitialValues({kKeepAwakeKey: 'oops'});

    expect(await preferences.load(), isTrue);
    expect((await SharedPreferences.getInstance()).get(kKeepAwakeKey), 'oops');
  });

  test('save(true) removes the key, save(false) stores false', () async {
    SharedPreferences.setMockInitialValues({kKeepAwakeKey: false});
    await preferences.save(true);
    expect(
      (await SharedPreferences.getInstance()).containsKey(kKeepAwakeKey),
      isFalse,
    );

    await preferences.save(false);
    expect(
      (await SharedPreferences.getInstance()).getBool(kKeepAwakeKey),
      isFalse,
    );
  });

  test(
    'a storage failure on load reads as enabled; on save it is thrown',
    () async {
      final failing = SharedPreferencesKeepAwakePreferences(
        open: () => Future<SharedPreferences>.error(StateError('disk')),
      );

      expect(await failing.load(), isTrue);
      await expectLater(failing.save(false), throwsA(isA<StateError>()));
    },
  );
}
