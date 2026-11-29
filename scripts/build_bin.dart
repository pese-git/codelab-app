/// Компилирует Dart-точку входа в нативный бинарь `build/bin/<имя>`.
///
/// Почему: прежние скрипты `build:agent` и `build:cli` вызывали `mkdir -p`
/// и не добавляли `.exe`, поэтому не работали в Windows.
///
/// Для чего: единый кроссплатформенный шаг сборки `codelab` и
/// `codelab-agent` для скриптов Melos; в `melos run check` не входит.
///
/// Как использовать: из корня репозитория через FVM, чтобы
/// `Platform.resolvedExecutable` указывал на Dart из SDK проекта:
/// `fvm dart run scripts/build_bin.dart <entry.dart> <имя>`.
/// Код выхода совпадает с кодом `dart compile exe`; при неверных
/// аргументах — 64 (`EX_USAGE`).
library;

import 'dart:io';

void main(List<String> args) {
  if (args.length != 2) {
    stderr.writeln(
      'usage: dart run scripts/build_bin.dart <entry.dart> <name>',
    );
    exit(64);
  }
  final entry = args[0];
  final name = args[1];
  final ext = Platform.isWindows ? '.exe' : '';

  Directory('build/bin').createSync(recursive: true);

  final res = Process.runSync(Platform.resolvedExecutable, [
    'compile',
    'exe',
    entry,
    '-o',
    'build/bin/$name$ext',
  ]);
  stdout.write(res.stdout);
  stderr.write(res.stderr);
  exit(res.exitCode);
}
