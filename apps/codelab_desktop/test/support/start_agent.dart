import 'package:codelab_client_core/codelab_client_core.dart'
    show ConnectionProfile;
import 'package:codelab_desktop/features/workbench/application/shell_cubit.dart';
import 'package:flutter_test/flutter_test.dart';

/// Тестовая замена прежнего `connect([profile])` (change
/// `require-project-folder`, D20).
///
/// Почему: ручного Connect нет, агент стартует по триггерам D13. Тесты, которые
/// проверяли подключение профиля, теперь «Use» профиля и триггер запуска
/// (`startOnLaunch`); ожидания исхода те же.
///
/// Как использовать: `await cubit.startWith(profile)` — выбрать профиль и
/// стартовать агента в выбранном проекте. Проект тест выбирает сам (снимок
/// `CodeLabTestBinding(project:)` или `selectProject`); если выбор проекта уже
/// стартовал агента другим профилем, `startWith` его не перезапускает — тест
/// сначала выбирает профиль (`useProfile`), а потом проект.
extension CodeLabShellStart on CodeLabShellCubit {
  Future<void> startWith([ConnectionProfile? profile]) async {
    if (profile != null) {
      await useProfile(profile);
    }
    await startOnLaunch();
  }
}

/// Предел шагов цикла в [driveInFakeZone]: защита от вечного ожидания.
const int _maxPumpSteps = 50;

/// Выполняет [body] в fake-async зоне теста и качает её `pump`-ами до конца.
///
/// Почему: ядро клиента подписано на транспорт в зоне `testWidgets`, и его
/// продолжения (после старта агента оно ждёт загрузку организации сессий,
/// `add-session-management-actions`) идут микрозадачами этой зоны. Голый
/// `tester.runAsync(...)` их не продвигает и ждёт вечно.
///
/// Как использовать: `await driveInFakeZone(tester, () => cubit.startWith())`
/// вместо `await tester.runAsync(() => cubit.startWith())`.
Future<T> driveInFakeZone<T>(
  WidgetTester tester,
  Future<T> Function() body,
) async {
  var done = false;
  late T result;
  Object? failure;
  StackTrace? trace;
  final running = body().then<void>(
    (value) {
      result = value;
      done = true;
    },
    onError: (Object error, StackTrace stack) {
      failure = error;
      trace = stack;
      done = true;
    },
  );
  // Без опроса по настенным часам (`docs/architecture/testing.md`, «Future.delayed
  // для синхронизации»): шаг — один оборот реальной очереди событий
  // (`runAsync(Future.delayed(Duration.zero))`, время не ждём — на нём живут
  // реальные async-части тестовой обвязки: ввод-вывод, фабрики транспорта) и
  // `pump` fake-зоны, который продвигает микрозадачи ядра клиента (загрузка
  // организации сессий) и таймеры тела на фиксированный шаг fake-времени.
  // Сейчас хватает одного шага; запас нужен только для тел с цепочкой ожиданий.
  for (var i = 0; i < _maxPumpSteps && !done; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 5));
  }
  if (!done) {
    throw StateError(
      'driveInFakeZone: body did not complete in $_maxPumpSteps steps',
    );
  }
  await running;
  if (failure != null) {
    Error.throwWithStackTrace(failure!, trace!);
  }
  return result;
}
