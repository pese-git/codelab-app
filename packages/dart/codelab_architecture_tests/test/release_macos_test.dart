// D19, D22. Успешный запуск notarytool ещё не означает принятия файла.
// Проверяем решение скрипта и состав диагностики без доступа к ключам Apple.
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/repo_root.dart';

void main() {
  const uuid = '8a03ae55-ec8f-4599-aaa0-3a0123456789';
  final source = File(
    p.join(repoRoot(), 'tool', 'release', 'macos.sh'),
  ).readAsStringSync().replaceAll('\r\n', '\n');

  // D19а. Заглушки разрешают проверить упаковку и на Linux. Пустой PATH
  // исключает обращение к настоящим утилитам подписи и сети.
  for (final (event, ref, version, allowed) in [
    ('push', 'refs/tags/v0.1.1', '0.1.1', true),
    ('push', 'refs/tags/v0.2.0-beta.1', '0.2.0-beta.1', true),
    ('push', 'refs/tags/v1.0.0-rc.1', '1.0.0-rc.1', false),
    ('push', 'refs/tags/v2.0.0', '2.0.0', false),
    ('push', 'refs/heads/v0.1.1', '0.1.1', false),
    ('push', 'refs/tags/v0.1.2', '0.1.1', false),
    ('workflow_dispatch', 'refs/tags/v0.1.1', '0.1.1', false),
  ]) {
    test('unsigned: $event $ref, версия $version', () async {
      final tmp = Directory.systemTemp.createTempSync('macos_unsigned_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final result = await Process.run(
        '/bin/bash',
        [
          '-c',
          r'''
mkdir() { /bin/mkdir "$@"; }
ditto() { /bin/mkdir "$4/codelab_app.app"; }
ln() { :; }
install() { echo "copy $4"; }
hdiutil() { echo "image ${!#}"; }
''' +
              source,
          'macos.sh',
          'unsigned',
        ],
        workingDirectory: tmp.path,
        includeParentEnvironment: false,
        environment: {
          'PATH': tmp.path,
          'RUNNER_TEMP': tmp.path,
          'GITHUB_EVENT_NAME': event,
          'GITHUB_REF': ref,
          'VERSION': version,
        },
      );
      if (allowed) {
        expect(result.exitCode, 0, reason: result.stderr as String);
        expect(result.stdout, contains('::warning::'));
        expect(
          result.stdout,
          contains('copy dist/codelab-$version-macos-arm64'),
        );
        expect(
          result.stdout,
          contains('copy dist/codelab-agent-$version-macos-arm64'),
        );
        expect(
          result.stdout,
          contains('image dist/CodeLab-$version-macos-universal.dmg'),
        );
      } else {
        expect(result.exitCode, 1);
        expect(result.stderr, contains('::error::'));
        expect(result.stdout, isEmpty);
        expect(Directory(p.join(tmp.path, 'dist')).existsSync(), isFalse);
      }
    }, skip: Platform.isWindows ? 'Нужен /bin/bash' : false);
  }

  // Загружаем только две функции, чтобы не запускать сборку или подпись.
  String function(String name) {
    final start = source.indexOf('\n$name() {');
    expect(start, isNonNegative, reason: name);
    return source.substring(start, source.indexOf('\n}', start) + 2);
  }

  for (final (status, rc, id, expected) in [
    ('Accepted', 0, uuid, ''),
    ('Invalid', 0, uuid, 'status=Invalid, id=$uuid'),
    ('Accepted', 7, uuid, 'status=Accepted, id=$uuid'),
    ('private-status', 1, 'private-id', 'status=Unknown, id=unavailable'),
  ]) {
    test('notarize: $status, код $rc', () async {
      final tmp = Directory.systemTemp.createTempSync('macos_notary_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final script = [
        'set -euo pipefail',
        'work=. keychain=fake',
        function('fail'),
        function('notarize'),
        r'''
xcrun() {
  echo private-error >&2
  echo private-result
  return "$RC"
}
plutil() {
  case "$2" in
    status) echo "$STATUS" ;;
    id) echo "$ID" ;;
    *) return 1 ;;
  esac
}
notarize app.zip
''',
      ].join('\n');
      final result = await Process.run(
        '/bin/bash',
        ['-c', script],
        workingDirectory: tmp.path,
        includeParentEnvironment: false,
        environment: {
          'PATH': tmp.path,
          'RC': '$rc',
          'STATUS': status,
          'ID': id,
        },
      );
      expect(result.stdout, isEmpty);
      expect(
        result.stderr,
        expected.isEmpty
            ? ''
            : '::error::Notarization failed for app.zip ($expected)\n',
      );
      expect(result.exitCode, expected.isEmpty ? 0 : 1);
    }, skip: Platform.isWindows ? 'Нужен /bin/bash' : false);
  }
}
