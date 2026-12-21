// Правила `.github/dependabot.yml` как функция над текстом файла.
//
// Почему отдельный файл: Dependabot по каталогу `/` не находит composite
// actions (`.github/actions/<имя>/action.yml`), и закреплённые по SHA
// ссылки внутри них перестают обновляться (change
// `harden-ci-and-add-release-pipeline`, D2).
//
// Для чего: сторож сверяет файл с фактом репозитория — список каталогов
// composite actions берётся из `.github/actions/*/action.yml`, а не из
// константы; сайт обновляется экосистемой `npm`, `pub` не объявляется
// (§4, §19: зависимости Dart — решение владельца).
//
// Как использовать: `dependabotViolations(root)` — строки
// `путь:1: правило: …`; пустой список означает «правило выполнено».
// Разбор построчный, без пакета yaml: нужны только три ключа записи
// `updates` (`package-ecosystem`, `directory`/`directories`, `target-branch`).
import 'dart:io';

import 'package:path/path.dart' as p;

/// Название правила в сообщениях (D2).
const dependabotRule = 'Dependabot покрывает actions и сайт (D2)';

/// Ветка, в которую Dependabot открывает pull request (§22).
const dependabotTargetBranch = 'develop';

/// Запись `updates` одной экосистемы.
///
/// Почему: сторожу нужны только три ключа записи, а не весь YAML; запись
/// хранит их и строку начала, чтобы нарушение указывало на запись, а не на
/// начало файла. Создаётся `parseDependabot`, читается
/// `dependabotViolations`.
class DependabotEntry {
  /// Создаёт запись экосистемы [ecosystem], начавшуюся на строке [line]
  /// (с единицы).
  DependabotEntry(this.ecosystem, this.line);

  /// Номер строки `package-ecosystem` записи (с единицы).
  final int line;

  /// Значение `package-ecosystem`.
  final String ecosystem;

  /// Каталоги из `directory` и `directories`.
  final directories = <String>{};

  /// Значение `target-branch` или `null`.
  String? targetBranch;
}

String _unquote(String v) {
  final t = v.split(' #').first.trim();
  if (t.length >= 2 &&
      (t.startsWith('"') && t.endsWith('"') ||
          t.startsWith("'") && t.endsWith("'"))) {
    return t.substring(1, t.length - 1);
  }
  return t;
}

/// Разбирает записи `updates` из [text] построчно.
List<DependabotEntry> parseDependabot(String text) {
  final entries = <DependabotEntry>[];
  DependabotEntry? current;
  var inDirectories = false;
  final rawLines = text.split('\n');
  for (var n = 0; n < rawLines.length; n++) {
    final raw = rawLines[n];
    final line = raw.trimRight();
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
    final body = trimmed.startsWith('- ')
        ? trimmed.substring(2).trim()
        : trimmed;
    final eco = RegExp(r'^package-ecosystem:\s*(.+)$').firstMatch(body);
    if (eco != null) {
      current = DependabotEntry(_unquote(eco.group(1)!), n + 1);
      entries.add(current);
      inDirectories = false;
      continue;
    }
    if (current == null) continue;
    final dir = RegExp(r'^directory:\s*(.+)$').firstMatch(body);
    if (dir != null) {
      current.directories.add(_unquote(dir.group(1)!));
      inDirectories = false;
      continue;
    }
    final dirs = RegExp(r'^directories:\s*(.*)$').firstMatch(body);
    if (dirs != null) {
      final rest = dirs.group(1)!.split(' #').first.trim();
      inDirectories = rest.isEmpty;
      if (rest.startsWith('[') && rest.endsWith(']')) {
        for (final item in rest.substring(1, rest.length - 1).split(',')) {
          if (item.trim().isNotEmpty) current.directories.add(_unquote(item));
        }
      }
      continue;
    }
    final target = RegExp(r'^target-branch:\s*(.+)$').firstMatch(body);
    if (target != null) {
      current.targetBranch = _unquote(target.group(1)!);
      inDirectories = false;
      continue;
    }
    if (inDirectories && trimmed.startsWith('- ')) {
      current.directories.add(_unquote(trimmed.substring(2)));
    } else if (!trimmed.startsWith('- ')) {
      inDirectories = false;
    }
  }
  return entries;
}

/// Каталоги composite actions под [root] в форме Dependabot:
/// `/.github/actions/<имя>` для каждого `.github/actions/<имя>/action.yml` или
/// `action.yaml`.
List<String> compositeActionDirectories(String root) {
  final actions = Directory(p.join(root, '.github', 'actions'));
  if (!actions.existsSync()) return const [];
  final result = <String>[
    for (final d in actions.listSync().whereType<Directory>())
      if (File(p.join(d.path, 'action.yml')).existsSync() ||
          File(p.join(d.path, 'action.yaml')).existsSync())
        '/.github/actions/${p.basename(d.path)}',
  ]..sort();
  return result;
}

/// Нарушения `.github/dependabot.yml` под [root]: файл существует; для `/` и
/// каждого каталога composite action есть `github-actions`; для `/site` есть
/// `npm`; экосистемы `pub` нет; у каждой записи `target-branch: develop`.
List<String> dependabotViolations(String root) {
  const rel = '.github/dependabot.yml';
  final file = File(p.join(root, rel));
  if (!file.existsSync()) {
    return ['$rel:1: $dependabotRule: файла нет'];
  }
  final entries = parseDependabot(file.readAsStringSync());
  final result = <String>[];
  Set<String> dirsOf(String eco) => {
    for (final e in entries)
      if (e.ecosystem == eco) ...e.directories,
  };
  int lineOf(String eco) =>
      entries.where((e) => e.ecosystem == eco).firstOrNull?.line ?? 1;
  final actionDirs = dirsOf('github-actions');
  for (final dir in ['/', ...compositeActionDirectories(root)]) {
    if (!actionDirs.contains(dir)) {
      result.add(
        '$rel:${lineOf('github-actions')}: $dependabotRule: '
        '`github-actions` без каталога `$dir`',
      );
    }
  }
  if (!dirsOf('npm').contains('/site')) {
    result.add(
      '$rel:${lineOf('npm')}: $dependabotRule: `npm` без каталога `/site`',
    );
  }
  if (entries.any((e) => e.ecosystem == 'pub')) {
    result.add(
      '$rel:${lineOf('pub')}: $dependabotRule: экосистема `pub` не '
      'объявляется (§4, §19)',
    );
  }
  for (final e in entries) {
    if (e.targetBranch != dependabotTargetBranch) {
      result.add(
        '$rel:${e.line}: $dependabotRule: у `${e.ecosystem}` нет '
        '`target-branch: $dependabotTargetBranch`',
      );
    }
  }
  return result;
}
