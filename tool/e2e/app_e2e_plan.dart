/// План прогона интеграционных тестов `apps/codelab_desktop/integration_test/`
/// по файлам.
///
/// Почему: `flutter test integration_test -d <устройство>` на весь каталог
/// запускает только первый файл, следующие падают «Unable to start the app on
/// the device» (эмпирика change `add-windows-e2e-ci`, D3; так же ведёт себя
/// macOS). Поэтому каждый файл идёт отдельным вызовом, а правила «какие файлы»,
/// «что такое пропуск» и «каким должен быть итог» вынесены сюда в чистые
/// функции, чтобы их проверял тест сторожа
/// (`codelab_architecture_tests/test/app_e2e_plan_test.dart`).
///
/// Для чего: единственное место этих правил для Windows-приёмки и любого
/// другого устройства; точка входа `tool/e2e/run_app_e2e.dart` только
/// запускает процессы и печатает итог. Файл без IO и пакетов: запускается
/// через `fvm dart run` без зависимостей.
///
/// Как использовать: [appE2eFiles] выбирает файлы, [flutterTestArgs] строит
/// аргументы `fvm`, [fileOutcome] переводит код выхода в [FileOutcome],
/// [runExitCode] даёт код выхода раннера.
library;

/// Итог прогона одного файла интеграционного теста.
enum FileOutcome {
  /// Файл прошёл (код выхода 0).
  passed,

  /// Файл без запущенных тестов (код 79), не падение.
  skipped,

  /// Любой другой код выхода.
  failed,
}

/// Код выхода `package:test` «No tests ran»: в файле остались только тесты,
/// исключённые тегом (`scripted-only`), или все пропущены. Это пропуск файла,
/// а не падение (как в `test:e2e:app:dart-agent`).
const int noTestsRanExitCode = 79;

/// Переводит код выхода `flutter test` одного файла в [FileOutcome].
FileOutcome fileOutcome(int exitCode) => switch (exitCode) {
  0 => FileOutcome.passed,
  noTestsRanExitCode => FileOutcome.skipped,
  _ => FileOutcome.failed,
};

/// Код выхода раннера: `1`, если упал хотя бы один файл, иначе `0`.
///
/// Остальные файлы прогоняются всегда; падение первого не прерывает прогон
/// (спецификация `testing-quality`, «Раннер интеграционных тестов app по
/// файлам»).
int runExitCode(List<FileOutcome> outcomes) =>
    outcomes.contains(FileOutcome.failed) ? 1 : 0;

/// Путь к `dart` FVM-закреплённого SDK для `--dart-define=CODELAB_E2E_DART`.
///
/// Почему: scripted-агенту e2e нужен реальный `dart`. На Windows это
/// `dart.exe` в кэше SDK (`bin/dart` там — bat-обёртка), на остальных ОС —
/// `bin/dart`, как в macOS-скриптах Melos (D3). Ссылка `.fvm/flutter_sdk`
/// создаётся `fvm use --skip-pub-get --force`.
String e2eDartExecutable(String repoRoot, {required bool windows}) {
  final root = repoRoot.endsWith('/') || repoRoot.endsWith(r'\')
      ? repoRoot.substring(0, repoRoot.length - 1)
      : repoRoot;
  return windows
      ? '$root/.fvm/flutter_sdk/bin/cache/dart-sdk/bin/dart.exe'
      : '$root/.fvm/flutter_sdk/bin/dart';
}

/// Аргументы `fvm` для одного файла: `flutter test FILE -d DEVICE
/// --dart-define=CODELAB_E2E_DART=DART EXTRA`.
List<String> flutterTestArgs(
  String file,
  String device,
  String dart, {
  List<String> extra = const [],
}) => [
  'flutter',
  'test',
  file,
  '-d',
  device,
  '--dart-define=CODELAB_E2E_DART=$dart',
  ...extra,
];

/// Файлы для прогона из [listing] (пути вида `integration_test/<имя>`).
///
/// Берутся только `integration_test/*_test.dart` без `flutter_test_config.dart`
/// и `support/`; результат отсортирован. Явно переданные [only] должны быть из
/// этого набора, иначе [ArgumentError] с именем файла (до первого запуска).
List<String> appE2eFiles(List<String> listing, {List<String> only = const []}) {
  final files =
      listing
          .map((f) => f.replaceAll(r'\', '/'))
          .where(
            (f) =>
                f.startsWith('integration_test/') &&
                f.endsWith('_test.dart') &&
                !f.substring('integration_test/'.length).contains('/') &&
                f != 'integration_test/flutter_test_config.dart',
          )
          .toSet()
          .toList()
        ..sort();
  if (only.isEmpty) return files;
  final wanted = only.map((f) => f.replaceAll(r'\', '/')).toList();
  for (final f in wanted) {
    if (!files.contains(f)) {
      throw ArgumentError('Unknown integration test file: $f');
    }
  }
  return files.where(wanted.contains).toList();
}

/// Допустимо ли имя устройства для `-d`.
///
/// Почему: на Windows `fvm` запускается через оболочку (`runInShell`), и
/// произвольная строка в `--device` была бы подстановкой команды.
/// Для чего: ранняя проверка аргумента (код выхода 64) до запуска процессов.
bool isValidE2eDevice(String device) =>
    RegExp(r'^[a-z0-9_-]+$').hasMatch(device);
