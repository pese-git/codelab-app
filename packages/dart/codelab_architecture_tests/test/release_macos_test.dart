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
