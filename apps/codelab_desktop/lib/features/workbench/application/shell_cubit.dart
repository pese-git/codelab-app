import 'dart:async';

import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_io/codelab_client_io.dart' show DirectoryExists;

import 'package:codelab_client_core/codelab_client_core.dart'
    show
        AcpClientBackend,
        ClientWorkspace,
        ConfigTransportResolver,
        ConnectionProfile,
        EmbeddedProfile,
        ProfileWorkspace,
        ProfileSecretSource,
        RecentProjectsStore,
        SecretSource,
        SessionStatusView,
        StdioProfile,
        WebSocketProfile,
        WorkspaceDiagnostic;
import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_transports/codelab_acp_transports.dart'
    show StdioAcpAgentProfile;
import 'package:codelab_ui/codelab_ui.dart';
import 'package:flutter/painting.dart' show ImageProvider;
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/language/app_language_cubit.dart' show AppStrings;
import '../../../app/provider_setup_offer.dart';
import '../../../core/platform/dock_layout_store.dart';
import '../../../core/platform/external_link_opener.dart';
import '../../../core/platform/limited_network_image.dart';
import '../../../core/platform/link_policy.dart';
import '../../../core/platform/local_path_kind.dart';
import '../../../core/platform/project_folder_picker.dart';
import '../../../core/platform/startup_preferences.dart';
import '../../../core/platform/usage_csv_saver.dart';
import '../../settings/application/default_profile_resolver.dart';
import 'agents_pane_data.dart' show AgentsShowTarget;
import 'approval_go_to_target.dart';
import 'approval_shortcut_decision.dart';
import 'active_session_cubit.dart';
import 'connection_cubit.dart';
import 'layout_cubit.dart';
import 'sessions_cubit.dart';
import 'settings_cubit.dart';
import 'shell_part.dart';
import 'session_folder_is_local.dart';
import 'shell_state.dart';
import 'transcript_view_cubit.dart';
import 'ui_mappers.dart' show paletteCatalogOf;

export 'connection_cubit.dart'
    show
        CodeLabStdioTransportFactory,
        CodeLabWebSocketTransportFactory,
        ProviderSetupNotice;
export 'layout_cubit.dart'
    show
        kDockMaxWidth,
        kDockMinWidth,
        kSessionsPaneMaxWidth,
        kSessionsPaneMinWidth;
export 'shell_state.dart';

/// Пять частей рабочего места и их общие пакет изменений и журнал.
///
/// Почему: части зависят друг от друга (сессии — от подключения, проекта и
/// показываемой сессии) и должны создаваться в одном порядке — после
/// `ClientWorkspace`, чтобы рабочее пространство раньше частей подписалось
/// на `sessionChanges` (design D6 change `extract-acp-client-kit`).
///
/// Для чего: одна точка сборки частей для графа cherrypick и для
/// `CodeLabShellCubit`, созданного без графа (`widget_test.dart`).
///
/// Как использовать: [CodeLabShellParts.build]; закрывает части фасад —
/// на этом change он их единственный потребитель (design D10).
/// [initialProfile] — профиль окна до первого старта; с
/// [defaultProfiles] его заменяет профиль по умолчанию (D5, change
/// `add-app-settings-shell`), [eventLogger] получает события старта и
/// перезапуска агента (D17). [clock] — часы задержек ответа сочетанием.
/// Выбор проекта стартует агента: сборка связывает
/// `SettingsCubit.onProjectSelected` с `ConnectionCubit.startAgent` (D13).
/// Монотонные часы для отсчётов безопасности (D14).
///
/// Почему: пороги 150 мс (зажатие Alt и Shift) и 500 мс (свежесть запроса)
/// защищают от случайного ответа; прыжок системного времени вперёд по
/// `DateTime.now` сократил бы их. Здесь «сейчас» = момент создания + `Stopwatch`,
/// поэтому часы не убывают и не зависят от перевода системных часов.
///
/// Как использовать: вызвать один раз на сборку (`CodeLabShellParts.build`) и
/// раздавать одну и ту же функцию — стабильная идентичность не даёт
/// `CodeLabWorkbenchShortcuts` пересоздавать трекер. Для меток журнала и дат
/// на экране не годятся: там нужен `DateTime.now`.
DateTime Function() createMonotonicClock() {
  final epoch = DateTime.now();
  final stopwatch = Stopwatch()..start();
  return () => epoch.add(stopwatch.elapsed);
}

final class CodeLabShellParts {
  CodeLabShellParts._({
    required this.strings,
    required this.changes,
    required this.diagnostics,
    required this.connection,
    required this.sessions,
    required this.activeSession,
    required this.settings,
    required this.layout,
    required this.transcriptView,
    required this.clock,
  });

  factory CodeLabShellParts.build({
    required ConnectionProfile initialProfile,
    required AcpClientApplication application,
    required ClientWorkspace workspace,
    required ProjectFolderPicker projectFolderPicker,
    required RecentProjectsStore recentProjectsStore,
    DirectoryExists? directoryExists,
    LocalPathKindOf? localPathKind,
    DockLayoutStore? dockLayoutStore,
    DefaultProfileResolver? defaultProfiles,
    Logger? logger,
    Logger? eventLogger,
    ProfileSecretSource? tokenSecrets,
    ProviderSetupOffer? providerSetupOffer,
    required UsageCsvSaver usageCsvSaver,
    required AppStrings strings,
    Logger? usageLogger,
    StartupPreferences? startupPreferences,
    Logger? appLogger,
    DateTime Function()? clock,
    bool projectStartHeld = false,
  }) {
    final now = clock ?? createMonotonicClock();
    final changes = ShellChanges();
    final diagnostics = ShellDiagnostics(
      logger: logger,
      payloads: application.protocolPayloads,
    );
    final settings = SettingsCubit(
      changes: changes,
      workspace: workspace,
      diagnostics: diagnostics,
      projectFolderPicker: projectFolderPicker,
      recentProjectsStore: recentProjectsStore,
      directoryExists: directoryExists,
      localPathKind: localPathKind ?? ioLocalPathKind,
      startupPreferences: startupPreferences,
      appLogger: appLogger,
      projectStartHeld: projectStartHeld,
    );
    final activeSession = ActiveSessionCubit(
      changes: changes,
      workspace: workspace,
      diagnostics: diagnostics,
      usageCsvSaver: usageCsvSaver,
      strings: strings,
      usageLogger: usageLogger,
      approvalLogger: appLogger,
      clock: now,
      // Имя CSV — настоящее время стены; монотонные часы нужны только отсчётам.
      wallClock: clock ?? DateTime.now,
    );
    final connection = ConnectionCubit(
      changes: changes,
      initialProfile: initialProfile,
      workspace: workspace,
      diagnostics: diagnostics,
      settings: settings,
      activeSession: activeSession,
      defaultProfiles: defaultProfiles,
      eventLogger: eventLogger,
      tokenSecrets: tokenSecrets,
      providerSetupOffer: providerSetupOffer,
      strings: strings,
    );
    settings.bindProjectStart(connection.startAgent);
    final parts = CodeLabShellParts._(
      clock: now,
      strings: strings,
      changes: changes,
      diagnostics: diagnostics,
      connection: connection,
      sessions: SessionsCubit(
        changes: changes,
        application: application,
        workspace: workspace,
        diagnostics: diagnostics,
        connection: connection,
        settings: settings,
        activeSession: activeSession,
        strings: strings,
        eventLogger: eventLogger,
      ),
      activeSession: activeSession,
      settings: settings,
      layout: LayoutCubit(
        changes: changes,
        dockLayoutStore: dockLayoutStore,
        diagnostics: diagnostics,
      ),
      transcriptView: TranscriptViewCubit(changes: changes),
    );
    connection.onSwitch = () {
      parts.sessions.retireWorkspace();
      parts.transcriptView.retireWorkspace();
    };
    return parts;
  }

  /// Порт языка: фасад читает из него каталог для палитры, а Cubit-ы с
  /// текстом подписаны на него сами (`add-desktop-localization`, D5).
  final AppStrings strings;
  final ShellChanges changes;
  final ShellDiagnostics diagnostics;
  final ConnectionCubit connection;
  final SessionsCubit sessions;
  final ActiveSessionCubit activeSession;
  final SettingsCubit settings;
  final LayoutCubit layout;
  final TranscriptViewCubit transcriptView;

  /// Часы рабочего места: по ним отсчитываются задержка ответа сочетанием
  /// (500 мс) и срок зажатия Alt и Shift (150 мс), D14. Шов тестов: без него
  /// `DateTime.now`, и тест ждал бы реальное время (`testing.md` §20).
  final DateTime Function() clock;

  Future<void> close() async {
    await sessions.close();
    await connection.close();
    await activeSession.close();
    await settings.close();
    await layout.close();
    await transcriptView.close();
  }
}

/// Фасад рабочего места CodeLab над пятью Cubit-ами и `ClientWorkspace`.
///
/// Почему: логика клиента перенесена в `codelab_client_core`, а состояние
/// рабочего места разделено на `ConnectionCubit`, `SessionsCubit`,
/// `ActiveSessionCubit`, `SettingsCubit` и `LayoutCubit` (change
/// `extract-acp-client-kit`, design D10). Виджеты, интеграционные и
/// характеризационные тесты по-прежнему читают [CodeLabShellState]; фасад
/// сохраняет эту поверхность до перевода тестов после этапа 9.
///
/// Для чего: собирает [CodeLabShellState] из частей — одно состояние на
/// каждый пакет изменений частей ([ShellChanges]) — и делегирует им
/// публичные методы; сам пишет в журнал только диагностику kit.
///
/// Как использовать: граф cherrypick (`app_scope.dart`) передаёт
/// [workspace], [secrets] и [parts]; [profile] ему не нужен — начальный
/// профиль уже в [parts]. Без [parts] [profile] обязателен. Без них Cubit строит рабочее
/// пространство и части сам поверх [application] и фабрик транспорта: так
/// его создают тесты `widget_test.dart`. Параметры use case-ов
/// `codelab_client_acp` (`createSessionUseCase`, `sendPromptUseCase` и другие)
/// не используются; они остаются, пока эти тесты создают Cubit напрямую.
final class CodeLabShellCubit extends Cubit<CodeLabShellState> {
  factory CodeLabShellCubit({
    StdioAcpAgentProfile? profile,
    required AcpClientApplication application,
    CreateSession? createSessionUseCase,
    SendPrompt? sendPromptUseCase,
    CancelTurn? cancelTurnUseCase,
    Reconnect? reconnectUseCase,
    RespondToPermission? respondToPermissionUseCase,
    SetSessionConfigOption? setSessionConfigOptionUseCase,
    CodeLabStdioTransportFactory? stdioTransportFactory,
    CodeLabWebSocketTransportFactory? webSocketTransportFactory,
    ClientWorkspace? workspace,
    SecretSource? secrets,
    CodeLabShellParts? parts,
    required ProjectFolderPicker projectFolderPicker,
    required RecentProjectsStore recentProjectsStore,
    DirectoryExists? directoryExists,
    DockLayoutStore? dockLayoutStore,
    Logger? logger,
    ExternalLinkOpener? externalLinkOpener,
    ImageProviderFor? imageProviderFor,
    Logger? eventLogger,
    bool projectFilesBound = false,
    UsageCsvSaver? usageCsvSaver,
    AppStrings? strings,
    void Function()? onShowLogs,
  }) {
    // Без графа токена из окружения нет: ссылки `env:` дают подключение без
    // токена (тесты передают свой источник).
    final secretSource = secrets ?? const ProfileSecretSource({});
    final clientWorkspace =
        workspace ??
        ClientWorkspace(
          backend: AcpClientBackend(application),
          resolvers: [
            ConfigTransportResolver(
              stdio: stdioTransportFactory,
              webSocket: webSocketTransportFactory,
              secrets: secretSource,
            ),
          ],
        );
    return CodeLabShellCubit._(
      workspace: clientWorkspace,
      ownsWorkspace: workspace == null,
      externalLinkOpener:
          externalLinkOpener ?? const UrlLauncherExternalLinkOpener(),
      imageProviderFor: imageProviderFor ?? defaultImageProviderFor,
      eventLogger: eventLogger ?? logger,
      projectFilesBound: projectFilesBound,
      onShowLogs: onShowLogs,
      parts:
          parts ??
          CodeLabShellParts.build(
            initialProfile: stdioConnectionProfileOf(
              profile ??
                  (throw ArgumentError.notNull(
                    'profile (required without parts)',
                  )),
            ),
            application: application,
            workspace: clientWorkspace,
            projectFolderPicker: projectFolderPicker,
            recentProjectsStore: recentProjectsStore,
            directoryExists: directoryExists,
            dockLayoutStore: dockLayoutStore,
            logger: logger,
            // Запасной путь без графа (тесты): настоящий порт открывает
            // диалог только по `Export CSV`, а в обычной сборке порт
            // приходит из `app_scope` через [parts].
            usageCsvSaver: usageCsvSaver ?? const FileSelectorUsageCsvSaver(),
            strings:
                strings ??
                (throw ArgumentError.notNull(
                  'strings (required without parts)',
                )),
          ),
    );
  }

  CodeLabShellCubit._({
    required ClientWorkspace workspace,
    required bool ownsWorkspace,
    required CodeLabShellParts parts,
    required ExternalLinkOpener externalLinkOpener,
    required ImageProviderFor imageProviderFor,
    Logger? eventLogger,
    required bool projectFilesBound,
    void Function()? onShowLogs,
  }) : _workspace = workspace,
       _onShowLogs = onShowLogs,
       _ownsWorkspace = ownsWorkspace,
       _parts = parts,
       _externalLinkOpener = externalLinkOpener,
       _imageProviderFor = imageProviderFor,
       _eventLogger = eventLogger,
       _projectFilesBound = projectFilesBound,
       super(_compose(parts, projectFilesBound, workspace: workspace)) {
    _focusedSessionId = parts.activeSession.state.sessionId;
    _parts.changes.listen(() {
      // Запрос показа ленты разовый (D49 Т7): со сменой сессии в фокусе он
      // гасится, иначе возврат в сессию повторил бы прокрутку. Гашение само
      // сообщает об изменении, поэтому `_focusedSessionId` обновляется до него.
      final focused = _parts.activeSession.state.sessionId;
      if (focused != _focusedSessionId) {
        _focusedSessionId = focused;
        _parts.transcriptView.dropShowRequestOutside(focused);
      }
      emit(
        _compose(
          _parts,
          _projectFilesBound,
          workspace: _workspace,
          linkNote: _linkNote,
        ),
      );
    });
    _diagnosticSubscription = _workspace.diagnostics.listen(
      _handleKitDiagnostic,
    );
  }

  final ClientWorkspace _workspace;

  /// `/logs` в палитре: переключает панель Protocol на вид Log (design.md
  /// change `redesign-protocol-pane`, D8). Состояние панели живёт в
  /// `ProtocolPaneCubit` root scope, а фасад рабочего места его не знает,
  /// поэтому вид переключает колбэк composition root.
  final void Function()? _onShowLogs;

  /// Рабочее пространство создал сам Cubit (без графа cherrypick) — тогда он
  /// и закрывает его в [close].
  final bool _ownsWorkspace;
  final CodeLabShellParts _parts;
  final ExternalLinkOpener _externalLinkOpener;
  final ImageProviderFor _imageProviderFor;

  /// Канал событий `link.open` и `image.show` (D12): только схема, хост и
  /// исход, без пути и query.
  final Logger? _eventLogger;

  /// Часы рабочего места (общие с отсчётом задержек ответа сочетанием, D14).
  DateTime Function() get clock => _parts.clock;

  /// Сессия в фокусе на прошлом изменении: по её смене гасится запрос показа.
  String? _focusedSessionId;

  /// Заметка о неудачном открытии ссылки; живёт в фасаде, а не в частях, потому
  /// что принадлежит только ему. Типизирована: текст собирает presentation по
  /// каталогу (D5, разовое сообщение).
  ShellLinkNote? _linkNote;

  /// Хост привязал порт `ProjectFiles`: без него панель Files не предлагается
  /// ни при каком профиле (design.md change `add-file-preview-and-tree`, D7).
  final bool _projectFilesBound;
  late final StreamSubscription<WorkspaceDiagnostic> _diagnosticSubscription;

  ConnectionCubit get _connection => _parts.connection;
  SessionsCubit get _sessions => _parts.sessions;
  ActiveSessionCubit get _activeSession => _parts.activeSession;
  SettingsCubit get _settings => _parts.settings;
  LayoutCubit get _layout => _parts.layout;

  Future<String?> selectProject(String path) => _settings.selectProject(path);

  /// Системный выбор папки; возвращает принятую папку или `null`.
  Future<String?> browseForProject() => _settings.browseForProject();

  /// Брошенные в окно пути (перетаскивание из ОС): решение принимает
  /// `SettingsCubit` (design.md change `add-empty-project-screen`, D4).
  Future<String?> openDroppedPaths(List<String?> paths) =>
      _settings.openDroppedPaths(paths);

  /// Снимает сообщение об отказе брошенной папки.
  void clearDropRejection() => _settings.clearDropRejection();

  /// «Use» (D18): выбирает [profile] для следующего старта агента. Работающий
  /// агент и профиль по умолчанию не меняются.
  Future<void> useProfile(ConnectionProfile profile) =>
      _connection.use(profile);

  /// «Restart agent» (D22): с подтверждением, если сессии в работе.
  void reportDraft(bool present) => _connection.hasDraft = present;

  Future<void> restartAgent() => _connection.restart();

  /// «Retry» экрана и баннера сбоя (D13, п. 4).
  Future<void> retryStart() => _connection.retryStart();

  /// Ответ на диалог «Restart agent»: перезапустить.
  Future<void> confirmRestart() => _connection.confirmRestart();

  /// Ответ на диалог «Restart agent»: отказаться.
  void cancelRestart() => _connection.cancelRestart();

  /// Однократный запуск мастера из баннера (D26).
  Future<void> runProviderSetup(Future<void> Function() action) =>
      _connection.runProviderSetup(action);

  /// Повторяет старт встроенного агента после записи провайдера из баннера,
  /// если новой попытки с момента сбоя не было (D26).
  Future<void> connectAfterProviderSetup(ProviderSetupNotice notice) =>
      _connection.connectAfterProviderSetup(notice);

  /// Триггер запуска (D19): app зовёт его после первого кадра.
  ///
  /// Первым шагом снимает удержание триггера выбора проекта (D5 change
  /// `add-onboarding-project-step`): папка, выбранная на шаге onboarding, не
  /// стартовала агента под onboarding, и единственный старт делает
  /// [ConnectionCubit.startOnLaunch] ниже. Без удержания вызов — no-op.
  Future<void> startOnLaunch() {
    _settings.releaseProjectStart();
    return _connection.startOnLaunch();
  }

  void resizeSessionsPane(double width) => _layout.resizeSessionsPane(width);

  void resizeDock(double width) => _layout.resizeDock(width);

  void toggleSidebarCollapsed() => _layout.toggleSidebarCollapsed();

  void toggleSidebarOverlay() => _layout.toggleSidebarOverlay();

  void closeSidebarOverlay() => _layout.closeSidebarOverlay();

  void togglePane(ToolPane pane) => _layout.togglePane(pane);

  /// Запоминает ручное раскрытие строки ленты активной сессии
  /// (`CodeLabTranscriptPanel.onExpansionChanged`, design D3 change
  /// `redesign-transcript-rows`); без активной сессии — no-op.
  void setTranscriptRowExpanded(String rowId, bool expanded) {
    final sessionId = _parts.activeSession.state.sessionId;
    if (sessionId == null) {
      return;
    }
    _parts.transcriptView.setExpanded(
      sessionId: sessionId,
      rowId: rowId,
      expanded: expanded,
    );
  }

  /// Открывает ссылку из ответа агента по клику пользователя (D5, DSK-7).
  ///
  /// Политику app проверяет ещё раз: виджет мог ошибиться, а адрес пришёл из
  /// недоверенного текста. Вне политики порт платформы не вызывается. В журнал
  /// (`link.open`) идут схема, хост и исход — путь, query и fragment нет
  /// (`AGENTS.md` §16). Отказ платформы показывает заметку «Couldn't open the
  /// link.», следующий успех её снимает.
  Future<void> openExternalLink(Uri uri) async {
    ExternalLinkOutcome outcome;
    try {
      outcome = isOpenableLink(uri)
          ? await _externalLinkOpener.open(externalLinkTarget(uri))
          : ExternalLinkOutcome.rejectedScheme;
    } on Object {
      // Любой сбой пути (порт, разбор адреса) — «не удалось открыть», а не
      // исключение из обработчика клика. Текст исключения может нести адрес.
      outcome = ExternalLinkOutcome.failed;
    }
    final scheme = uri.scheme;
    _eventLogger?.info(
      'link.open',
      context: {
        'scheme': scheme.length > 32 ? scheme.substring(0, 32) : scheme,
        'host': uri.host.length > 255 ? uri.host.substring(0, 255) : uri.host,
        'outcome': outcome.name,
      },
    );
    if (outcome == ExternalLinkOutcome.failed) {
      _setLinkNote(ShellLinkNote.openFailed);
    } else if (outcome == ExternalLinkOutcome.opened) {
      _setLinkNote(null);
    }
  }

  /// Сбой загрузки показанного изображения (D6, D12): событие `image.load`
  /// с `host` и коротким кодом причины. Адрес, путь, query и текст исключения в
  /// журнал не попадают. Код даёт `ImageRejectedException`, любая другая ошибка
  /// (декодер, чужой поставщик) — `decode`; код вне белого списка — `network`.
  void reportImageFailure(String key, Object error) {
    final marker = key.indexOf('#image:');
    if (marker <= 0) {
      return;
    }
    final uri = Uri.tryParse(key.substring(marker + '#image:'.length));
    if (uri == null || !isLoadableImage(uri)) {
      return;
    }
    final reason = error is ImageRejectedException ? error.code : 'decode';
    const known = {
      'timeout',
      'too_large',
      'dimensions',
      'redirect',
      'network',
      'decode',
    };
    _eventLogger?.info(
      'image.load',
      context: {
        'host': uri.host.length > 255 ? uri.host.substring(0, 255) : uri.host,
        'reason': known.contains(reason) ? reason : 'network',
      },
    );
  }

  /// Поставщик изображения для «Show image» (D6): загрузка с лимитами через
  /// порт, привязанный в графе. Метод устойчив как tear-off: смена ссылки
  /// перестраивала бы картинки в ленте (DSK-3).
  ImageProvider imageFor(Uri uri) => _imageProviderFor(uri);

  /// Закрывает заметку об открытии ссылки.
  void dismissLinkNote() => _setLinkNote(null);

  void _setLinkNote(ShellLinkNote? note) {
    if (_linkNote == note) {
      return;
    }
    _linkNote = note;
    emit(state.copyWith(linkNote: note));
  }

  /// Пользователь нажал «Show image» у изображения с ключом
  /// `<rowId>#image:<url>` (D6): запоминается в `TranscriptViewCubit` для
  /// активной сессии. Ключ проверяется заново — только `https` с хостом;
  /// без активной сессии — no-op. В журнал (`image.show`) идёт только хост.
  void showImage(String key) {
    final sessionId = _parts.activeSession.state.sessionId;
    final marker = key.indexOf('#image:');
    if (sessionId == null || marker <= 0) {
      return;
    }
    final rowId = key.substring(0, marker);
    final url = key.substring(marker + '#image:'.length);
    final uri = Uri.tryParse(url);
    if (uri == null || !isLoadableImage(uri)) {
      return;
    }
    if (_parts.transcriptView.state.isImageShown(sessionId, rowId, url)) {
      return;
    }
    _parts.transcriptView.setImageShown(
      sessionId: sessionId,
      rowId: rowId,
      url: url,
    );
    _eventLogger?.info(
      'image.show',
      context: {
        'host': uri.host.length > 255 ? uri.host.substring(0, 255) : uri.host,
      },
    );
  }

  void openPane(ToolPane pane) => _layout.openPane(pane);

  /// Открывает панель Usage и делает её активной; повторный вызов её не
  /// закрывает (клик по строке статуса и пункт палитры, D6, D11).
  void openUsagePane() => _layout.openPane(ToolPane.usage);

  /// Панель Usage показана или скрыта — сигнал виджета панели; правило
  /// автоматического запроса журнала у `ActiveSessionCubit` (D3).
  void usagePaneShown(bool shown) => _activeSession.usagePaneShown(shown);

  /// `Retry` панели Usage: запрос журнала без `rebuild` (D3).
  Future<void> refreshUsageLedger() => _activeSession.refreshUsageLedger();

  /// `Rebuild from log`: запрос журнала с `rebuild: true` (D3, Q3).
  Future<void> rebuildUsageLedger() =>
      _activeSession.refreshUsageLedger(rebuild: true);

  /// `Export CSV`: сохраняет журнал панели через порт `UsageCsvSaver` (D5).
  Future<UsageCsvSaveResult> exportUsageCsv() =>
      _activeSession.exportUsageCsv();

  /// Выбор строки панели Agents сессии в фокусе (D49 Т8); без сессии — no-op.
  void selectAgent(String agentId) {
    final sessionId = _parts.activeSession.state.sessionId;
    if (sessionId == null) {
      return;
    }
    _parts.transcriptView.selectAgent(sessionId: sessionId, agentId: agentId);
  }

  /// «Show in transcript» панели Agents: раскрывает путь и прокручивает
  /// ленту к строке [agentId] (D49 Т7). Только навигация по уже показанным
  /// данным; строки нет — no-op.
  void showAgentInTranscript(String agentId) {
    final sessionId = _parts.activeSession.state.sessionId;
    final target = state.agents.showTargetOf(agentId);
    if (sessionId == null || target == null) {
      return;
    }
    _parts.transcriptView.requestShow(sessionId: sessionId, target: target);
  }

  /// «Go to approval» панели Agents: прокручивает ленту к блоку одобрения
  /// строки или шага [id]. Решение принимается только в самом блоке
  /// (PERM-4); этот метод ответа не отправляет.
  void goToAgentApproval(String id) =>
      _goToApproval(state.agents.approvalTargetOf(id, state.transcriptRows));

  /// «Go to approval» шага дерева [id] (id элемента ленты): одобрение берётся
  /// только из `pendingApprovals`, строки панели с таким id не ищутся.
  void goToAgentStepApproval(String id) => _goToApproval(
    state.agents.stepApprovalTargetOf(id, state.transcriptRows),
  );

  void _goToApproval(AgentsShowTarget? target) {
    final sessionId = _parts.activeSession.state.sessionId;
    if (sessionId == null || target == null) {
      return;
    }
    _parts.transcriptView.requestShow(sessionId: sessionId, target: target);
  }

  /// Сочетание «Go to approval» (Cmd/Ctrl+Shift+A): прокручивает ленту к
  /// активному одобрению активной сессии и ставит клавиатурный фокус на его
  /// полосу (`fix-approval-focus`, D3, D4). Цель выбирается в момент нажатия
  /// (`goToApprovalTargetOf`); нет цели или открыта палитра команд — ничего
  /// не делает. Ответа на запрос не отправляет: решение принимается только в
  /// самой полосе (PERM-4, AGENTS.md §10).
  void goToApproval() {
    final sessionId = _parts.activeSession.state.sessionId;
    if (sessionId == null || state.isCommandPaletteOpen) {
      return;
    }
    final target = goToApprovalTargetOf(
      connectionStatus: state.connectionStatus,
      view: _workspace.session(SessionId(sessionId))?.current,
      rows: state.transcriptRows,
    );
    if (target == null) {
      return;
    }
    _parts.transcriptView.requestShow(
      sessionId: sessionId,
      target: target,
      focusApproval: true,
    );
  }

  /// Сочетание ответа на активное одобрение (⌘Y, ⌥⌘Y, ⌥⌘Z, ⌥⇧⌘Z; Alt+Shift+Y,
  /// Q, X, W): решение — `approvalShortcutDecisionOf` (D14). Отвечает только
  /// активному, видимому и не только что появившемуся одобрению; иначе —
  /// событие `workbench.approval_shortcut_skipped` и, где решено, показ полосы
  /// без фокуса. [isVisible] — ручка ленты (`CodeLabApprovalVisibility`),
  /// виджет решения не принимает (AGENTS.md §10).
  ///
  /// [visibilityDetail] — диагностика ленты (`CodeLabApprovalVisibility.check`
  /// → `diagnostic`): при `not_visible` уходит в поле `visibility_detail`
  /// события, чтобы видеть причину (геометрия и тип перекрывшего слоя).
  ///
  /// [modifiersHeldFor] — сколько Alt и Shift зажаты вместе к нажатию буквы
  /// (Windows и Linux; смена раскладки не должна отвечать), `null` на macOS.
  void answerApprovalByShortcut(
    CodeLabApprovalOptionKind kind, {
    required bool Function(String sessionId, String approvalId) isVisible,
    required Duration? modifiersHeldFor,
    String Function(String sessionId, String approvalId)? visibilityDetail,
  }) {
    // Палитра и диалог открытия сессии в корне диска закрывают рабочее место:
    // ответ из них не уходит (D14); оба лежат внутри поддерева сочетаний.
    // Молчаливый выход не оставил бы следа в журнале (D9, §16): пишем
    // событие без `request_id` — решение о цели здесь ещё не принималось.
    final sessionId = _parts.activeSession.state.sessionId;
    if (state.isCommandPaletteOpen || state.pendingRootSession != null) {
      _parts.activeSession.logApprovalShortcutSkipped(
        ApprovalShortcutSkipped(
          reason: state.isCommandPaletteOpen
              ? ApprovalShortcutSkipReason.paletteOpen
              : ApprovalShortcutSkipReason.rootDialog,
          sessionId: sessionId,
        ),
      );
      return;
    }
    final decision = approvalShortcutDecisionOf(
      connectionStatus: state.connectionStatus,
      view: sessionId == null
          ? null
          : _workspace.session(SessionId(sessionId))?.current,
      kind: kind,
      isVisible: isVisible,
      activation: _parts.activeSession.activation,
      modifiersHeldFor: modifiersHeldFor,
    );
    switch (decision) {
      case ApprovalShortcutAnswer():
        // Предыдущий ответ ещё в полёте: `respondToApproval` молча вышел бы,
        // а нажатие должно оставить след в журнале.
        if (_parts.activeSession.state.isRespondingToApproval) {
          _parts.activeSession.logApprovalShortcutSkipped(
            ApprovalShortcutSkipped(
              reason: ApprovalShortcutSkipReason.answerInFlight,
              sessionId: decision.sessionId,
              approvalId: decision.approvalId,
            ),
          );
          return;
        }
        unawaited(
          _parts.activeSession.respondToApproval(
            approvalId: decision.approvalId,
            sessionId: SessionId(decision.sessionId),
            optionId: decision.optionId.value,
            source: ApprovalAnswerSource.shortcut,
          ),
        );
      case ApprovalShortcutSkipped():
        _parts.activeSession.logApprovalShortcutSkipped(
          decision,
          visibilityDetail:
              decision.reason == ApprovalShortcutSkipReason.notVisible &&
                  decision.approvalId != null
              ? visibilityDetail?.call(
                  decision.sessionId!,
                  decision.approvalId!.value,
                )
              : null,
        );
        // Полоса, которую пользователь увидит только сейчас, получает свои
        // 500 мс от показа, а не от активации (D14, п. 2).
        if (decision.reason == ApprovalShortcutSkipReason.notVisible &&
            decision.approvalId != null) {
          _parts.activeSession.activation.restart(decision.approvalId!);
        }
        if (decision.show && sessionId != null) {
          final target = goToApprovalTargetOf(
            connectionStatus: state.connectionStatus,
            view: _workspace.session(SessionId(sessionId))?.current,
            rows: state.transcriptRows,
          );
          if (target != null) {
            _parts.transcriptView.requestShow(
              sessionId: sessionId,
              target: target,
            );
          }
        }
    }
  }

  /// Лента закончила показ запроса [serial]: запрос разовый и гасится.
  void finishTranscriptShow(int serial) =>
      _parts.transcriptView.finishShowRequest(serial);

  void selectPane(ToolPane pane) => _layout.selectPane(pane);

  void closePane(ToolPane pane) => _layout.closePane(pane);

  void dismissDockOverlay() => _layout.dismissDockOverlay();

  Future<void> createSession() => _sessions.createSession();

  Future<void> loadMoreSessions() => _sessions.loadMoreSessions();

  void selectSession(String sessionId) => _sessions.selectSession(sessionId);

  /// Действия меню строки сессии (change `add-session-management-actions`,
  /// D14): по `sessionId`, без загрузки сессии и без смены активной. Решение
  /// «можно ли» хост не принимает — признаки строки даёт ядро клиента;
  /// подтверждение удаления — дело диалога.
  Future<void> setSessionPinned(String sessionId, bool pinned) =>
      _sessions.setSessionPinned(sessionId, pinned);

  Future<void> setSessionArchived(String sessionId, bool archived) =>
      _sessions.setSessionArchived(sessionId, archived);

  Future<SessionActionOutcome> renameSession(String sessionId, String title) =>
      _sessions.renameSession(sessionId, title);

  Future<SessionActionOutcome> deleteSession(String sessionId) =>
      _sessions.deleteSession(sessionId);

  /// Пользователь подтвердил открытие сессии в корне диска (D24).
  void confirmRootSession() => _sessions.confirmRootSession();

  /// Пользователь отказался открывать сессию в корне диска (D24).
  void cancelRootSession() => _sessions.cancelRootSession();

  /// Активирует сессию, только если она открыта в этом запуске (есть
  /// `SessionHandle`); `false` — сессии нет, активная не меняется.
  ///
  /// Для чего: возврат из настроек (`NavigationCubit.back`, design.md change
  /// `add-app-settings-shell`, D2) не должен выбирать закрытую или ещё не
  /// загруженную сессию.
  bool selectSessionIfOpen(String sessionId) {
    if (_workspace.session(SessionId(sessionId)) == null) {
      return false;
    }
    selectSession(sessionId);
    return true;
  }

  /// Сессии с ожидающим запросом разрешения в порядке списка kit.
  ///
  /// Почему здесь: признак берётся из `SessionView.pendingApprovals` — тех
  /// самых одобрений, что рисует лента, — а не из отдельного источника
  /// (design.md change `add-app-settings-shell`, D2, «Ожидающее одобрение»).
  /// Для чего: InfoBar экрана настроек. Значение читается при каждом
  /// состоянии фасада; подписки на сессии оно не заводит.
  List<String> get sessionIdsWithPendingApproval {
    // После потери соединения запрос остаётся в `SessionView`, но отвечать на
    // него уже некому: InfoBar не должен звать к мёртвому запросу (spec
    // app-settings «Ожидающее одобрение видно из настроек»).
    if (_connection.state.connectionStatus !=
        CodeLabConnectionStatus.connected) {
      return const [];
    }
    return [
      for (final summary in _workspace.current.sessions)
        // `detached`: сессию не загрузили после reconnect, её запрос — от
        // прежнего соединения, отвечать на него некому.
        if (summary.status != SessionStatusView.detached &&
            (_workspace
                    .session(summary.id)
                    ?.current
                    .pendingApprovals
                    .isNotEmpty ??
                false))
          summary.id.value,
    ];
  }

  /// Сессия, к которой ведёт «Back to session»: активная, если у неё есть
  /// запрос, иначе первая в порядке сайдбара; `null` — запросов нет.
  String? get sessionIdForPendingApproval {
    final ids = sessionIdsWithPendingApproval;
    if (ids.isEmpty) {
      return null;
    }
    final active = _workspace.current.activeSessionId?.value;
    return ids.contains(active) ? active : ids.first;
  }

  Future<void> submitPrompt(String prompt) =>
      _activeSession.submitPrompt(prompt);

  void editQueuedPrompt(String id) => _activeSession.editQueuedPrompt(id);

  void deleteQueuedPrompt(String id) => _activeSession.deleteQueuedPrompt(id);

  Future<void> sendQueuedPromptNow(String id) =>
      _activeSession.sendQueuedPromptNow(id);

  void clearQueuedPrompts() => _activeSession.clearQueuedPrompts();

  Future<void> cancelTurn() => _activeSession.cancelTurn();

  /// Ответ на конкретное одобрение — см.
  /// [ActiveSessionCubit.respondToApproval] (PERM-003).
  Future<void> respondToApproval({
    required ApprovalRequestId approvalId,
    required SessionId sessionId,
    required String optionId,
  }) => _activeSession.respondToApproval(
    approvalId: approvalId,
    sessionId: sessionId,
    optionId: optionId,
  );

  Future<void> setSessionConfigOption(String configId, String value) =>
      _activeSession.setSessionConfigOption(configId, value);

  void openCommandPalette() => _layout.openCommandPalette();

  void closeCommandPalette() => _layout.closeCommandPalette();

  /// Выполняет выбранную команду палитры одинаково для любого способа её
  /// открыть (`Ctrl/Cmd+K` или `/` в композере, wire-command-palette/
  /// design.md).
  ///
  /// Недоступные команды клиента (`/plan`, `/permissions`, `/compact`)
  /// оставляют палитру открытой и ничего не делают — пользователю не
  /// сообщается о действии, которого не было. Команды агента здесь только
  /// закрывают палитру: протокольного метода у них нет, текст в композер
  /// вставляет [insertAgentCommand].
  void selectCommand(CodeLabCommandAction action) {
    if (!action.isAvailable) {
      return;
    }

    switch (action.id) {
      case 'new':
        unawaited(createSession());
      case 'reconnect':
        // Тот же единственный перезапуск с подтверждением D22 (Q24).
        unawaited(restartAgent());
      case 'logs':
        // Протокол и журнал — панель Protocol дока (change
        // `redesign-workbench-shell`, D5); `/logs` открывает вид Log
        // (`redesign-protocol-pane`, D8).
        _onShowLogs?.call();
        _layout.openPane(ToolPane.protocol);
      case 'agents':
        // Пункт «Agents» палитры: открывает панель, пока у сессии есть
        // субагенты (D49 Т11).
        if (state.agentsAvailable) {
          _layout.openPane(ToolPane.agents);
        }
      case 'usage-pane':
        // Пункт «Usage» палитры: открывает панель, пока она доступна (D11).
        if (state.usageAvailable) {
          openUsagePane();
        }
      case 'files':
        // Пункт «Files» палитры: тот же переключатель, что у app bar и
        // Cmd/Ctrl+Shift+E (design.md change `add-file-preview-and-tree`, D7).
        if (state.projectFilesAvailable) {
          _layout.togglePane(ToolPane.files);
        }
      default:
        break;
    }

    closeCommandPalette();
  }

  /// Выбор команды агента: `AvailableCommand` в ACP не вызывается, поэтому в
  /// композер вставляется `/{name} ` — пользователь дописывает и отправляет
  /// обычный промпт.
  void insertAgentCommand(CodeLabCommandAction action) {
    _activeSession.setComposerDraft('${action.slashCommand} ');
    closeCommandPalette();
  }

  void dismissPlan() => _activeSession.dismissPlan();

  @override
  Future<void> close() async {
    _parts.changes.listen(null);
    await _diagnosticSubscription.cancel();
    await _parts.close();
    if (_ownsWorkspace) {
      await _workspace.dispose();
    }
    return super.close();
  }

  /// Диагностика событий kit — та же запись в структурный журнал, что
  /// раньше делал сам Cubit (design D9).
  void _handleKitDiagnostic(WorkspaceDiagnostic diagnostic) =>
      _parts.diagnostics.record(
        diagnostic.message,
        severity: diagnostic.severity,
        source: diagnostic.source,
      );

  static CodeLabShellState _compose(
    CodeLabShellParts parts,
    bool projectFilesBound, {
    required ClientWorkspace workspace,
    ShellLinkNote? linkNote,
  }) {
    final connection = parts.connection.state;
    final sessions = parts.sessions.state;
    final active = parts.activeSession.state;
    final settings = parts.settings.state;
    final layout = parts.layout.state;
    final transcriptView = parts.transcriptView.state;
    final projectFilesAvailable =
        projectFilesBound && sessionFolderIsLocal(connection.shownProfile);
    return CodeLabShellState(
      isRemote: connection.shownProfile.isRemote,
      workspaceRevision: parts.connection.workspaceRevision,
      connectionStatus: connection.connectionStatus,
      transportLabel: connection.transportLabel,
      transportKind: switch (connection.shownProfile) {
        StdioProfile() => ProfileTransportKind.stdio,
        WebSocketProfile() => ProfileTransportKind.webSocket,
        EmbeddedProfile() => ProfileTransportKind.embedded,
      },
      profileLabel: connection.selectedProfileLabel,
      connectionDetail: connection.selectedConnectionDetail,
      connectionMessage: connection.connectionMessage,
      providerSetupNotice: connection.providerSetupNotice,
      connectionRepeat: connection.failureRepeat,
      pendingRestart: connection.pendingRestart,
      currentSessionLabel: sessions.currentSessionLabel,
      currentSessionDetail: sessions.currentSessionDetail,
      sessions: sessions.sessions,
      activeSessionId: sessions.activeSessionId,
      transcriptRows: active.transcriptRows,
      transcriptExpansion: transcriptView.overridesFor(active.sessionId),
      shownImages: transcriptView.shownImagesFor(active.sessionId),
      linkNote: linkNote,
      turnState: active.turnState,
      viewMode: CodeLabViewMode.normal,
      isPromptEnabled: true,
      isPromptSubmitting: active.isPromptSubmitting,
      canCancel: active.canCancel,
      isRespondingToApproval: active.isRespondingToApproval,
      isCommandPaletteOpen: layout.isCommandPaletteOpen,
      sidebarCollapsed: layout.sidebarCollapsed,
      sidebarOverlayOpen: layout.sidebarOverlayOpen,
      openPanes: layout.openPanes,
      activePane: layout.activePane,
      dockOverlayOpen: layout.dockOverlayOpen,
      projectFilesAvailable: projectFilesAvailable,
      agents: active.agents,
      selectedAgentId: switch (transcriptView.selectedAgentFor(
        active.sessionId,
      )) {
        final id? when active.agents.rowOf(id) != null => id,
        _ => null,
      },
      transcriptShowRequest: switch (transcriptView.showRequestFor(
        active.sessionId,
      )) {
        final request? => CodeLabTranscriptShowRequest(
          rowId: request.rowId,
          targetId: request.targetId,
          serial: request.serial,
          focusApproval: request.focusApproval,
          sessionId: request.sessionId,
          approvalId: request.approvalId,
        ),
        null => null,
      },
      sessionMode: active.sessionMode,
      statusBar: active.statusBar,
      usage: active.usage,
      agentCommands: active.agentCommands,
      // Каталог на языке порта: язык меняет состояние Cubit-ов с текстом, и
      // этот пересчёт идёт следом за ними (D4, R1). Для локального агента
      // пункт `reconnect` называется «Restart agent» (Q24).
      commandCatalog: paletteCatalogOf(
        active.agentCommandViews,
        l10n: parts.strings.current,
        filesAvailable: projectFilesAvailable,
        agentsAvailable: !active.agents.isEmpty,
        usageAvailable: active.usage.available,
        localRestart: connection.profile is! WebSocketProfile,
      ),
      composerDraft: active.composerDraft,
      composerDraftRevision: active.composerDraftRevision,
      configOptions: active.configOptions,
      isRespondingToConfigOption: active.isRespondingToConfigOption,
      sessionsPaneWidth: layout.sessionsPaneWidth,
      dockWidth: layout.dockWidth,
      selectedProjectPath:
          connection.shownProfile.remoteCwd?.value ??
          settings.selectedProjectPath,
      dropRejection: settings.dropRejection,
      recentProjects: settings.recentProjects,
      hasMoreSessions: sessions.hasMoreSessions,
      pendingRootSession: sessions.pendingRootSession,
      sessionFolders: {
        for (final summary in workspace.current.sessions)
          summary.id.value: summary.cwd,
      },
      currentPlan: active.currentPlan,
      queuedPrompts: active.queuedPrompts,
    );
  }
}
