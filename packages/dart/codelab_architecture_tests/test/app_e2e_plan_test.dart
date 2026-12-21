// Тесты плана прогона интеграционных тестов app по файлам (change
// `add-windows-e2e-ci`, D3, D4). Логика лежит в корневом
// `tool/e2e/app_e2e_plan.dart` без зависимостей, а тест — здесь, в пакете
// сторожей monorepo, как у `ci_scope_test.dart`.

import 'package:test/test.dart';

import '../../../../tool/e2e/app_e2e_plan.dart';

void main() {
  group('fileOutcome', () {
    test('0 - passed, 79 - skipped, остальное - failed', () {
      expect(fileOutcome(0), FileOutcome.passed);
      expect(fileOutcome(79), FileOutcome.skipped);
      expect(fileOutcome(1), FileOutcome.failed);
      expect(fileOutcome(-1), FileOutcome.failed);
    });
  });

  group('runExitCode', () {
    test('упавший файл не останавливает прогон и даёт код 1', () {
      final outcomes = [0, 1, 0].map(fileOutcome).toList();
      expect(outcomes, [
        FileOutcome.passed,
        FileOutcome.failed,
        FileOutcome.passed,
      ]);
      expect(runExitCode(outcomes), 1);
    });

    test('файл без тестов - пропуск, код 0', () {
      final outcomes = [79, 0].map(fileOutcome).toList();
      expect(outcomes, [FileOutcome.skipped, FileOutcome.passed]);
      expect(runExitCode(outcomes), 0);
    });

    test('пустой список - код 0', () {
      expect(runExitCode(const []), 0);
    });
  });

  group('e2eDartExecutable', () {
    test('на Windows - dart.exe из кэша FVM-закреплённого SDK', () {
      final path = e2eDartExecutable('/repo', windows: true);
      expect(
        path,
        endsWith('.fvm/flutter_sdk/bin/cache/dart-sdk/bin/dart.exe'),
      );
      expect(path, startsWith('/repo'));
    });

    test('на остальных ОС - bin/dart', () {
      expect(
        e2eDartExecutable('/repo', windows: false),
        endsWith('.fvm/flutter_sdk/bin/dart'),
      );
    });
  });

  group('flutterTestArgs', () {
    test('содержит файл, устройство и CODELAB_E2E_DART', () {
      final dart = e2eDartExecutable('/repo', windows: true);
      final args = flutterTestArgs(
        'integration_test/fs_flow_test.dart',
        'windows',
        dart,
      );
      expect(args.take(3), [
        'flutter',
        'test',
        'integration_test/fs_flow_test.dart',
      ]);
      expect(args, containsAllInOrder(['-d', 'windows']));
      expect(args, contains('--dart-define=CODELAB_E2E_DART=$dart'));
      expect(args.any((a) => a.endsWith('dart.exe')), isTrue);
    });

    test(
      'на macOS - -d macos и CODELAB_E2E_DART на .fvm/flutter_sdk/bin/dart',
      () {
        // Характеризационный (change add-macos-e2e-ci, 1.3, D7): раннер
        // не зависит от ОС, для macOS код не меняется.
        final dart = e2eDartExecutable('/repo', windows: false);
        final args = flutterTestArgs(
          'integration_test/fs_flow_test.dart',
          'macos',
          dart,
        );
        expect(args, containsAllInOrder(['-d', 'macos']));
        expect(args, contains('--dart-define=CODELAB_E2E_DART=$dart'));
        expect(dart, endsWith('.fvm/flutter_sdk/bin/dart'));
      },
    );

    test(
      'на Linux - -d linux и CODELAB_E2E_DART на .fvm/flutter_sdk/bin/dart',
      () {
        // Характеризационный (change add-linux-e2e-ci, 1.2, D8): раннер не
        // зависит от ОС, для Linux код не меняется.
        final dart = e2eDartExecutable('/repo', windows: false);
        final args = flutterTestArgs(
          'integration_test/fs_flow_test.dart',
          'linux',
          dart,
        );
        expect(args, containsAllInOrder(['-d', 'linux']));
        expect(args, contains('--dart-define=CODELAB_E2E_DART=$dart'));
        expect(dart, endsWith('.fvm/flutter_sdk/bin/dart'));
      },
    );

    test('extra добавляется в конец', () {
      final args = flutterTestArgs(
        'integration_test/a_test.dart',
        'windows',
        'dart',
        extra: ['--exclude-tags', 'scripted-only'],
      );
      expect(args.sublist(args.length - 2), [
        '--exclude-tags',
        'scripted-only',
      ]);
    });
  });

  group('appE2eFiles', () {
    final listing = [
      'integration_test/fs_flow_test.dart',
      'integration_test/flutter_test_config.dart',
      'integration_test/support/e2e_agent.dart',
      'integration_test/agents_pane_flow_test.dart',
    ];

    test('сортирует и отбрасывает конфиг и support', () {
      expect(appE2eFiles(listing), [
        'integration_test/agents_pane_flow_test.dart',
        'integration_test/fs_flow_test.dart',
      ]);
    });

    test('явно переданные файлы - из набора, в порядке сортировки', () {
      expect(
        appE2eFiles(listing, only: ['integration_test/fs_flow_test.dart']),
        ['integration_test/fs_flow_test.dart'],
      );
    });

    test('неизвестный файл - ошибка с его именем', () {
      expect(
        () => appE2eFiles(listing, only: ['integration_test/nope_test.dart']),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('integration_test/nope_test.dart'),
          ),
        ),
      );
    });

    test('flutter_test_config.dart как явный файл - ошибка', () {
      expect(
        () => appE2eFiles(
          listing,
          only: ['integration_test/flutter_test_config.dart'],
        ),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('isValidE2eDevice', () {
    test('обычные имена устройств допустимы', () {
      for (final d in ['windows', 'macos', 'linux', 'my-dev_1']) {
        expect(isValidE2eDevice(d), isTrue, reason: d);
      }
    });

    test('пустое, с пробелом, символами оболочки, заглавными - нет', () {
      for (final d in ['', 'a b', 'win&calc', 'x;y', r'$(x)', 'Windows']) {
        expect(isValidE2eDevice(d), isFalse, reason: d);
      }
    });
  });
}
