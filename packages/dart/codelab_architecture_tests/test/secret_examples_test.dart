import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/repo_root.dart';

void main() {
  test('примеры настройки не передают ключ через аргументы launchctl', () {
    final guide = File(p.join(repoRoot(), 'docs', 'user', 'configuration.md'));
    final unsafe = RegExp(
      r'\blaunchctl\s+setenv\s+(?:CODELAB_SECRET_\w+|\w+_API_KEY)\s+',
    );
    expect(guide.readAsStringSync(), isNot(matches(unsafe)));
  });
}
