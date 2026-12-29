/// CLI проверки версии выпуска: `dart tool/release/release_check.dart`.
///
/// Почему: джоб `verify` релизного workflow и разработчик перед тегом
/// запускают одну и ту же проверку (change `harden-ci-and-add-release-pipeline`,
/// D11). Только `dart:io`: запускается на SDK без `pub get`.
///
/// Как использовать: из корня репозитория
/// `dart tool/release/release_check.dart [--tag v0.2.0] [--notes]`.
/// `--tag` дополнительно сверяет имя тега, `--notes` печатает тело раздела
/// `CHANGELOG.md` версии выпуска в stdout (для описания выпуска).
/// `--root <путь>` задаёт корень (нужен тестам). Коды выхода: `0` — всё
/// согласовано; `1` — нарушения (по строке в stderr; нет раздела `CHANGELOG.md`
/// версии — тоже нарушение, тело при нарушении не печатается); `64` — неверное использование.
library;

import 'dart:io';

import 'release_version.dart';

/// Точка входа: корень — текущий каталог, если не задан `--root`.
Future<void> main(List<String> args) async {
  exitCode = await releaseCheck(
    args,
    root: Directory.current.path,
    out: stdout,
    err: stderr,
  );
}

/// Тело CLI: разбирает [args], печатает в [out] и [err], возвращает код выхода.
///
/// [root] — корень репозитория по умолчанию; `--root` в [args] его заменяет.
Future<int> releaseCheck(
  List<String> args, {
  required String root,
  required StringSink out,
  required StringSink err,
}) async {
  String? tag;
  var notes = false;
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--notes':
        notes = true;
      case '--tag' || '--root':
        if (i + 1 >= args.length) {
          err.writeln('${args[i]} требует значение');
          return 64;
        }
        if (args[i] == '--tag') {
          tag = args[++i];
        } else {
          root = args[++i];
        }
      default:
        err.writeln('Неизвестный аргумент ${args[i]}');
        err.writeln(
          'Использование: release_check [--tag <тег>] [--notes] '
          '[--root <путь>]',
        );
        return 64;
    }
  }

  final String version;
  try {
    version = releaseVersion(root);
  } on StateError catch (e) {
    err.writeln(e.message);
    return 1;
  }
  final violations = [
    ...releaseVersionViolations(root),
    if (tag != null) ...releaseTagViolations(root, tag),
  ];
  for (final v in violations) {
    err.writeln(v);
  }
  if (violations.isNotEmpty) return 1;

  if (notes) {
    // Раздел точно есть: его отсутствие — нарушение `releaseVersionViolations`
    // выше, и мы вернули бы 1 до этой строки.
    out.writeln(changelogNotes(root, version)!);
  }
  return 0;
}
