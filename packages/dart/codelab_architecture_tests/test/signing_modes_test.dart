// D19а, D20: stdout целиком попадает в GITHUB_OUTPUT. Проверяем настоящий CLI
// без pub get, чтобы ошибка или аннотация не стала ещё одним выходом verify.
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/repo_root.dart';

void main() {
  final script = p.join(
    repoRoot(),
    'tool',
    'release',
    'windows_signing_mode.dart',
  );
  late File config;

  setUpAll(() {
    final dir = Directory.systemTemp.createTempSync('signing_modes_');
    addTearDown(() => dir.deleteSync(recursive: true));
    config = File(p.join(dir.path, 'package_config.json'))
      ..writeAsStringSync('{"configVersion":2,"packages":[]}');
  });

  Future<ProcessResult> run(
    String ref, {
    String? windows,
    String? macos,
    String event = 'push',
  }) {
    // Под flutter test исполняемый файл теста — flutter_tester, не Dart.
    final exe = Platform.resolvedExecutable;
    return Process.run(
      p.basenameWithoutExtension(exe) == 'dart' ? exe : 'dart',
      ['--packages=${config.path}', script],
      includeParentEnvironment: false,
      environment: {
        'PATH': Platform.environment['PATH'] ?? '',
        'GITHUB_EVENT_NAME': event,
        'GITHUB_REF_NAME': ref,
        'WINDOWS_SIGNING_MODE': ?windows,
        'MACOS_SIGNING_MODE': ?macos,
      },
    );
  }

  void expectModes(ProcessResult result, String windows, String macos) {
    expect(result.exitCode, 0, reason: result.stderr.toString());
    expect(
      result.stdout,
      'windows_signing_mode=$windows\nmacos_signing_mode=$macos\n',
    );
  }

  for (final tag in [
    'v0.1.1',
    'v0.2.0-beta.1',
    'v1.0.0-rc.1',
    'v1.0.0',
    'v2.0.0',
    'v2.0.0-beta.1',
  ]) {
    for (final value in [null, '', 'signed', 'unsigned']) {
      test('$tag, обе настройки «$value»', () async {
        final result = await run(tag, windows: value, macos: value);
        final unsigned = value == 'unsigned' && tag.startsWith('v0.');
        final expected = unsigned ? 'unsigned' : 'signed';
        expectModes(result, expected, expected);
        if (value == 'unsigned' && !unsigned) {
          expect(result.stderr, startsWith('::warning::'));
          expect(result.stderr, contains('MACOS_SIGNING_MODE'));
          expect(result.stderr, contains('WINDOWS_SIGNING_MODE'));
        } else {
          expect(result.stderr, isEmpty);
        }
      });
    }
  }

  for (final other in [null, '', 'signed']) {
    for (final tag in ['v0.1.1', 'v0.2.0-beta.1']) {
      test('$tag, unsigned только одной платформы, вторая «$other»', () async {
        expectModes(
          await run(tag, windows: 'unsigned', macos: other),
          'unsigned',
          'signed',
        );
        expectModes(
          await run(tag, windows: other, macos: 'unsigned'),
          'signed',
          'unsigned',
        );
      });
    }
  }

  test('ручной прогон игнорирует обе настройки и имя ветки', () async {
    for (final ref in ['develop', 'v1.0.0']) {
      final result = await run(
        ref,
        windows: 'typo',
        macos: 'typo',
        event: 'workflow_dispatch',
      );
      expectModes(result, 'dry-run', 'dry-run');
      expect(result.stderr, isEmpty);
    }
  });

  for (final value in ['UNSIGNED', 'unsigned ', 'dry-run', 'typo']) {
    for (final platform in ['MACOS', 'WINDOWS']) {
      test(
        'ошибка $platform «$value» не оставляет частичного выхода',
        () async {
          for (final tag in [
            'v0.1.1',
            'v1.0.0-rc.1',
            'v1.0.0',
            'v2.0.0',
            'v2.0.0-beta.1',
          ]) {
            final result = await run(
              tag,
              windows: platform == 'WINDOWS' ? value : 'signed',
              macos: platform == 'MACOS' ? value : 'signed',
            );
            expect(result.exitCode, 1);
            expect(result.stdout, isEmpty);
            expect(result.stderr, startsWith('::error::'));
            expect(result.stderr, contains('${platform}_SIGNING_MODE'));
          }
        },
      );
    }
  }

  test('ошибка события или тега не разрешает выпуск без подписи', () async {
    for (final (event, ref) in [
      ('push', 'v0.invalid'),
      ('pull_request', 'v0.1.1'),
    ]) {
      final result = await run(
        ref,
        windows: 'unsigned',
        macos: 'unsigned',
        event: event,
      );
      expect(result.exitCode, 1);
      expect(result.stdout, isEmpty);
      expect(result.stderr, startsWith('::error::'));
    }
  });
}
