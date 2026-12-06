// Сторож `.github/dependabot.yml`: сценарии «Composite action без каталога в
// Dependabot» и «Dependabot для сайта» (`testing-quality`, change
// `harden-ci-and-add-release-pipeline`, D2).
//
// Как расширять: новое правило — в `support/dependabot.dart`, негатив и
// позитив на временных каталогах здесь, вызов — в группе «настоящий».
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/dependabot.dart';
import 'support/repo_root.dart';

const _good = '''
version: 2
updates:
  - package-ecosystem: github-actions
    directories:
      - "/"
      - "/.github/actions/prepare"
    target-branch: develop
    schedule:
      interval: weekly
  - package-ecosystem: npm
    directory: "/site"
    target-branch: develop
    schedule:
      interval: monthly
''';

void main() {
  group('dependabot.yml (на временных файлах)', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('dependabot_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      File(p.join(tmp.path, '.github', 'actions', 'prepare', 'action.yml'))
        ..createSync(recursive: true)
        ..writeAsStringSync('name: prepare\n');
    });

    List<String> check(String? content) {
      final f = File(p.join(tmp.path, '.github', 'dependabot.yml'));
      if (content != null) f.writeAsStringSync(content);
      return dependabotViolations(tmp.path);
    }

    test('корректный файл проходит', () {
      expect(check(_good), isEmpty);
    });

    test('список directories в строке тоже разбирается', () {
      final inline = _good.replaceFirst(
        RegExp(
          r'directories:\n      - "/"\n      - "/.github/actions/prepare"',
        ),
        'directories: ["/", "/.github/actions/prepare"]',
      );
      expect(check(inline), isEmpty);
    });

    test('нет файла — нарушение', () {
      expect(check(null), hasLength(1));
    });

    // Сценарий «Composite action без каталога в Dependabot».
    test('github-actions только для / — называет каталог composite action', () {
      final v = check(
        _good.replaceFirst('      - "/.github/actions/prepare"\n', ''),
      );
      expect(v, hasLength(1));
      expect(v.single, contains('/.github/actions/prepare'));
    });

    test('новый composite action без записи — нарушение', () {
      File(p.join(tmp.path, '.github', 'actions', 'other', 'action.yml'))
        ..createSync(recursive: true)
        ..writeAsStringSync('name: other\n');
      final v = check(_good);
      expect(v.single, contains('/.github/actions/other'));
    });

    test('composite action с action.yaml тоже требует запись', () {
      File(p.join(tmp.path, '.github', 'actions', 'yaml', 'action.yaml'))
        ..createSync(recursive: true)
        ..writeAsStringSync('name: yaml\n');
      final v = check(_good);
      expect(v.single, contains('/.github/actions/yaml'));
    });

    test('сообщение называет строку записи, а не первую', () {
      final v = check(
        _good.replaceFirst(
          '    directory: "/site"\n    target-branch: develop\n',
          '    directory: "/site"\n',
        ),
      );
      // Запись npm начинается на строке 10 образца `_good`.
      expect(v.single, contains('dependabot.yml:10:'));
    });

    // Сценарий «Dependabot для сайта».
    test('нет npm для /site — нарушение', () {
      final v = check(_good.replaceFirst('"/site"', '"/other"'));
      expect(v.single, contains('npm'));
      expect(v.single, contains('/site'));
    });

    test('экосистема pub — нарушение', () {
      final v = check(
        '$_good  - package-ecosystem: pub\n    directory: "/"\n'
        '    target-branch: develop\n',
      );
      expect(v.single, contains('pub'));
    });

    test('нет target-branch: develop — нарушение', () {
      final v = check(
        _good.replaceFirst(
          '    directory: "/site"\n    target-branch: develop\n',
          '    directory: "/site"\n',
        ),
      );
      expect(v.single, contains('target-branch'));
      expect(v.single, contains('npm'));
    });
  });

  group('настоящий репозиторий', () {
    // D2: Dependabot покрывает actions (включая composite) и сайт.
    test('dependabot.yml покрывает actions и сайт', () {
      final v = dependabotViolations(repoRoot());
      expect(v, isEmpty, reason: '\n${v.join('\n')}');
    });
  });
}
