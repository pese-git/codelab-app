// Сторож согласованности версии выпуска: требования `release-pipeline`
// «Согласованность версии выпуска» и «Проверка тега перед сборкой» (change
// `harden-ci-and-add-release-pipeline`, D10, D11).
//
// Почему сторож на временном дереве: расхождение версий находится ДО тега,
// а не в `verify` после него; негативные сценарии нельзя воспроизвести на
// настоящем дереве, поэтому каждый собирает свой маленький репозиторий в
// системном временном каталоге.
//
// Для чего: фиксирует публичный интерфейс `tool/release/` до реализации
// (задача 2.1 — красный тест, 2.2 — реализация). Логику запускает джоб
// `verify` на SDK без `pub get`, поэтому у неё только `dart:io`.
//
// Интерфейс (его реализует задача 2.2):
//
// `tool/release/release_version.dart`
// - `String releaseVersion(String root)` — версия выпуска: поле `version`
//   `apps/codelab_desktop/pubspec.yaml` до `+`. Опорная версия берётся
//   отсюда, чтобы сообщение о расхождении было однозначным (D11);
// - `List<String> releaseVersionViolations(String root)` — нарушения
//   «Согласованность версии выпуска» в виде строк `путь: сообщение`, где
//   путь — от корня репозитория, сообщение называет оба значения; пустой
//   список — дерево согласовано;
// - `List<String> releaseTagViolations(String root, String tag)` — нарушения
//   имени тега: вид `v<MAJOR.MINOR.PATCH>[-<пре-релиз>]` и совпадение с
//   [releaseVersion];
// - `String? changelogNotes(String root, String version)` — тело раздела
//   `## <версия> — …` `CHANGELOG.md` без заголовка (для `--notes`) или
//   `null`, если раздела нет.
//
// `tool/release/release_check.dart`
// - `Future<int> releaseCheck(List<String> args, {required String root,
//   required StringSink out, required StringSink err})` — тело CLI.
//   Аргументы: `--tag <тег>`, `--notes`, `--root <путь>` (корень задан
//   только для тестов; `main` берёт текущий каталог). Коды выхода: `0` —
//   всё согласовано; `1` — найдены нарушения (печатаются в [err], по строке);
//   `64` — неверное использование (неизвестный флаг, `--tag` без значения).
//   `--notes` печатает тело раздела в [out].
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../../../tool/release/release_check.dart';
import '../../../../tool/release/release_version.dart';
import 'support/repo_root.dart';

const _cliConst = 'apps/codelab_cli/lib/src/cli_args.dart';
const _agentConst = 'apps/codelab_agent/lib/src/host/agent_host.dart';
const _embeddedConst = 'packages/dart/codelab_embedded/lib/src/assemble.dart';
const _desktopPubspec = 'apps/codelab_desktop/pubspec.yaml';
const _news = 'site/src/content/news';

/// Собирает во [root] минимальное дерево выпуска.
///
/// [version] — версия продуктов без номера сборки; [build] — номер сборки
/// desktop (`+N`) или `null`; [msix] — `msix_version` desktop (по умолчанию
/// `<MAJOR.MINOR.PATCH>.<build>`); [cli], [agent], [embedded] — значения
/// констант; [changelog] — полное содержимое `CHANGELOG.md`; [newsVersion] и
/// [newsDate] — поля новости, `newsDate: null` — файла новости нет.
void _writeTree(
  String root, {
  String version = '0.2.0',
  int? build = 1,
  String? msix,
  String? cli,
  String? agent,
  String? embedded,
  String? changelog,
  String? newsVersion,
  String? newsDate = '2026-12-20',
}) {
  void write(String path, String content) => File(p.join(root, path))
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  final core = version.split('-').first;
  final desktopVersion = build == null ? version : '$version+$build';
  final msixVersion = msix ?? '$core.${build ?? 0}';

  write(
    _desktopPubspec,
    'name: codelab_desktop\n'
    'version: $desktopVersion\n'
    'msix_config:\n'
    '  display_name: CodeLab\n'
    '  msix_version: $msixVersion\n',
  );
  write(
    'apps/codelab_cli/pubspec.yaml',
    'name: codelab_cli\nversion: $version\n',
  );
  write(
    'apps/codelab_agent/pubspec.yaml',
    'name: codelab_agent\nversion: $version\n',
  );
  write(_cliConst, "const cliVersion = '${cli ?? version}';\n");
  write(_agentConst, "const agentVersion = '${agent ?? version}';\n");
  write(
    _embeddedConst,
    "const embeddedAgentVersion = '${embedded ?? version}';\n",
  );
  write(
    'CHANGELOG.md',
    changelog ??
        '# История изменений CodeLab\n\n'
            '## $version — 2026-12-20\n\n### Добавлено\n\n- Пункт выпуска.\n\n'
            '## 0.1.0 — 2026-11-29\n\n### Добавлено\n\n- Первый релиз.\n',
  );
  if (newsDate != null) {
    write(
      '$_news/$version.md',
      '---\ntitle: CodeLab $version\ndate: "$newsDate"\n'
          'version: ${newsVersion ?? version}\nsummary: "Выпуск."\n---\n\nТекст.\n',
    );
  }
}

void main() {
  late Directory tmp;
  late String root;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('release_version_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    root = tmp.path;
  });

  group('согласованность версии выпуска (на временном дереве)', () {
    // Фиксирует и положительный путь: без него красный тест мог бы
    // «пройти» на пустой реализации, всегда возвращающей нарушения.
    test('согласованное дерево без нарушений', () {
      _writeTree(root, version: '0.1.0', build: 1);
      expect(releaseVersion(root), '0.1.0');
      expect(releaseVersionViolations(root), isEmpty);
    });

    test('расходится константа — путь файла и оба значения', () {
      _writeTree(root, version: '0.1.0', cli: '0.2.0');
      final v = releaseVersionViolations(root);
      expect(v, hasLength(1));
      expect(v.single, contains(_cliConst));
      expect(v.single, contains('0.2.0'));
      expect(v.single, contains('0.1.0'));
    });

    test('расходится версия pubspec агента и константа embedded', () {
      _writeTree(root, version: '0.1.0', embedded: '0.3.0');
      File(
        p.join(root, 'apps/codelab_agent/pubspec.yaml'),
      ).writeAsStringSync('name: codelab_agent\nversion: 0.4.0\n');
      final v = releaseVersionViolations(root);
      expect(v.where((s) => s.contains(_embeddedConst)), hasLength(1));
      expect(
        v.where((s) => s.contains('apps/codelab_agent/pubspec.yaml')),
        hasLength(1),
      );
    });

    test('нет раздела CHANGELOG — называет версию и файл', () {
      _writeTree(
        root,
        version: '0.2.0',
        changelog: '# История\n\n## 0.1.0 — 2026-11-29\n\n- Первый.\n',
      );
      final v = releaseVersionViolations(root);
      expect(v, hasLength(1));
      expect(v.single, contains('CHANGELOG.md'));
      expect(v.single, contains('0.2.0'));
    });

    test('нет файла новости — называет путь новости', () {
      _writeTree(root, version: '0.2.0', newsDate: null);
      final v = releaseVersionViolations(root);
      expect(v, hasLength(1));
      expect(v.single, contains('$_news/0.2.0.md'));
    });

    test('дата новости другая — называет путь и обе даты', () {
      _writeTree(root, version: '0.2.0', newsDate: '2026-12-21');
      final v = releaseVersionViolations(root);
      expect(v, hasLength(1));
      expect(v.single, contains('$_news/0.2.0.md'));
      expect(v.single, contains('2026-12-21'));
      expect(v.single, contains('2026-12-20'));
    });

    test('версия в новости другая — называет путь и обе версии', () {
      _writeTree(root, version: '0.2.0', newsVersion: '0.2.1');
      final v = releaseVersionViolations(root);
      expect(v, hasLength(1));
      expect(v.single, contains('$_news/0.2.0.md'));
      expect(v.single, contains('0.2.1'));
    });

    test('номер сборки desktop не учитывается', () {
      _writeTree(root, version: '0.2.0', build: 7, msix: '0.2.0.7');
      expect(releaseVersion(root), '0.2.0');
      expect(releaseVersionViolations(root), isEmpty);
    });

    test('пре-релиз: суффикс не входит в msix_version', () {
      _writeTree(
        root,
        version: '0.2.0-beta.1',
        build: 1,
        msix: '0.2.0.1',
        changelog: '# История\n\n## 0.2.0-beta.1 — 2026-12-20\n\n- Пункт.\n',
      );
      expect(releaseVersion(root), '0.2.0-beta.1');
      expect(releaseVersionViolations(root), isEmpty);
    });

    // Сценарий «Версия MSIX не соответствует»: номер сборки другой, три
    // числа и выход за 65535 — три разных нарушения одного правила.
    for (final bad in ['0.2.0.1', '0.2.0', '0.2.0.70000']) {
      test('msix_version $bad при сборке 3 — нарушение', () {
        _writeTree(root, version: '0.2.0', build: 3, msix: bad);
        final v = releaseVersionViolations(root);
        expect(v, hasLength(1));
        expect(v.single, contains('msix_version'));
        expect(v.single, contains('0.2.0.3'));
        expect(v.single, contains(bad));
      });
    }

    test('desktop без номера сборки — msix_version не выводится', () {
      _writeTree(root, version: '0.2.0', build: null, msix: '0.2.0.0');
      final v = releaseVersionViolations(root);
      expect(v, hasLength(1));
      expect(v.single, contains(_desktopPubspec));
      expect(v.single, contains('+'));
    });

    test('changelogNotes отдаёт тело раздела без заголовка', () {
      _writeTree(root, version: '0.2.0');
      final notes = changelogNotes(root, '0.2.0')!;
      expect(notes, contains('Пункт выпуска.'));
      expect(notes, isNot(contains('## ')));
      expect(notes, isNot(contains('Первый релиз.')));
      expect(changelogNotes(root, '9.9.9'), isNull);
    });
  });

  group('имя тега (на временном дереве)', () {
    test('тег совпадает с версией — нарушений нет', () {
      _writeTree(root, version: '0.2.0');
      expect(releaseTagViolations(root, 'v0.2.0'), isEmpty);
    });

    test('тег пре-релиза совпадает с версией', () {
      _writeTree(
        root,
        version: '0.2.0-beta.1',
        msix: '0.2.0.1',
        changelog: '# История\n\n## 0.2.0-beta.1 — 2026-12-20\n\n- Пункт.\n',
      );
      expect(releaseTagViolations(root, 'v0.2.0-beta.1'), isEmpty);
    });

    test('тег не совпадает с версией — называет тег и версию', () {
      _writeTree(root, version: '0.2.0');
      final v = releaseTagViolations(root, 'v0.2.1');
      expect(v, hasLength(1));
      expect(v.single, contains('v0.2.1'));
      expect(v.single, contains('0.2.0'));
    });

    for (final bad in ['v0.2', '0.2.0']) {
      test('имя тега $bad не semver — называет ожидаемый вид', () {
        _writeTree(root, version: '0.2.0');
        final v = releaseTagViolations(root, bad);
        expect(v, isNotEmpty);
        expect(v.join('\n'), contains(r'v<MAJOR.MINOR.PATCH>[-<пре-релиз>]'));
      });
    }
  });

  group('release_check: коды выхода', () {
    Future<({int code, String out, String err})> run(List<String> args) async {
      final out = StringBuffer();
      final err = StringBuffer();
      final code = await releaseCheck(args, root: root, out: out, err: err);
      return (code: code, out: out.toString(), err: err.toString());
    }

    test('без аргументов: согласованное дерево — 0', () async {
      _writeTree(root, version: '0.2.0');
      expect((await run([])).code, 0);
    });

    test('расхождение — 1, сообщение в err', () async {
      _writeTree(root, version: '0.2.0', cli: '0.3.0');
      final r = await run([]);
      expect(r.code, 1);
      expect(r.err, contains(_cliConst));
    });

    test('--tag с верным тегом — 0', () async {
      _writeTree(root, version: '0.2.0');
      expect((await run(['--tag', 'v0.2.0'])).code, 0);
    });

    test('--tag v0.2.1 при версии 0.2.0 — 1 с обоими значениями', () async {
      _writeTree(root, version: '0.2.0');
      final r = await run(['--tag', 'v0.2.1']);
      expect(r.code, 1);
      expect(r.err, contains('v0.2.1'));
      expect(r.err, contains('0.2.0'));
    });

    for (final bad in ['v0.2', '0.2.0']) {
      test('--tag $bad — 1 с ожидаемым видом тега', () async {
        _writeTree(root, version: '0.2.0');
        final r = await run(['--tag', bad]);
        expect(r.code, 1);
        expect(r.err, contains(r'v<MAJOR.MINOR.PATCH>[-<пре-релиз>]'));
      });
    }

    test('--notes печатает тело раздела в out', () async {
      _writeTree(root, version: '0.2.0');
      final r = await run(['--notes']);
      expect(r.code, 0);
      expect(r.out, contains('Пункт выпуска.'));
    });

    // Сценарий спеки release-pipeline «Тело выпуска из CHANGELOG» (D14):
    // в описание выпуска идёт только текст раздела выпускаемой версии.
    test(
      '--notes: тело раздела 0.2.0 без заголовка и без раздела 0.1.0',
      () async {
        _writeTree(root, version: '0.2.0');
        final r = await run(['--notes']);
        expect(r.code, 0);
        expect(r.out, contains('Пункт выпуска.'));
        expect(r.out, isNot(contains('## 0.2.0 — 2026-12-20')));
        expect(r.out, isNot(contains('## 0.1.0')));
        expect(r.out, isNot(contains('Первый релиз.')));
        expect(r.err, isEmpty);
      },
    );

    // Отсутствие раздела CHANGELOG версии — нарушение версии выпуска, а не
    // особый случай --notes: код 1 до печати, сообщение в err, out пуст (иначе
    // в notes.md попал бы пустой текст выпуска).
    test('--notes не печатает тело при нарушении версии', () async {
      _writeTree(
        root,
        version: '0.2.0',
        changelog: '# История\n\n## 0.1.0 — 2026-11-29\n\n- Первый.\n',
      );
      final r = await run(['--notes']);
      expect(r.code, 1);
      expect(r.err, contains('CHANGELOG.md'));
      expect(r.err, contains('0.2.0'));
      expect(r.out, isEmpty);
    });

    test('неизвестный флаг — 64', () async {
      _writeTree(root, version: '0.2.0');
      expect((await run(['--bogus'])).code, 64);
    });

    test('--tag без значения — 64', () async {
      _writeTree(root, version: '0.2.0');
      expect((await run(['--tag'])).code, 64);
    });
  });

  // Характеризационный инвариант каждого коммита (D11, задача 2.3):
  // настоящее дерево согласовано. Поведение при расхождении проверяют тесты
  // на временном дереве выше.
  group('Согласованное дерево (настоящее)', () {
    test('версия выпуска, константы, CHANGELOG и новость согласованы', () {
      final real = repoRoot();
      expect(releaseVersionViolations(real), isEmpty);
      expect(releaseTagViolations(real, 'v${releaseVersion(real)}'), isEmpty);
      expect(changelogNotes(real, releaseVersion(real)), isNotNull);
    });
  });
}
