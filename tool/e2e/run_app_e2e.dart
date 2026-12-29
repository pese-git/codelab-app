/// Раннер интеграционных тестов app по файлам:
/// `fvm dart run tool/e2e/run_app_e2e.dart --device <windows|macos> [файлы]`.
///
/// Почему: Melos на Windows исполняет `run:` через `cmd.exe`, bash-цикл там не
/// работает, а `flutter test integration_test` на весь каталог запускает
/// только первый файл (change `add-windows-e2e-ci`, D3).
///
/// Для чего: последовательно (приложения делят рабочий стол и порт VM
/// service) прогоняет каждый файл отдельным `flutter test`, печатает итоговую
/// таблицу и при `GITHUB_STEP_SUMMARY` дописывает её в Markdown. Правила
/// выбора и итога — в `app_e2e_plan.dart` (тест сторожа).
///
/// Как использовать: запускать из корня репозитория; файлы — пути вида
/// `integration_test/fs_flow_test.dart`, без них идут все. Нужна ссылка
/// `.fvm/flutter_sdk` (`fvm use --skip-pub-get --force`). Код выхода — 1 при
/// падении любого файла, 64 при ошибке аргументов или окружения.
library;

import 'dart:io';

import 'app_e2e_plan.dart';

const _appDir = 'apps/codelab_desktop';

Future<void> main(List<String> args) async {
  String? device;
  final only = <String>[];
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--device' && i + 1 < args.length) {
      device = args[++i];
    } else if (args[i].startsWith('--device=')) {
      device = args[i].substring('--device='.length);
    } else {
      only.add(args[i]);
    }
  }
  if (device == null) {
    stderr.writeln('Usage: run_app_e2e.dart --device <windows|macos> [files]');
    exit(64);
  }
  if (!isValidE2eDevice(device)) {
    stderr.writeln('Invalid --device "$device": expected ^[a-z0-9_-]+\$');
    exit(64);
  }

  final root = Directory.current.path.replaceAll(r'\', '/');
  final List<String> listing;
  try {
    listing = Directory('$_appDir/integration_test')
        .listSync()
        .whereType<File>()
        .map((f) => 'integration_test/${f.uri.pathSegments.last}')
        .toList();
  } on FileSystemException catch (e) {
    stderr.writeln('Cannot list $_appDir/integration_test: ${e.message}');
    exit(64);
  }
  final List<String> files;
  try {
    files = appE2eFiles(listing, only: only);
  } on ArgumentError catch (e) {
    stderr.writeln(e.message);
    exit(64);
  }

  final dart = e2eDartExecutable(root, windows: Platform.isWindows);
  if (!File(dart).existsSync()) {
    stderr.writeln(
      'dart not found at $dart. Run: fvm use --skip-pub-get --force '
      '(then git checkout -- .fvmrc .gitignore).',
    );
    exit(64);
  }

  final outcomes = <FileOutcome>[];
  for (final file in files) {
    stdout.writeln('== $file');
    final Process process;
    try {
      process = await Process.start(
        'fvm',
        flutterTestArgs(file, device, dart),
        workingDirectory: _appDir,
        mode: ProcessStartMode.inheritStdio,
        // На Windows `fvm` — .bat-обёртка, ей нужна оболочка.
        runInShell: Platform.isWindows,
      );
    } on ProcessException catch (e) {
      stderr.writeln('Cannot start fvm: ${e.message}');
      exit(64);
    }
    final outcome = fileOutcome(await process.exitCode);
    outcomes.add(outcome);
    if (outcome == FileOutcome.skipped) {
      stdout.writeln('SKIPPED (no tests ran): $file');
    } else if (outcome == FileOutcome.failed) {
      stdout.writeln('FAILED: $file');
    }
  }

  stdout.writeln('== Summary');
  for (var i = 0; i < files.length; i++) {
    stdout.writeln('${outcomes[i].name.toUpperCase()} ${files[i]}');
  }

  final summaryPath = Platform.environment['GITHUB_STEP_SUMMARY'];
  if (summaryPath != null && summaryPath.isNotEmpty) {
    final md = StringBuffer('### App e2e ($device)\n\n')
      ..writeln('| Result | File |')
      ..writeln('|---|---|');
    for (var i = 0; i < files.length; i++) {
      md.writeln('| ${outcomes[i].name} | `${files[i]}` |');
    }
    File(summaryPath).writeAsStringSync(md.toString(), mode: FileMode.append);
  }

  exit(runExitCode(outcomes));
}
