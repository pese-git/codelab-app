// Закрытие `CodeLabRootLifecycle`: параллельные ветки, изоляция шагов,
// идемпотентность (change `add-client-process-shutdown-on-exit`, задача 3.1;
// спецификация `agent-workbench-ui` «Выход из приложения завершает процессы
// клиента»; задачи 5.9, 5.11; design.md D2, D5, D6, D10 (`pendingSteps` —
// и не начатые шаги), D11 (две параллельные подветви после `workspace`)).
//
// Настоящий scope даёт Cubit-ы, резолвер встроенного агента и ядро клиента;
// подменяются только владельцы, поведением которых управляет тест:
// вкладки Terminal, рабочее пространство и транспорт.
import 'dart:async';

import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart'
    show AcpClientApplication, AcpTransport;
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:codelab_embedded/codelab_embedded.dart'
    as agent
    show EmbeddedAgent, LogLevel, Logger;
import 'package:codelab_desktop/app/app_scope.dart';
import 'package:codelab_desktop/app/embedded_transport_resolver.dart';
import 'package:codelab_desktop/app/appearance/app_appearance_cubit.dart';
import 'package:codelab_desktop/app/appearance/app_appearance_start.dart';
import 'package:codelab_desktop/app/language/app_language_cubit.dart';
import 'package:codelab_desktop/core/platform/app_appearance_preferences.dart';
import 'package:codelab_desktop/core/platform/system_accent_source.dart';
import 'package:codelab_desktop/core/platform/app_language_preferences.dart';
import 'package:codelab_desktop/core/platform/keep_awake_preferences.dart';
import 'package:codelab_desktop/features/workbench/application/keep_awake_controller.dart';
import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' show SessionId;
import 'package:flutter/widgets.dart' show Locale;
import 'package:codelab_desktop/app/secret_migration_offer.dart';
import 'package:codelab_desktop/app/navigation/navigation_cubit.dart';
import 'package:codelab_desktop/features/terminal/application/terminal_tabs_cubit.dart';
import 'package:codelab_desktop/features/workbench/application/secret_migration_cubit.dart';
import 'package:codelab_desktop/features/workbench/application/shell_cubit.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_client_workspace.dart';
import '../support/fake_external_link_opener.dart';
import '../support/fake_system_sleep_blocker.dart';
import '../support/fake_user_shell_launcher.dart';
import '../support/recording_logger.dart';
import '../support/test_app_scope.dart';

/// Транспорт, запоминающий предел, с которым его закрыли.
///
/// `FakeAcpTransport` — `final`, поэтому обёртка делегирует ему все вызовы.
final class _SpyTransport implements AcpTransport {
  final _inner = FakeAcpTransport();
  final closeTimeouts = <Duration?>[];

  @override
  Stream<JsonRpcMessage> get inbound => _inner.inbound;

  @override
  Stream<AcpTransportEvent> get events => _inner.events;

  @override
  AcpTransportState get state => _inner.state;

  @override
  Future<void> start() => _inner.start();

  @override
  Future<void> send(JsonRpcMessage message) => _inner.send(message);

  @override
  Future<void> close({Duration? timeout}) {
    closeTimeouts.add(timeout);
    return _inner.close(timeout: timeout);
  }
}

/// Вкладки, у которых `closeAll()` не завершается, пока тест не откроет ворота.
final class _HangingTabs extends TerminalTabsCubit {
  _HangingTabs({
    required super.workspace,
    required super.launcher,
    required super.directoryExists,
    required super.logger,
    required super.externalLinkOpener,
  });

  final gate = Completer<void>();
  var closeAllCalls = 0;

  @override
  Future<void> closeAll() {
    closeAllCalls++;
    return gate.future;
  }
}

/// Рабочее пространство, у которого `dispose` считается и может бросать.
final class _SpyWorkspace extends Fake implements ClientWorkspace {
  Object? disposeError;
  var disposeCalls = 0;

  /// Если задан, `dispose` не завершается, пока тест не завершит `Completer`.
  Completer<void>? disposeGate;

  @override
  Future<void> dispose() async {
    disposeCalls++;
    await disposeGate?.future;
    final error = disposeError;
    if (error != null) {
      throw error;
    }
  }
}

/// Логгер встроенного агента, запоминающий имена событий.
final class _AgentLog implements agent.Logger {
  final events = <String>[];

  @override
  bool isEnabled(agent.LogLevel level) => true;

  @override
  void log(
    agent.LogLevel level,
    String event, {
    Map<String, Object?> fields = const {},
    Object? error,
    StackTrace? stack,
  }) => events.add(event);
}

const _embeddedProfile = EmbeddedProfile(
  id: 'e',
  label: 'E',
  hostProfile: 'default',
);

/// Порт языка, у которого запись зависает до `gate`.
final class _HangingLanguagePreferences implements AppLanguagePreferences {
  final gate = Completer<void>();

  @override
  Future<AppLanguageLoad> load() async =>
      const AppLanguageLoad(AppLanguagePreference.system);

  @override
  Future<void> save(AppLanguagePreference preference) => gate.future;
}

/// Порт оформления, у которого запись зависает до `gate`.
final class _HangingAppearancePreferences implements AppAppearancePreferences {
  final gate = Completer<void>();

  @override
  Future<AppAppearanceLoad> load() async =>
      const AppAppearanceLoad(AppAppearanceSettings());

  @override
  Future<void> save(AppAppearanceSettings settings) => gate.future;
}

void main() {
  late _SpyTransport transport;
  late CodeLabTestBinding binding;
  late RecordingLogger logger;
  late _HangingTabs tabs;
  late _SpyWorkspace workspace;
  late CodeLabRootLifecycle lifecycle;
  late AcpClientApplication lifecycleApplication;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    transport = _SpyTransport();
    binding = CodeLabTestBinding();
    logger = RecordingLogger();
    final scope = binding.scope;
    tabs = _HangingTabs(
      workspace: FakeClientWorkspace(),
      launcher: FakeUserShellLauncher(),
      directoryExists: (_) async => true,
      logger: logger,
      externalLinkOpener: FakeExternalLinkOpener(),
    );
    workspace = _SpyWorkspace();
    lifecycleApplication = AcpClientApplication(transport: transport);
    lifecycle = CodeLabRootLifecycle(
      application: lifecycleApplication,
      transport: transport,
      workspace: workspace,
      embedded: scope.resolve<EmbeddedTransportResolver>(),
      embeddedCloseSettings: scope.resolve<EmbeddedCloseSettings>(),
      shellCubit: scope.resolve<CodeLabShellCubit>(),
      secretMigrationCubit: scope.resolve<SecretMigrationCubit>(),
      secretMigrationOffer: scope.resolve<SecretMigrationOffer>(),
      navigationCubit: scope.resolve<NavigationCubit>(),
      terminalTabsCubit: tabs,
      logger: logger,
    );
  });

  tearDown(() async {
    if (!tabs.gate.isCompleted) {
      tabs.gate.complete();
    }
    await tabs.close();
    // Верхнеуровневый `lifecycle` тоже владеет ядром клиента: освобождаем.
    await lifecycle.dispose();
  });

  test(
    'зависший closeAll() вкладок не задерживает закрытие ядра клиента',
    () async {
      final disposing = lifecycle.dispose();

      await pumpEventQueue();
      expect(transport.state, AcpTransportState.closed);
      expect(tabs.closeAllCalls, 1);
      expect(workspace.disposeCalls, 1);
      expect(lifecycle.pendingSteps, ['terminal']);

      tabs.gate.complete();
      await disposing.timeout(const Duration(seconds: 5));
      expect(lifecycle.pendingSteps, isEmpty);
    },
  );

  test('ядро клиента закрывается с пределом транспорта 2 с', () async {
    tabs.gate.complete();

    await lifecycle.dispose();

    expect(transport.closeTimeouts, contains(transportCloseTimeout));
  });

  test('сбой ClientWorkspace.dispose: событие без текста ошибки, остальные '
      'шаги выполнены', () async {
    tabs.gate.complete();
    workspace.disposeError = StateError('secret /home/user/path');

    await lifecycle.dispose();

    final event = logger.entries.singleWhere(
      (e) => e['event'] == 'app.shutdown_step_failed',
    );
    expect(event['step'], 'workspace');
    expect(event['error_type'], 'StateError');
    expect(event['level'], 'error');
    expect(event.toString(), isNot(contains('secret')));
    expect(event.keys.toSet(), {'event', 'level', 'step', 'error_type'});
    // Резолвер встроенного агента закрыт: новое открытие отменяется.
    await expectLater(
      binding.scope.resolve<EmbeddedTransportResolver>().open(
        const EmbeddedProfile(id: 'e', label: 'E', hostProfile: 'default'),
        projectDirectory: '/work/a',
      ),
      throwsA(isA<EmbeddedOpenCancelledException>()),
    );
    // Ядро клиента закрыто: его закрытие не пропущено сбоем предыдущего шага.
    expect(transport.closeTimeouts, contains(transportCloseTimeout));
    expect(transport.state, AcpTransportState.closed);
  });

  test('повторный dispose() возвращает тот же Future, владельцы вызваны '
      'один раз', () async {
    final first = lifecycle.dispose();
    final second = lifecycle.dispose();

    expect(identical(first, second), isTrue);
    tabs.gate.complete();
    await first;
    expect(identical(lifecycle.dispose(), first), isTrue);
    expect(tabs.closeAllCalls, 1);
    expect(workspace.disposeCalls, 1);
    expect(
      transport.closeTimeouts.where((t) => t == transportCloseTimeout),
      hasLength(1),
    );
  });

  // Задачи 5.9 и 5.11 change `add-client-process-shutdown-on-exit`
  // (design.md D10, D11): `pendingSteps` перечисляет и не начатые шаги;
  // клиентская ветка после `workspace` делится на агентскую и ACP-подветви.
  group('pendingSteps — все незавершённые шаги (D10)', () {
    const fullSet = [
      'terminal',
      'cubits',
      'workspace',
      'embedded',
      'migration_offer',
      'transport',
      'client',
    ];

    test('до dispose() пуст, сразу после — весь закрытый набор по порядку', () {
      expect(lifecycle.pendingSteps, isEmpty);

      final disposing = lifecycle.dispose();

      // Синхронно, до первого `await`: не начатые шаги тоже «не завершены».
      expect(lifecycle.pendingSteps, fullSet);
      tabs.gate.complete();
      return disposing;
    });

    test('зависший workspace: после Cubit-ов остаются workspace и хвост, '
        'после прохода список пуст', () async {
      workspace.disposeGate = Completer<void>();

      final disposing = lifecycle.dispose();
      await pumpEventQueue();

      expect(lifecycle.pendingSteps, [
        'terminal',
        'workspace',
        'embedded',
        'migration_offer',
        'transport',
        'client',
      ]);

      tabs.gate.complete();
      workspace.disposeGate!.complete();
      await disposing;
      expect(lifecycle.pendingSteps, isEmpty);
    });

    test('сбой шага убирает его имя из pendingSteps', () async {
      workspace.disposeError = StateError('boom');

      final disposing = lifecycle.dispose();
      await pumpEventQueue();

      // `terminal` ещё висит, `workspace` упал, остальное закрыто.
      expect(lifecycle.pendingSteps, ['terminal']);
      tabs.gate.complete();
      await disposing;
      expect(lifecycle.pendingSteps, isEmpty);
    });
  });

  // `add-desktop-localization`, D2, D10: закрытие `AppLanguageCubit` ждёт запись
  // выбора до 3 с, поэтому идёт отдельной параллельной ветвью со своим шагом
  // `language`, а не в шаге `cubits` перед workspace, агентом и транспортом.
  group('шаг language (D2, D10)', () {
    late _HangingLanguagePreferences preferences;
    late AppLanguageCubit languageCubit;
    late CodeLabRootLifecycle withLanguage;

    setUp(() {
      preferences = _HangingLanguagePreferences();
      languageCubit = AppLanguageCubit(
        preferences: preferences,
        preference: AppLanguagePreference.system,
        locale: const Locale('en'),
        closeWriteTimeout: const Duration(seconds: 30),
      );
      final scope = binding.scope;
      withLanguage = CodeLabRootLifecycle(
        application: AcpClientApplication(transport: transport),
        transport: transport,
        workspace: workspace,
        embedded: scope.resolve<EmbeddedTransportResolver>(),
        embeddedCloseSettings: scope.resolve<EmbeddedCloseSettings>(),
        shellCubit: scope.resolve<CodeLabShellCubit>(),
        secretMigrationCubit: scope.resolve<SecretMigrationCubit>(),
        secretMigrationOffer: scope.resolve<SecretMigrationOffer>(),
        navigationCubit: scope.resolve<NavigationCubit>(),
        terminalTabsCubit: tabs,
        languageCubit: languageCubit,
        logger: logger,
      );
      tabs.gate.complete();
    });

    tearDown(() async {
      if (!preferences.gate.isCompleted) preferences.gate.complete();
      await withLanguage.dispose();
    });

    test('зависшая запись языка не задерживает workspace, агента и '
        'транспорт; pendingSteps называет language', () async {
      unawaited(languageCubit.select(AppLanguagePreference.ru));

      final disposing = withLanguage.dispose();
      await pumpEventQueue();

      expect(workspace.disposeCalls, 1);
      expect(transport.state, AcpTransportState.closed);
      expect(withLanguage.pendingSteps, ['language']);

      preferences.gate.complete();
      await disposing.timeout(const Duration(seconds: 5));
      expect(withLanguage.pendingSteps, isEmpty);
    });

    test('без Cubit языка шага language нет', () {
      // `lifecycle` верхнего уровня собран без `languageCubit`.
      final disposing = lifecycle.dispose();

      // Вкладки уже освобождены в `setUp` группы.
      expect(lifecycle.pendingSteps, isNot(contains('language')));
      return disposing;
    });

    test('сразу после dispose() language — в закрытом наборе последним', () {
      final disposing = withLanguage.dispose();

      expect(withLanguage.pendingSteps.last, 'language');
      expect(withLanguage.pendingSteps, hasLength(8));
      return disposing;
    });
  });

  // `add-app-appearance-page`, D13 (задача 4.7): `AppAppearanceCubit.close()`
  // ждёт запись выбора до 3 с, поэтому шаг `appearance` идёт той же
  // параллельной веткой, что `language`: зависшая запись не задерживает
  // workspace, агента и транспорт.
  group('шаг appearance (D13)', () {
    late _HangingAppearancePreferences preferences;
    late AppAppearanceCubit appearanceCubit;
    late CodeLabRootLifecycle withAppearance;

    setUp(() {
      preferences = _HangingAppearancePreferences();
      appearanceCubit = AppAppearanceCubit(
        preferences: preferences,
        library: InMemoryThemeLibrary(),
        accentSource: const UnsupportedSystemAccentSource(),
        start: AppAppearanceStart.defaults,
        closeWriteTimeout: const Duration(seconds: 30),
      );
      final scope = binding.scope;
      withAppearance = CodeLabRootLifecycle(
        application: AcpClientApplication(transport: transport),
        transport: transport,
        workspace: workspace,
        embedded: scope.resolve<EmbeddedTransportResolver>(),
        embeddedCloseSettings: scope.resolve<EmbeddedCloseSettings>(),
        shellCubit: scope.resolve<CodeLabShellCubit>(),
        secretMigrationCubit: scope.resolve<SecretMigrationCubit>(),
        secretMigrationOffer: scope.resolve<SecretMigrationOffer>(),
        navigationCubit: scope.resolve<NavigationCubit>(),
        terminalTabsCubit: tabs,
        appearanceCubit: appearanceCubit,
        logger: logger,
      );
      tabs.gate.complete();
    });

    tearDown(() async {
      if (!preferences.gate.isCompleted) preferences.gate.complete();
      await withAppearance.dispose();
    });

    test('зависшая запись оформления не задерживает workspace, агента и '
        'транспорт; pendingSteps называет appearance', () async {
      unawaited(appearanceCubit.setMode(AppearanceMode.dark));

      final disposing = withAppearance.dispose();
      await pumpEventQueue();

      expect(workspace.disposeCalls, 1);
      expect(transport.state, AcpTransportState.closed);
      expect(withAppearance.pendingSteps, ['appearance']);

      preferences.gate.complete();
      await disposing.timeout(const Duration(seconds: 5));
      expect(withAppearance.pendingSteps, isEmpty);
    });

    test('без Cubit оформления шага appearance нет', () {
      final disposing = lifecycle.dispose();

      expect(lifecycle.pendingSteps, isNot(contains('appearance')));
      return disposing;
    });

    test('сразу после dispose() appearance — в закрытом наборе последним', () {
      final disposing = withAppearance.dispose();

      expect(withAppearance.pendingSteps.last, 'appearance');
      return disposing;
    });
  });

  group('две параллельные подветви после workspace (D11)', () {
    late Completer<agent.EmbeddedAgent> opening;
    late EmbeddedTransportResolver resolver;
    late SecretMigrationOffer offer;
    late _AgentLog agentLog;
    late CodeLabRootLifecycle hanging;
    late bool offerClosed;

    CodeLabRootLifecycle build({
      Duration timeout = const Duration(seconds: 10),
    }) {
      final scope = binding.scope;
      return CodeLabRootLifecycle(
        application: AcpClientApplication(transport: transport),
        transport: transport,
        workspace: workspace,
        embedded: resolver,
        embeddedCloseSettings: EmbeddedCloseSettings(
          timeout: timeout,
          logger: agentLog,
        ),
        shellCubit: scope.resolve<CodeLabShellCubit>(),
        secretMigrationCubit: scope.resolve<SecretMigrationCubit>(),
        secretMigrationOffer: offer,
        navigationCubit: scope.resolve<NavigationCubit>(),
        terminalTabsCubit: tabs,
        logger: logger,
      );
    }

    /// Начинает открытие, которое висит на `opening`: `close()` резолвера
    /// ждёт его через `_tail`.
    Future<void> startHangingOpen() async {
      unawaited(
        resolver
            .open(_embeddedProfile, projectDirectory: '/work/a')
            .then<void>((_) {}, onError: (Object _) {}),
      );
      await pumpEventQueue();
    }

    setUp(() {
      opening = Completer<agent.EmbeddedAgent>();
      offer = SecretMigrationOffer();
      offerClosed = false;
      offer.changes.listen((_) {}, onDone: () => offerClosed = true);
      agentLog = _AgentLog();
      // Неиспользованное открытие не должно давать необработанную ошибку.
      opening.future.ignore();
      resolver = EmbeddedTransportResolver(
        ({required cwd, required hostProfile}) => opening.future,
        offer: offer,
      );
      hanging = build();
      tabs.gate.complete();
    });

    tearDown(() async {
      if (!opening.isCompleted) {
        opening.completeError(StateError('teardown'));
      }
      await hanging.dispose();
    });

    test('зависший резолвер не задерживает транспорт и ядро клиента', () async {
      await startHangingOpen();

      final disposing = hanging.dispose();
      await pumpEventQueue();

      expect(transport.closeTimeouts, contains(transportCloseTimeout));
      expect(transport.closeTimeouts, contains(null));
      expect(transport.state, AcpTransportState.closed);
      // Агентская подветвь ещё стоит на `embedded`, ACP-подветвь завершена.
      expect(hanging.pendingSteps, ['embedded', 'migration_offer']);
      expect(offerClosed, isFalse);

      opening.completeError(StateError('open failed'));
      await disposing;
      expect(hanging.pendingSteps, isEmpty);
    });

    test('источник предложения закрывается только после close() резолвера, '
        'эта подветвь не закрывает ядро раньше', () async {
      await startHangingOpen();

      final disposing = hanging.dispose();
      await pumpEventQueue();
      expect(offerClosed, isFalse);

      opening.completeError(StateError('open failed'));
      await pumpEventQueue();

      expect(offerClosed, isTrue);
      await disposing;
    });

    test('embedded и client начинаются после завершения workspace', () async {
      workspace.disposeGate = Completer<void>();

      final disposing = hanging.dispose();
      await pumpEventQueue();

      expect(transport.closeTimeouts, isEmpty);
      expect(offerClosed, isFalse);
      // Резолвер ещё не закрыт: открытие принимается (в очередь не ставим —
      // проверяем по состоянию транспорта и списку шагов).
      expect(hanging.pendingSteps, contains('embedded'));

      workspace.disposeGate!.complete();
      await disposing;

      expect(transport.closeTimeouts, contains(transportCloseTimeout));
      expect(offerClosed, isTrue);
      await expectLater(
        resolver.open(_embeddedProfile, projectDirectory: '/work/a'),
        throwsA(isA<EmbeddedOpenCancelledException>()),
      );
    });

    test('embedded.close_timeout пишется по истечении предела, закрытие '
        'идёт дальше', () async {
      // Предел укорочен ради скорости теста: значение 10 с задаёт
      // `CodeLabEmbeddedAgentModule` (по умолчанию 10 с); здесь
      // важно поведение при его истечении (без опроса: `dispose()` сам
      // завершается по таймауту, пока открытие висит).
      // Первый `hanging` из setUp в тесте не используется; tearDown группы
      // видит уже новый, поэтому прежний освобождаем отдельно.
      addTearDown(hanging.dispose);
      hanging = build(timeout: const Duration(milliseconds: 20));
      await startHangingOpen();

      await hanging.dispose();

      expect(agentLog.events, ['embedded.close_timeout']);
      expect(transport.closeTimeouts, contains(transportCloseTimeout));
      expect(offerClosed, isTrue);
      expect(hanging.pendingSteps, isEmpty);
    });
  });

  // `add-session-management-actions`, D6 (задача 3.2): выход из app освобождает
  // системный wake lock шагом `keep_awake`; без контроллера шага нет.
  group('шаг keep_awake (D6)', () {
    late FakeClientWorkspace keepAwakeWorkspace;
    late FakeSystemSleepBlocker blocker;
    late KeepAwakeController keepAwake;
    late CodeLabRootLifecycle withKeepAwake;

    setUp(() async {
      keepAwakeWorkspace = FakeClientWorkspace();
      blocker = FakeSystemSleepBlocker();
      keepAwake = KeepAwakeController(
        workspace: keepAwakeWorkspace,
        blocker: blocker,
        preferences: _KeepAwakeOn(),
        logger: logger,
      );
      await keepAwake.ready;
      keepAwakeWorkspace.emit(
        WorkspaceState(
          connection: const ConnectionView.connected(),
          sessions: [
            SessionSummaryView(
              id: SessionId('s1'),
              cwd: '/work',
              status: SessionStatusView.running,
            ),
          ],
        ),
      );
      await pumpEventQueue();
      final scope = binding.scope;
      withKeepAwake = CodeLabRootLifecycle(
        application: AcpClientApplication(transport: transport),
        transport: transport,
        workspace: workspace,
        embedded: scope.resolve<EmbeddedTransportResolver>(),
        embeddedCloseSettings: scope.resolve<EmbeddedCloseSettings>(),
        shellCubit: scope.resolve<CodeLabShellCubit>(),
        secretMigrationCubit: scope.resolve<SecretMigrationCubit>(),
        secretMigrationOffer: scope.resolve<SecretMigrationOffer>(),
        navigationCubit: scope.resolve<NavigationCubit>(),
        terminalTabsCubit: tabs,
        keepAwakeController: keepAwake,
        logger: logger,
      );
      tabs.gate.complete();
    });

    tearDown(() async {
      await withKeepAwake.dispose();
      await keepAwakeWorkspace.close();
    });

    test(
      'dispose() releases a held lock; the step is pending until then',
      () async {
        expect(blocker.held, 1);

        final disposing = withKeepAwake.dispose();
        expect(withKeepAwake.pendingSteps, contains('keep_awake'));
        await disposing;

        expect(blocker.calls, ['acquire', 'release']);
        expect(withKeepAwake.pendingSteps, isEmpty);
      },
    );

    test('without the controller there is no keep_awake step', () {
      final disposing = lifecycle.dispose();

      expect(lifecycle.pendingSteps, isNot(contains('keep_awake')));
      return disposing;
    });
  });
}

final class _KeepAwakeOn implements KeepAwakePreferences {
  @override
  Future<bool> load() async => true;

  @override
  Future<void> save(bool enabled) async {}
}
