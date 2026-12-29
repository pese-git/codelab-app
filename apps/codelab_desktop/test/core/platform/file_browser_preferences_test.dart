// Тесты хранения настроек файлового браузера (задача 4.6 change
// `add-file-tree-ignore-watch-follow`; design.md D6; spec app-settings «Лимит
// наблюдения файлового браузера на странице «General»», сценарий «Значение
// вне диапазона приводится»).
//
// Ключ `codelab.file_browser.watch_limit` (`int`): дефолт 256, диапазон
// [1, 1024]. Чтение не бросает: сбой хранилища даёт 256.

import 'package:codelab_desktop/core/platform/file_browser_preferences.dart';
import 'package:codelab_desktop/core/platform/watch_limit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('normalizeWatchLimit', () {
    test('значение в диапазоне остаётся', () {
      expect(normalizeWatchLimit(8), 8);
      expect(normalizeWatchLimit(1), 1);
      expect(normalizeWatchLimit(1024), 1024);
      expect(normalizeWatchLimit(256), 256);
    });

    test('меньше 1 — дефолт 256', () {
      expect(normalizeWatchLimit(0), 256);
      expect(normalizeWatchLimit(-5), 256);
    });

    test('больше 1024 — клэмп до 1024', () {
      expect(normalizeWatchLimit(1025), 1024);
      expect(normalizeWatchLimit(5000), 1024);
    });

    test('отсутствие и мусор — дефолт 256', () {
      expect(normalizeWatchLimit(null), 256);
      expect(normalizeWatchLimit('many'), 256);
      expect(normalizeWatchLimit('8'), 256);
      expect(normalizeWatchLimit(true), 256);
      expect(normalizeWatchLimit(8.5), 256);
      expect(normalizeWatchLimit(<int>[8]), 256);
    });
  });

  group('SharedPreferencesFileBrowserPreferences', () {
    const preferences = SharedPreferencesFileBrowserPreferences();

    test('ключ хранилища — codelab.file_browser.watch_limit', () {
      expect(kWatchLimitKey, 'codelab.file_browser.watch_limit');
    });

    test('нет ключа — 256', () async {
      SharedPreferences.setMockInitialValues({});

      expect(await preferences.loadWatchLimit(), 256);
    });

    test('сохранённое значение читается', () async {
      SharedPreferences.setMockInitialValues({kWatchLimitKey: 8});

      expect(await preferences.loadWatchLimit(), 8);
    });

    test('значения вне диапазона приводятся при чтении', () async {
      for (final (stored, expected) in <(Object, int)>[
        (0, 256),
        (5000, 1024),
        ('garbage', 256),
      ]) {
        SharedPreferences.setMockInitialValues({kWatchLimitKey: stored});

        expect(await preferences.loadWatchLimit(), expected, reason: '$stored');
      }
    });

    test('сбой хранилища не бросает: 256', () async {
      final failing = SharedPreferencesFileBrowserPreferences(
        open: () => Future.error(StateError('disk is read-only: /secret/x')),
      );

      expect(await failing.loadWatchLimit(), 256);
    });

    test('setWatchLimit пишет приведённое значение', () async {
      SharedPreferences.setMockInitialValues({});

      await preferences.setWatchLimit(8);
      expect(await preferences.loadWatchLimit(), 8);

      await preferences.setWatchLimit(5000);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.get(kWatchLimitKey), 1024);

      await preferences.setWatchLimit(0);
      expect(prefs.get(kWatchLimitKey), 256);
    });

    test('ошибку записи порт не скрывает', () async {
      final failing = SharedPreferencesFileBrowserPreferences(
        open: () => Future.error(StateError('disk is read-only')),
      );

      await expectLater(failing.setWatchLimit(8), throwsStateError);
    });
  });
}
