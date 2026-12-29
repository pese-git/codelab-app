import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'config_support.dart';

/// Раздел `jobs` конфигурации (agent-configuration «Раздел jobs», сценарии
/// «Умолчания», «Диапазон», «Проект только ужесточает», «Ключ журнала вывода
/// не применяется»; design.md change `add-background-jobs`, D12; CFG-3,
/// CFG-5; задача 1.15).
///
/// Красные до задачи 1.16: раздел `jobs` — опаковый (`afterMvpSections`,
/// `_opaque('jobs')` в реестре), у `CoreConfig` нет поля `jobs`.
///
/// Фиксируемый API: `CoreConfig.jobs` типа `JobsConfig` с полями `enabled`
/// (`bool`), `maxRunning` (`int`), `maxDuration` (`Duration`), `bufferBytes`
/// (`int`). Ключ `jobs.poll_interval` (итерация 3, задача 3.4: умолчание `5s`,
/// диапазон `1s..60s`, проект его не задаёт) проверяет группа в конце файла;
/// сценарий «Лимиты фиксируются при открытии сессии» — в
/// `test/host/background_jobs_session_test.dart` (задача 1.17).
void main() {
  Map<String, Object?> jobs(Map<String, Object?> values) => {'jobs': values};

  ConfigTree user(Map<String, Object?> values) =>
      layer(withValues(baseValues(), values));

  ConfigTree project(Map<String, Object?> values) =>
      layer(values, kind: ConfigLayerKind.project);

  group('сценарий «Умолчания»', () {
    test('пустой конфиг: enabled, 4 задачи, 8 ч, 1 МиБ, без not_applied', () {
      final result = load([layer(baseValues())]);

      expect(result.issues, isEmpty, reason: result.issues.join('\n'));
      final j = result.config!.jobs;
      expect(j.enabled, isTrue);
      expect(j.maxRunning, 4);
      expect(j.maxDuration, const Duration(hours: 8));
      expect(j.bufferBytes, 1048576);
      expect(warningsOf(result, 'config.key.not_applied'), isEmpty);
    });

    test('ключи читаются из файла и не дают config.key.not_applied', () {
      final result = load([
        user(
          jobs({
            'enabled': false,
            'max_running': 2,
            'max_duration': '30m',
            'buffer_bytes': 65536,
          }),
        ),
      ]);

      expect(result.issues, isEmpty, reason: result.issues.join('\n'));
      final j = result.config!.jobs;
      expect(j.enabled, isFalse);
      expect(j.maxRunning, 2);
      expect(j.maxDuration, const Duration(minutes: 30));
      expect(j.bufferBytes, 65536);
      expect(warningsOf(result, 'config.key.not_applied'), isEmpty);
    });

    test('раздел jobs больше не «после MVP»: неизвестный ключ — проблема '
        'схемы (CFG-5)', () {
      final result = load([
        user(jobs({'no_such_key': 1})),
      ]);

      final issue = issuesAt(result, 'jobs.no_such_key').single;
      expect(issue.kind, ConfigIssueKind.unknownKey);
      expect(result.config, isNull);
    });
  });

  group('сценарий «Диапазон»', () {
    test('max_running: 0 и 17 дают ConfigIssue с итогом 4, 2 принимается', () {
      final bad0 = load([
        user(jobs({'max_running': 0})),
      ]);
      final bad17 = load([
        user(jobs({'max_running': 17})),
      ]);
      final ok = load([
        user(jobs({'max_running': 2})),
      ]);

      for (final r in [bad0, bad17]) {
        expect(issuesAt(r, 'jobs.max_running'), hasLength(1));
      }
      expect(ok.issues, isEmpty, reason: ok.issues.join('\n'));
      expect(ok.config!.jobs.maxRunning, 2);
    });

    test('границы max_running 1..16, buffer_bytes 65536..16777216', () {
      void expectBounds(String key, {required int lower, required int upper}) {
        for (final value in [lower, upper]) {
          final r = load([
            user(jobs({key: value})),
          ]);
          expect(r.issues, isEmpty, reason: 'jobs.$key=$value ${r.issues}');
        }
        for (final value in [lower - 1, upper + 1]) {
          final r = load([
            user(jobs({key: value})),
          ]);
          expect(
            issuesAt(r, 'jobs.$key'),
            hasLength(1),
            reason: 'jobs.$key=$value',
          );
          expect(r.config, isNull);
        }
      }

      expectBounds('max_running', lower: 1, upper: 16);
      expectBounds('buffer_bytes', lower: 65536, upper: 16777216);
    });

    test('границы max_duration 1m..7d (7 суток — 168h: разбор длительности '
        'знает ms, s, m, h)', () {
      for (final ok in ['1m', '60s', '168h', '10080m']) {
        final r = load([
          user(jobs({'max_duration': ok})),
        ]);
        expect(r.issues, isEmpty, reason: '$ok ${r.issues}');
      }
      for (final bad in ['59s', '0s', '169h', '10081m']) {
        final r = load([
          user(jobs({'max_duration': bad})),
        ]);
        expect(issuesAt(r, 'jobs.max_duration'), hasLength(1), reason: bad);
      }
    });

    test('неверный тип — проблема типа с путём ключа, строкой и столбцом', () {
      final r = load([
        layer(
          withValues(baseValues(), jobs({'max_running': 'many'})),
          source: '/h/config.yaml',
          positions: {'jobs.max_running': const ConfigPosition(9, 16)},
        ),
      ]);

      final issue = issuesAt(r, 'jobs.max_running').single;
      expect(issue.kind, ConfigIssueKind.type);
      expect((issue.line, issue.column), (9, 16));
      expect(issue.source, '/h/config.yaml');
    });

    test('enabled не булево значение — проблема типа', () {
      final r = load([
        user(jobs({'enabled': 'yes'})),
      ]);

      expect(issuesAt(r, 'jobs.enabled').single.kind, ConfigIssueKind.type);
    });
  });

  group('сценарий «Проект только ужесточает» (CFG-3)', () {
    test('global 2, проект 8 и enabled: false → 2 с логом '
        'config.project.untrusted_key и enabled: false', () {
      final r = load([
        user(jobs({'max_running': 2})),
        project(jobs({'max_running': 8, 'enabled': false})),
      ], projectRoot: '/proj');

      expect(r.config!.jobs.maxRunning, 2);
      expect(r.config!.jobs.enabled, isFalse);
      final w = warningsOf(r, 'config.project.untrusted_key').single;
      expect(w.key, 'jobs.max_running');
    });

    test('меньшие значения проекта применяются без предупреждения', () {
      final r = load([
        layer(baseValues()),
        project(
          jobs({
            'max_running': 1,
            'max_duration': '30m',
            'buffer_bytes': 131072,
          }),
        ),
      ], projectRoot: '/proj');

      final j = r.config!.jobs;
      expect(j.maxRunning, 1);
      expect(j.maxDuration, const Duration(minutes: 30));
      expect(j.bufferBytes, 131072);
      expect(warningsOf(r, 'config.project.untrusted_key'), isEmpty);
    });

    test('смягчение отбрасывается по ключам: больше глобального', () {
      final r = load([
        layer(baseValues()),
        project(
          jobs({
            'max_running': 16,
            'max_duration': '48h',
            'buffer_bytes': 1 << 24,
          }),
        ),
      ], projectRoot: '/proj');

      final j = r.config!.jobs;
      expect(j.maxRunning, 4);
      expect(j.maxDuration, const Duration(hours: 8));
      expect(j.bufferBytes, 1048576);
      expect(
        [for (final w in warningsOf(r, 'config.project.untrusted_key')) w.key],
        ['jobs.max_running', 'jobs.max_duration', 'jobs.buffer_bytes'],
      );
    });

    test('enabled: true проекта не отменяет false пользователя', () {
      final back = load([
        user(jobs({'enabled': false})),
        project(jobs({'enabled': true})),
      ], projectRoot: '/proj');

      expect(back.config!.jobs.enabled, isFalse);
      expect(
        warningsOf(back, 'config.project.untrusted_key').single.key,
        'jobs.enabled',
      );
    });

    test('снимок без проекта хранит глобальные значения', () {
      final r = load([
        user(jobs({'max_running': 4})),
        project(jobs({'max_running': 1})),
      ], projectRoot: '/proj');

      expect(r.config!.jobs.maxRunning, 1);
      expect(r.config!.withoutProject!.jobs.maxRunning, 4);
    });
  });

  group('сценарий «Ключ журнала вывода не применяется»', () {
    test('jobs.log_max_bytes даёт config.key.not_applied, остальные ключи '
        'применяются', () {
      final r = load([
        user(jobs({'log_max_bytes': 2097152, 'max_running': 3})),
      ]);

      expect(r.issues, isEmpty, reason: r.issues.join('\n'));
      expect(
        [for (final w in warningsOf(r, 'config.key.not_applied')) w.key],
        ['jobs.log_max_bytes'],
      );
      expect(r.config!.jobs.maxRunning, 3);
    });
  });

  group('ключ jobs.poll_interval (итерация 3, D12, D15.3)', () {
    test('умолчание 5s, значение читается без not_applied', () {
      final byDefault = load([layer(baseValues())]);
      final set = load([
        user(jobs({'poll_interval': '2s'})),
      ]);

      expect(byDefault.config!.jobs.pollInterval, const Duration(seconds: 5));
      expect(set.issues, isEmpty, reason: set.issues.join('\n'));
      expect(set.config!.jobs.pollInterval, const Duration(seconds: 2));
      expect(warningsOf(set, 'config.key.not_applied'), isEmpty);
    });

    test('границы 1s..60s', () {
      for (final ok in ['1s', '60s', '1000ms']) {
        final r = load([
          user(jobs({'poll_interval': ok})),
        ]);
        expect(r.issues, isEmpty, reason: '$ok ${r.issues}');
      }
      for (final bad in ['999ms', '0s', '61s', '2m']) {
        final r = load([
          user(jobs({'poll_interval': bad})),
        ]);
        expect(issuesAt(r, 'jobs.poll_interval'), hasLength(1), reason: bad);
        expect(r.config, isNull);
      }
    });

    test('доверенный проект (trusted_projects) задаёт ключ без '
        'config.project.untrusted_key (agent-configuration «Период опроса и '
        'доверие проекта»)', () {
      final r = load([
        layer(
          withValues(baseValues(), {
            'trusted_projects': ['/proj'],
          }),
        ),
        project(jobs({'poll_interval': '1s'})),
      ], projectRoot: '/proj');

      expect(r.config!.jobs.pollInterval, const Duration(seconds: 1));
      expect(warningsOf(r, 'config.project.untrusted_key'), isEmpty);
    });

    test(
      'проект не задаёт ключ: отбрасывается с config.project.untrusted_key',
      () {
        final r = load([
          layer(baseValues()),
          project(jobs({'poll_interval': '1s'})),
        ], projectRoot: '/proj');

        expect(r.config!.jobs.pollInterval, const Duration(seconds: 5));
        expect(
          warningsOf(r, 'config.project.untrusted_key').single.key,
          'jobs.poll_interval',
        );
      },
    );
  });
}
