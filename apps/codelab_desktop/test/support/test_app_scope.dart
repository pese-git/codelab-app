import 'dart:convert';

import 'package:codelab_desktop/app/app_scope.dart';
import 'package:codelab_desktop/app/appearance/app_appearance_start.dart';
import 'package:codelab_desktop/app/language/app_language_start.dart';
import 'package:codelab_desktop/app/onboarding/onboarding_start.dart';
import 'package:codelab_desktop/core/platform/local_path_kind.dart';
import 'package:codelab_desktop/core/platform/onboarding_preferences.dart'
    show OnboardingPreferences;
import 'package:codelab_desktop/features/onboarding/application/onboarding_probe.dart'
    show OnboardingProbe;
import 'package:codelab_setup/codelab_setup.dart' show NoProviderConfigured;
import 'package:codelab_desktop/core/platform/app_appearance_preferences.dart'
    show AppAppearancePreferences;
import 'package:codelab_desktop/core/platform/system_accent_source.dart'
    show SystemAccentSource;
import 'package:codelab_desktop/core/platform/local_folder_opener.dart';
import 'package:codelab_desktop/core/platform/keep_awake_preferences.dart'
    show KeepAwakePreferences;
import 'package:codelab_desktop/core/platform/startup_preferences.dart';
import 'package:codelab_desktop/core/platform/system_sleep_blocker.dart'
    show SystemSleepBlocker;
import 'package:codelab_desktop/features/settings/application/about_diagnostics.dart';
import 'package:codelab_desktop/features/settings/application/legal_ports.dart';
import 'package:codelab_desktop/core/platform/app_language_preferences.dart'
    show AppLanguagePreference, AppLanguagePreferences;
import 'package:codelab_desktop/core/platform/shared_preferences_workspace_snapshot_store.dart'
    show kWorkspaceSnapshotPrefsKey;
import 'package:codelab_desktop/app/navigation/settings_page.dart';
import 'package:codelab_desktop/core/platform/external_link_opener.dart';
import 'package:codelab_desktop/core/platform/protocol_export_saver.dart'
    show ProtocolExportSaver;
import 'package:codelab_desktop/core/platform/usage_csv_saver.dart'
    show UsageCsvSaver;
import 'package:codelab_desktop/core/platform/user_shell_launcher.dart'
    show UserShellLauncher;
import 'package:codelab_desktop/core/platform/project_folder_picker.dart'
    show ProjectFolderPicker;
import 'package:codelab_desktop/features/workbench/application/connection_cubit.dart'
    show stdioConnectionProfileOf;
import 'package:codelab_desktop/features/workbench/application/shell_cubit.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart'
    show TerminalProcessRunner;
import 'package:codelab_acp_transports/codelab_acp_transports.dart'
    show codelabAgentStdioProfile;
import 'package:codelab_client_core/codelab_client_core.dart'
    show
        InMemorySessionOrganizationStore,
        ProfileSecrets,
        ProfileStore,
        ProjectFiles,
        RecentProjectsStore,
        SessionOrganizationStore,
        ThemeLibrary;
import 'package:codelab_desktop/features/settings/application/provider_settings_session.dart'
    show ProviderSettingsOpener;
import 'package:codelab_client_io/codelab_client_io.dart' show DirectoryExists;
import 'package:cherrypick/cherrypick.dart';
import 'package:codelab_embedded/codelab_embedded.dart'
    show EmbeddedAgent, EmbeddedAgentOpener;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart'
    show TestWidgetsFlutterBinding, addTearDown;
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_onboarding.dart';
import 'fake_recent_projects_store.dart';
import 'in_memory_profile_store.dart';

/// stdio-профиль, который тестовая сборка делает профилем по умолчанию.
///
/// Почему: до change `add-app-settings-shell` форма подключения стартовала с
/// `codelabAgentStdioProfile`, и сотни проверок подключения опираются на «Connect
/// запускает stdio-агента через `stdioTransportFactory`». Теперь профиль по
/// умолчанию — встроенный агент (D5), поэтому тестовая сборка явно хранит
/// выбор этого профиля, как это делает пользователь радиокнопкой
/// (`codelab.connection.default_profile`). Тесты правила «нет выбора —
/// встроенный агент» передают `stdioDefault: false`.
final testStdioProfile = stdioConnectionProfileOf(codelabAgentStdioProfile);

/// Открыватель встроенного агента по умолчанию в тестах: сразу падает.
///
/// Почему: настоящий `localEmbeddedAgentOpener` без заданного окружения читает
/// реальный `~/.codelab` разработчика, и исход теста зависел бы от машины.
/// Для чего: тесты, которым встроенный агент не нужен, получают
/// предсказуемый `ConnectionFailed` без ввода-вывода и таймеров.
/// Как использовать: подставляется `CodeLabTestBinding`, если не переданы
/// ни `embeddedOpener`, ни `environment`.
Future<EmbeddedAgent> _embeddedAgentNotInThisTest({
  required String cwd,
  required String hostProfile,
}) async => throw StateError('the embedded agent is not part of this test');

/// Выбор папки по умолчанию в тестах: пользователь закрыл диалог.
final class _NoFolderPicker implements ProjectFolderPicker {
  const _NoFolderPicker();

  @override
  Future<String?> pickFolder({String? initialDirectory}) async => null;
}

/// Снимок рабочего пространства с одним выбранным проектом [project] и без
/// открытых сессий.
String _snapshotOf(String project) => jsonEncode({
  'version': 1,
  'windows': {
    'main': {'projectDirectory': project, 'openSessions': <Object?>[]},
  },
});

/// Тестовая сборка графа app.
///
/// Почему: без выбранного проекта у app нет папки агента и сессий
/// (require-project-folder/design.md, D1, D20), поэтому тесты, которые
/// подключаются и создают сессии, должны явно начинать с проекта.
///
/// Как использовать: [project] — путь стартового проекта; он подкладывается
/// снимком рабочего пространства и выбирается при создании `SettingsCubit`
/// (ждать выбора — `SettingsCubit.projectRestored`). Без [project] проект не
/// выбран.
final class CodeLabTestBinding {
  CodeLabTestBinding({
    FakeAcpTransport? transport,
    CodeLabStdioTransportFactory? stdioTransportFactory,
    CodeLabWebSocketTransportFactory? webSocketTransportFactory,
    Map<String, Object> preferences = const {},
    DirectoryExists? directoryExists,
    // Вид брошенного пути (`add-empty-project-screen`, D4): без шва — реальная
    // файловая система.
    LocalPathKindOf? localPathKind,
    EmbeddedAgentOpener? embeddedOpener,
    Map<String, String>? environment,
    SettingsPages? settingsPages,
    ProfileStore? profileStore,
    // Недавние проекты прошлого запуска (D7 `share-recent-projects-store`):
    // начальный список хранилища в памяти; [recentProjectsStore] — свой двойник.
    List<String> recentProjects = const [],
    RecentProjectsStore? recentProjectsStore,
    ProfileSecrets? profileSecrets,
    ProviderSettingsOpener? providerSettingsOpener,
    Future<bool> Function(String cwd)? providerSetupProbe,
    UserShellLauncher? userShellLauncher,
    TerminalProcessRunner? terminalProcessRunner,
    ExternalLinkOpener? externalLinkOpener,
    ProjectFiles? projectFiles,
    bool stdioDefault = true,
    String? project,
    ProjectFolderPicker? projectFolderPicker,
    UsageCsvSaver? usageCsvSaver,
    // Режим сборки и порт экспорта панели Protocol (`redesign-protocol-pane`,
    // D3, D10): без швов — `kDebugMode` и диалог `file_selector`.
    bool? debugBuild,
    ProtocolExportSaver? protocolExportSaver,
    // Язык первого кадра (D9): по умолчанию `en`, поэтому существующие
    // проверки текстов на английском не меняются.
    Locale locale = const Locale('en'),
    // Выбор пользователя в начальном состоянии; по умолчанию `system`, как
    // без сохранённого значения (язык при этом задаёт [locale]).
    AppLanguagePreference languagePreference = AppLanguagePreference.system,
    // Целиком начальный язык с диагностикой чтения (события `app.*`).
    AppLanguageStart? languageStart,
    // Onboarding первого запуска (`add-app-onboarding`, D3): без шва он не
    // показывается, и прежние тесты рабочего места не меняются. Порты фактов и
    // флага подменены двойниками, чтобы тест не читал `~/.codelab` и
    // `shared_preferences`.
    OnboardingStart? onboarding,
    OnboardingProbe? onboardingProbe,
    OnboardingPreferences? onboardingPreferences,
    // Порт хранения языка: тесты сбоя записи подставляют двойник; без него
    // запись идёт в `shared_preferences` (мок в памяти).
    AppLanguagePreferences? languagePreferences,
    // Оформление первого кадра (`add-app-appearance-page`, D13): по умолчанию
    // `Match system` и встроенные темы, как без сохранённого выбора.
    AppAppearanceStart? appearance,
    // Порт хранения оформления: тесты сбоя записи подставляют двойник.
    AppAppearancePreferences? appearancePreferences,
    // Каталог пользовательских тем: по умолчанию пустой, в памяти.
    ThemeLibrary? themeLibrary,
    // Порт системного акцента: по умолчанию платформа без акцента.
    SystemAccentSource? systemAccentSource,
    // Порт настроек запуска (D9): тесты сбоя чтения и записи подставляют
    // двойник; без него — `shared_preferences` (мок в памяти).
    StartupPreferences? startupPreferences,
    // Данные раздела «About» (D11): тесты задают версии и пути сами.
    AboutInfo? aboutInfo,
    // Порты страницы «Legal» (`add-app-legal-page`, D7): тесты не читают
    // `rootBundle` и реестр лицензий.
    LegalPorts? legalPorts,
    LocalFolderOpener? localFolderOpener,
    // Часы рабочего места (задержки ответа сочетанием, D14): тест двигает их
    // явно, а не ждёт реальное время (`testing.md` §20).
    DateTime Function()? clock,
    // Организация сессий (закрепление, архив; `add-session-management-actions`,
    // D19): по умолчанию в памяти, настоящий файл `$CODELAB_HOME` разработчика
    // тесты не трогают.
    SessionOrganizationStore? sessionOrganizationStore,
    // Запрет сна (D6): по умолчанию порт «не поддержан»; тесты передают
    // `FakeSystemSleepBlocker`. Хранение настройки — в памяти, чтобы
    // `shared_preferences` теста не делили лок.
    SystemSleepBlocker? systemSleepBlocker,
    KeepAwakePreferences? keepAwakePreferences,
  }) : transport = transport ?? FakeAcpTransport() {
    // `shared_preferences` в тестах нужен остальным настройкам (снимок
    // рабочего пространства, профиль по умолчанию): у плагина нет реализации
    // канала, и без мока его чтение падало бы `MissingPluginException`.
    // Недавние проекты в нём больше не живут (D7): они в хранилище памяти.
    // [preferences] — сохранённое прошлым запуском.
    SharedPreferences.setMockInitialValues({
      if (stdioDefault)
        'codelab.connection.default_profile': testStdioProfile.id,
      // Стартовый проект — снимок рабочего пространства, который app
      // восстанавливает обычным `restoreProject`, как после перезапуска
      // (require-project-folder/design.md, D20). Явный [preferences]
      // переопределяет его.
      if (project != null) kWorkspaceSnapshotPrefsKey: _snapshotOf(project),
      ...preferences,
    });
    scope = createCodeLabRootScope(
      languagePreferences: languagePreferences,
      appearance: appearance,
      appearancePreferences: appearancePreferences,
      themeLibrary: themeLibrary,
      systemAccentSource: systemAccentSource,
      startupPreferences: startupPreferences,
      aboutInfo: aboutInfo,
      legalPorts: legalPorts,
      localFolderOpener: localFolderOpener,
      onboarding: onboarding,
      onboardingProbe:
          onboardingProbe ??
          FakeOnboardingProbe(onboardingFacts(const NoProviderConfigured())),
      onboardingPreferences:
          onboardingPreferences ?? FakeOnboardingPreferences(),
      language:
          languageStart ??
          AppLanguageStart(preference: languagePreference, locale: locale),
      transportFactory: () => this.transport,
      stdioTransportFactory: stdioTransportFactory,
      webSocketTransportFactory: webSocketTransportFactory,
      // Тесты работают с вымышленными путями вроде `/work/app`; по
      // умолчанию любая папка считается существующей.
      directoryExists: directoryExists ?? (_) async => true,
      localPathKind: localPathKind,
      // Без своего окружения настоящий открыватель читал бы реальный
      // `~/.codelab/config.yaml` разработчика: исход теста зависел бы от
      // машины, а открытый агент оставлял бы таймер опроса конфига
      // (`ConfigWatcher`) в fake-async зоне. Поэтому по умолчанию встроенный
      // агент не открывается; тест с временным `CODELAB_HOME` передаёт
      // `environment:` и получает настоящий открыватель на изолированной
      // папке.
      embeddedOpener:
          embeddedOpener ??
          (environment == null ? _embeddedAgentNotInThisTest : null),
      environment: environment,
      settingsPages: settingsPages,
      // Файл профилей в `testWidgets` зависал бы в fake-async зоне: тесты
      // работают с хранилищем в памяти, а настоящий файл проверяет
      // `app_scope_profiles_test.dart`.
      profileStore:
          profileStore ??
          InMemoryProfileStore([if (stdioDefault) testStdioProfile]),
      // Настоящий файл читал бы `$CODELAB_HOME` разработчика и зависал бы в
      // fake-async зоне: по умолчанию — хранилище в памяти (D7).
      recentProjectsStore:
          recentProjectsStore ??
          FakeRecentProjectsStore.ofPaths(recentProjects),
      // Настоящее хранилище читало бы `$CODELAB_HOME` разработчика: тесты
      // передают двойник (`FakeProfileSecrets`) либо остаются с хранилищем
      // «не открыто».
      profileSecrets: profileSecrets,
      // Настоящая сессия читала бы `$CODELAB_HOME` разработчика: тесты
      // страницы «Providers» передают двойник, остальные не открывают её.
      providerSettingsOpener:
          providerSettingsOpener ??
          (access, env) async =>
              throw StateError('provider settings are not part of this test'),
      // Настоящая функция читала бы `$CODELAB_HOME` разработчика: по
      // умолчанию «провайдер не нужен» (прежнее поведение баннера).
      providerSetupProbe: providerSetupProbe ?? (cwd) async => false,
      // Настоящий `pty2` в тестах не запускается: по умолчанию — порт по
      // умолчанию app (без вкладок он ничего не делает), тесты терминала
      // передают `FakeUserShellLauncher`.
      userShellLauncher: userShellLauncher,
      terminalProcessRunner: terminalProcessRunner,
      debugBuild: debugBuild,
      protocolExportSaver: protocolExportSaver,
      // Настоящий `url_launcher` открывал бы браузер: тесты ссылок терминала
      // передают `FakeExternalLinkOpener`.
      externalLinkOpener: externalLinkOpener,
      // Без подмены «Open folder…» открыл бы системный диалог.
      projectFolderPicker: projectFolderPicker ?? const _NoFolderPicker(),
      // Настоящий порт открывал бы системный диалог сохранения: тесты панели
      // Usage передают `FakeUsageCsvSaver` (change `add-desktop-usage-pane`, D5).
      usageCsvSaver: usageCsvSaver,
      // Настоящий `IoProjectFiles` читал бы диск разработчика и зависал бы в
      // fake-async зоне: панель Files в тестах есть, только если тест передал
      // двойник (`FakeProjectFiles`).
      projectFiles: projectFiles,
      projectFilesEnabled: projectFiles != null,
      clock: clock,
      sessionOrganizationStore:
          sessionOrganizationStore ?? InMemorySessionOrganizationStore(),
      systemSleepBlocker: systemSleepBlocker,
      keepAwakePreferences: keepAwakePreferences,
    );
    // `CherryPick.openRootScope()` is a process-global singleton that
    // silently REUSES an unclosed scope, so a test that fails before its own
    // `closeCodeLabRootScope()` would corrupt every later test. Close it
    // here regardless.
    addTearDown(closeCodeLabRootScopeInTest);
  }

  final FakeAcpTransport transport;
  late final Scope scope;

  Widget bootstrap({required Widget child}) =>
      CodeLabBootstrap(scope: scope, child: child);
}

/// Closes the root scope from teardown, where a plain `await` can hang.
///
/// The scope is built inside the test's fake-async zone, so the file log
/// outputs' write queues (`AsyncRotatingFileOutput.flushed`) are fake-zone
/// futures that are resumed by *real* file I/O. `flutter_test` flushes the
/// fake microtask queue only inside `pump`/`idle`, so once the test body
/// has ended (or threw) nothing resumes them and `await flushed` never
/// completes. Alternate real event-loop turns with explicit flushes until
/// the scope is closed.
Future<void> closeCodeLabRootScopeInTest() async {
  final TestWidgetsFlutterBinding binding;
  try {
    binding = TestWidgetsFlutterBinding.instance;
  } on FlutterError {
    // A plain `test()` has no widget binding, hence no fake zone to flush.
    await closeCodeLabRootScope();
    return;
  }
  var closed = false;
  final closing = closeCodeLabRootScope().whenComplete(() => closed = true);
  while (!closed && binding.inTest) {
    await binding.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    if (binding.inTest) {
      await binding.idle();
    }
  }
  await closing;
}
