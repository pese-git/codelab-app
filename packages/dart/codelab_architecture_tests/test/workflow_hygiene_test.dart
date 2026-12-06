// Сторож гигиены workflow CI: требование `testing-quality` «Гигиена workflow
// CI» (change `harden-ci-and-add-release-pipeline`, D2–D7;
// `docs/architecture/testing.md` §74).
//
// Почему сторож, а не ревью: закрепление action по SHA и минимальные права —
// правила цепочки поставки; одна забытая строка `@v4` возвращает риск
// подмены тега. Тест падает сообщением «файл:строка: правило».
//
// Как расширять: новое правило гигиены — функция-проверка над
// `WorkflowLines`, тест на временных файлах (негатив и позитив) и вызов в
// тесте «настоящие файлы».
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/repo_root.dart';
import 'support/workflow_lines.dart';

/// Название правила закрепления по SHA в сообщениях (D2).
const _pinRule = 'закрепление action по SHA (D2)';

/// Полный SHA коммита: ровно 40 шестнадцатеричных символов.
final _sha = RegExp(r'^[0-9a-f]{40}$');

/// Комментарий с тегом версии: `v4.2.2`, допускается `v4` и суффикс.
final _versionComment = RegExp(r'^v\d+(\.\d+){0,2}\S*(\s|$)');

/// Файлы, к которым применяются правила: `.github/workflows/*.yml` и
/// composite actions `.github/actions/**/action.yml` под [root].
List<File> workflowFiles(String root) {
  final github = Directory(p.join(root, '.github'));
  if (!github.existsSync()) return const [];
  final files = <File>[];
  final workflows = Directory(p.join(github.path, 'workflows'));
  if (workflows.existsSync()) {
    files.addAll(
      workflows.listSync().whereType<File>().where(
        (f) => f.path.endsWith('.yml') || f.path.endsWith('.yaml'),
      ),
    );
  }
  final actions = Directory(p.join(github.path, 'actions'));
  if (actions.existsSync()) {
    files.addAll(
      actions
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => p.basename(f.path) == 'action.yml'),
    );
  }
  files.sort((a, b) => a.path.compareTo(b.path));
  return files;
}

/// Нарушения закрепления по SHA в [files]: строки `путь:номер: правило: …`.
///
/// Внешний `uses:` обязан иметь `@<40 hex>` и комментарий `# vX.Y.Z` в той же
/// строке; локальный `./…` исключён.
List<String> pinViolations(Iterable<File> files, {required String root}) {
  final result = <String>[];
  for (final file in files) {
    final rel = p.relative(file.path, from: root);
    for (final u in WorkflowLines.read(file).uses) {
      if (u.isLocal) continue;
      final where = '$rel:${u.line}: $_pinRule';
      final ref = u.ref;
      if (ref == null || !_sha.hasMatch(ref)) {
        result.add('$where: `${u.target}` — нужен полный SHA из 40 hex');
      } else if (u.comment == null || !_versionComment.hasMatch(u.comment!)) {
        result.add('$where: `${u.target}` — нужен комментарий `# vX.Y.Z`');
      }
    }
  }
  return result;
}

void main() {
  group('закрепление action по SHA (на временных файлах)', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('workflow_hygiene_');
      addTearDown(() => tmp.deleteSync(recursive: true));
    });

    List<String> check(String uses) {
      final file = File(p.join(tmp.path, '.github', 'workflows', 'x.yml'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'name: x\non:\n  push:\njobs:\n  a:\n    runs-on: ubuntu-latest\n'
          '    steps:\n      $uses\n',
        );
      return pinViolations([file], root: tmp.path);
    }

    // Сценарий «Action по тегу».
    test('action по тегу нарушает правило и называет файл и строку', () {
      final v = check('- uses: actions/checkout@v4');
      expect(v, hasLength(1));
      expect(v.single, contains('.github/workflows/x.yml:8'));
      expect(v.single, contains('закрепление action по SHA'));
    });

    test('короткий SHA и ветка — нарушения', () {
      expect(check('- uses: actions/checkout@abc1234 # v4.2.2'), hasLength(1));
      expect(check('- uses: actions/checkout@main'), hasLength(1));
      expect(check('- uses: actions/checkout'), hasLength(1));
    });

    // Сценарий «Action по SHA с тегом».
    test('полный SHA с комментарием версии допускается', () {
      final sha = 'a' * 40;
      expect(check('- uses: actions/checkout@$sha # v4.2.2'), isEmpty);
      expect(check('uses: actions/cache@$sha # v4'), isEmpty);
    });

    test('полный SHA без комментария версии — нарушение', () {
      final sha = 'b' * 40;
      expect(check('- uses: actions/checkout@$sha'), hasLength(1));
      expect(check('- uses: actions/checkout@$sha # pinned'), hasLength(1));
    });

    // Сценарий «Локальный action».
    test('локальный action не проверяется', () {
      expect(check('- uses: ./.github/actions/prepare'), isEmpty);
    });

    test('composite action учитывается', () {
      final file = File(
        p.join(tmp.path, '.github', 'actions', 'prepare', 'action.yml'),
      )..createSync(recursive: true);
      file.writeAsStringSync(
        'runs:\n  using: composite\n  steps:\n    - uses: dart-lang/setup-dart@v1\n',
      );
      expect(workflowFiles(tmp.path).map((f) => f.path), [file.path]);
      expect(
        pinViolations(workflowFiles(tmp.path), root: tmp.path).single,
        contains('.github/actions/prepare/action.yml:4'),
      );
    });
  });

  // Красный до задачи 1.3: все внешние `uses:` закрепляются по SHA.
  test('настоящие workflow и actions закреплены по SHA', () {
    final root = repoRoot();
    final files = workflowFiles(root);
    expect(files, isNotEmpty, reason: 'нет файлов в $root/.github');
    final violations = pinViolations(files, root: root);
    expect(violations, isEmpty, reason: '\n${violations.join('\n')}');
  });
}
