/// Согласованность версии выпуска: чтение источников и сравнение.
///
/// Почему: версия выпуска живёт в нескольких местах (pubspec продуктов,
/// константы, `msix_version`, `CHANGELOG.md`, новость сайта). Расхождение
/// надо находить ДО тега, а не в джобе `verify` после него (change
/// `harden-ci-and-add-release-pipeline`, D11; требование `release-pipeline`
/// «Согласованность версии выпуска»).
///
/// Для чего: единая логика для сторожа (`release_version_test.dart`) и CLI
/// `tool/release/release_check.dart`. Только `dart:io`: джоб `verify`
/// запускает её на SDK без `pub get`, поэтому пакеты (`path`, `yaml`) не
/// подключаются, файлы разбираются строками.
///
/// Как использовать: все функции принимают корень репозитория [root] и
/// возвращают строки `путь: сообщение` (путь от корня); пустой список —
/// дерево согласовано. Опорная версия — `version` desktop до `+` (D11).
library;

import 'dart:io';

const _desktopPubspec = 'apps/codelab_desktop/pubspec.yaml';
const _cliConst = 'apps/codelab_cli/lib/src/cli_args.dart';
const _agentConst = 'apps/codelab_agent/lib/src/host/agent_host.dart';
const _embeddedConst = 'packages/dart/codelab_embedded/lib/src/assemble.dart';
const _newsDir = 'site/src/content/news';

/// Ожидаемый вид имени тега, как его показывают в сообщениях.
const tagForm = 'v<MAJOR.MINOR.PATCH>[-<пре-релиз>]';

final _tagPattern = RegExp(r'^v\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$');

String? _read(String root, String path) {
  final file = File('$root/$path');
  return file.existsSync() ? file.readAsStringSync() : null;
}

/// Значение верхнеуровневого поля `version:` pubspec или `null`.
String? _pubspecVersion(String? text) => text == null
    ? null
    : RegExp(r'^version:\s*(\S+)', multiLine: true).firstMatch(text)?.group(1);

/// Версия выпуска: поле `version` desktop до `+`.
///
/// Бросает [StateError], если файла или поля нет: без опорной версии
/// сравнивать нечего.
String releaseVersion(String root) {
  final version = _pubspecVersion(_read(root, _desktopPubspec));
  if (version == null) {
    throw StateError('$_desktopPubspec: нет поля version');
  }
  return version.split('+').first;
}

/// Нарушения требования «Согласованность версии выпуска».
///
/// Проверяет версии pubspec CLI и агента, три константы, `msix_version`
/// (D11: четыре числа до 65535, первые три — версия без пре-релиза, `N` —
/// номер сборки desktop), раздел `CHANGELOG.md` и новость сайта (версия и
/// дата совпадают с заголовком раздела).
List<String> releaseVersionViolations(String root) {
  final version = releaseVersion(root);
  final core = version.split('-').first;
  final violations = <String>[];

  void expectEqual(String path, String? actual, String what) {
    if (actual != version) {
      violations.add(
        '$path: $what — ${actual ?? 'не найдено'}, версия выпуска $version',
      );
    }
  }

  for (final app in ['apps/codelab_cli', 'apps/codelab_agent']) {
    expectEqual(
      '$app/pubspec.yaml',
      _pubspecVersion(_read(root, '$app/pubspec.yaml')),
      'version',
    );
  }
  for (final (path, name) in [
    (_cliConst, 'cliVersion'),
    (_agentConst, 'agentVersion'),
    (_embeddedConst, 'embeddedAgentVersion'),
  ]) {
    final text = _read(root, path) ?? '';
    final match = RegExp("const $name = '([^']*)'").firstMatch(text);
    expectEqual(path, match?.group(1), name);
  }

  _checkMsix(root, core, violations);

  final date = _changelogDate(root, version);
  if (date == null) {
    violations.add(
      'CHANGELOG.md: нет раздела "## $version — <дата>" для версии $version',
    );
  }
  _checkNews(root, version, date, violations);
  return violations;
}

void _checkMsix(String root, String core, List<String> violations) {
  final text = _read(root, _desktopPubspec) ?? '';
  final full = _pubspecVersion(text)!;
  if (!full.contains('+')) {
    violations.add(
      '$_desktopPubspec: version $full без номера сборки "+N"; '
      'msix_version вывести нельзя (D20)',
    );
    return;
  }
  final build = full.split('+').last;
  final expected = '$core.$build';
  final actual = RegExp(
    r'^\s*msix_version:\s*(\S+)',
    multiLine: true,
  ).firstMatch(text)?.group(1);
  final parts = actual?.split('.') ?? const <String>[];
  final valid =
      actual == expected &&
      parts.length == 4 &&
      parts.every((s) => (int.tryParse(s) ?? 65536) <= 65535);
  if (!valid) {
    violations.add(
      '$_desktopPubspec: msix_version ожидается $expected '
      '(четыре числа до 65535), указано ${actual ?? 'не найдено'}',
    );
  }
}

/// Дата из заголовка `## <версия> — <дата>` или `null`, если раздела нет.
String? _changelogDate(String root, String version) {
  final text = _read(root, 'CHANGELOG.md') ?? '';
  final match = RegExp(
    '^## ${RegExp.escape(version)} — (\\S+)',
    multiLine: true,
  ).firstMatch(text);
  return match?.group(1);
}

void _checkNews(
  String root,
  String version,
  String? changelogDate,
  List<String> violations,
) {
  final path = '$_newsDir/$version.md';
  final text = _read(root, path);
  if (text == null) {
    violations.add('$path: нет новости для версии $version');
    return;
  }
  String? field(String name) {
    final m = RegExp(
      '^$name:\\s*"?([^"\\n]+?)"?\\s*\$',
      multiLine: true,
    ).firstMatch(text);
    return m?.group(1);
  }

  final newsVersion = field('version');
  if (newsVersion != version) {
    violations.add(
      '$path: version новости ${newsVersion ?? 'не найдено'}, '
      'версия выпуска $version',
    );
  }
  final newsDate = field('date');
  if (changelogDate != null && newsDate != changelogDate) {
    violations.add(
      '$path: date новости ${newsDate ?? 'не найдено'}, '
      'в CHANGELOG.md $changelogDate',
    );
  }
}

/// Нарушения имени тега: вид [tagForm] и совпадение с [releaseVersion].
List<String> releaseTagViolations(String root, String tag) {
  if (!_tagPattern.hasMatch(tag)) {
    return ['тег $tag: имя должно иметь вид $tagForm'];
  }
  final version = releaseVersion(root);
  if (tag != 'v$version') {
    return [
      'тег $tag не совпадает с версией выпуска $version (ожидается v$version)',
    ];
  }
  return const [];
}

/// Тело раздела `## <версия> — …` `CHANGELOG.md` без заголовка или `null`.
///
/// Подзаголовки `### X` превращаются в `**X**`: тело идёт в описание
/// выпуска GitHub (`--notes`), где лишние заголовки уровня раздела не нужны,
/// а граница раздела — следующая строка `## `.
String? changelogNotes(String root, String version) {
  final lines = (_read(root, 'CHANGELOG.md') ?? '').split('\n');
  final start = lines.indexWhere(
    (l) => l.startsWith('## $version — ') || l == '## $version',
  );
  if (start < 0) return null;
  final body = <String>[];
  for (final line in lines.skip(start + 1)) {
    if (line.startsWith('## ')) break;
    body.add(
      line.startsWith('### ') ? '**${line.substring(4).trim()}**' : line,
    );
  }
  return body.join('\n').trim();
}
