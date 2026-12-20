// D20: stdout целиком попадает в GITHUB_OUTPUT. Проверяем настоящий CLI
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
    final dir = Directory.systemTemp.createTempSync('windows_signing_mode_');
    addTearDown(() => dir.deleteSync(recursive: true));
    config = File(p.join(dir.path, 'package_config.json'))
      ..writeAsStringSync('{"configVersion":2,"packages":[]}');
  });

  Future<ProcessResult> run(String ref, String? mode, {String event = 'push'}) {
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
        'WINDOWS_SIGNING_MODE': ?mode,
      },
    );
  }

  for (final (tag, value, expected) in [
    ('v0.1.1', null, 'signed'),
    ('v0.1.1', '', 'signed'),
    ('v0.1.1', 'signed', 'signed'),
    ('v0.1.1', 'unsigned', 'unsigned'),
    ('v0.2.0-beta.1', 'unsigned', 'unsigned'),
    ('v1.0.0', 'signed', 'signed'),
    ('v1.0.0-rc.1', 'unsigned', 'signed'),
    ('v1.0.0', 'unsigned', 'signed'),
    ('v2.0.0', 'unsigned', 'signed'),
    ('v2.0.0-beta.1', 'unsigned', 'signed'),
  ]) {
    test('$tag, настройка «$value» → $expected', () async {
      final result = await run(tag, value);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      expect(result.stdout, 'windows_signing_mode=$expected\n');
      if (value == 'unsigned' && expected == 'signed') {
        expect(result.stderr, startsWith('::warning::'));
      } else {
        expect(result.stderr, isEmpty);
      }
    });
  }

  test('ручной прогон игнорирует настройку и имя ветки', () async {
    final result = await run('develop', 'typo', event: 'workflow_dispatch');
    expect(result.exitCode, 0);
    expect(result.stdout, 'windows_signing_mode=dry-run\n');
    expect(result.stderr, isEmpty);
  });

  for (final value in ['UNSIGNED', 'unsigned ', 'dry-run', 'typo']) {
    test('неизвестное значение «$value» запрещено даже на 1.x', () async {
      for (final tag in ['v0.1.1', 'v1.0.0']) {
        final result = await run(tag, value);
        expect(result.exitCode, 1);
        expect(result.stdout, isEmpty);
        expect(result.stderr, startsWith('::error::'));
        expect(result.stderr, contains('WINDOWS_SIGNING_MODE'));
      }
    });
  }

  test('ошибка события или тега не разрешает выпуск без подписи', () async {
    for (final (event, ref) in [
      ('push', 'v0.invalid'),
      ('pull_request', 'v0.1.1'),
    ]) {
      final result = await run(ref, 'unsigned', event: event);
      expect(result.exitCode, 1);
      expect(result.stdout, isEmpty);
      expect(result.stderr, startsWith('::error::'));
    }
  });
}
