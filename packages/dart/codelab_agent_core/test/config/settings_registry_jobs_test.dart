import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'config_support.dart';

/// Дескрипторы `jobs.*` в реестре настроек (agent-configuration «Раздел
/// jobs», абзац про `SettingsRegistry`; design.md change
/// `add-background-jobs`, D12; задача 1.15): `jobs.enabled` — `shared` с
/// `restartRequired: true`, остальные ключи итерации 1 — `fileOnly`, `min` и
/// `max` совпадают со схемой.
///
/// Красные до задачи 1.16: `jobs` — один опаковый дескриптор `map`, листьев
/// нет. Отдельный файл, а не правка `settings_registry_complete_test.dart`:
/// полнота реестра сверяет умолчания с `resolvedDefaults()`, которая
/// ссылается на `config.jobs`, и правка сломала бы компиляцию всего файла до
/// реализации. Реализация 1.16 добавляет в `resolvedDefaults()` строки
/// `jobs.*` и `jobs.enabled` в `restartKeyPatterns` того файла.
void main() {
  test('jobs.enabled: shared, bool, умолчание true, нужен перезапуск', () {
    final d = SettingsRegistry.lookup('jobs.enabled');

    expect(d, isNotNull);
    expect(d!.key, 'jobs.enabled', reason: 'лист, а не опаковый раздел jobs');
    expect(d.scope, SettingScope.shared);
    expect(d.type, SettingType.bool);
    expect(d.defaultValue, true);
    expect(d.restartRequired, isTrue);
    expect(d.label, isNotEmpty);
    expect(d.description, isNotEmpty);
    expect(d.fileOnlyReason, isNull);
  });

  group('остальные ключи итерации 1 — fileOnly', () {
    // (ключ, тип, умолчание, min, max); границы длительности — в секундах
    // (`1m`..`7d`), как умолчание `subagents.*` хранит секунды в строке.
    final table = <(String, SettingType, Object?, num?, num?)>[
      ('jobs.max_running', SettingType.int, 4, 1, 16),
      ('jobs.max_duration', SettingType.duration, null, null, null),
      ('jobs.buffer_bytes', SettingType.int, 1048576, 65536, 16777216),
      // 3.9: `jobs.poll_interval` — duration, умолчание `5s`. Границы
      // `1s`..`60s` дескриптор не хранит (как у `config.poll_interval`: у
      // длительностей реестра `min`/`max` пусты), они проверяются схемой
      // (`config_jobs_test`) и названы в описании — тест ниже.
      ('jobs.poll_interval', SettingType.duration, '5s', null, null),
    ];

    test('scope fileOnly с причиной, без перезапуска, раздел и подписи', () {
      for (final (key, type, defaultValue, min, max) in table) {
        final d = SettingsRegistry.lookup(key);

        expect(d, isNotNull, reason: key);
        expect(d!.key, key, reason: key);
        expect(d.scope, SettingScope.fileOnly, reason: key);
        expect(d.fileOnlyReason, isNotEmpty, reason: key);
        expect(d.type, type, reason: key);
        expect(d.restartRequired, isFalse, reason: key);
        expect(d.label, isNotEmpty, reason: key);
        expect(d.description, isNotEmpty, reason: key);
        if (type != SettingType.duration || key == 'jobs.poll_interval') {
          expect(d.defaultValue, defaultValue, reason: key);
        }
        expect(d.min, min, reason: key);
        expect(d.max, max, reason: key);
      }
    });

    test('poll_interval: границы 1s..60s названы в описании', () {
      final d = SettingsRegistry.lookup('jobs.poll_interval')!;

      expect(d.description, allOf(contains('1s'), contains('60s')));
    });

    test('max_duration: умолчание 8h, дескриптор не противоречит схеме', () {
      final d = SettingsRegistry.lookup('jobs.max_duration')!;
      final loaded = load([layer(baseValues())]).config!;

      expect(loaded.jobs.maxDuration, const Duration(hours: 8));
      // Умолчание длительности в реестре — строка `<n>s` (как у
      // `subagents.max_duration`).
      expect(d.defaultValue, '${const Duration(hours: 8).inSeconds}s');
    });
  });

  test('опакового дескриптора jobs больше нет', () {
    final opaque = SettingsRegistry.all.where((d) => d.key == 'jobs');

    expect(opaque, isEmpty);
  });

  test('jobs.log_max_bytes не получает редактируемого дескриптора shared: '
      'ключ с applied: false', () {
    final d = SettingsRegistry.lookup('jobs.log_max_bytes');

    // Дескриптор нужен тесту полноты (каждый лист схемы покрыт), но клиент
    // его не редактирует (D4 change `add-config-writer-and-reload`).
    expect(d, isNotNull);
    expect(d!.key, 'jobs.log_max_bytes');
    expect(d.scope, SettingScope.fileOnly);
  });
}
