import 'dart:async';

import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';

import '../backend/agent_backend.dart';
import '../background/background_events.dart';
import '../background/background_outputs.dart';
import '../connection/connection_profile.dart';
import '../connection/connection_view.dart';
import '../connection/transport_resolver.dart';
import '../diagnostics/diagnostics.dart';
import '../operations/session_operations.dart';
import '../organization/archive_resolution.dart';
import '../organization/session_organization.dart';
import '../protocol/protocol_frame_log.dart';
import '../queue/prompt_queue.dart';
import '../restore/workspace_restorer.dart';
import '../restore/workspace_snapshot.dart';
import '../session/session_views.dart';
import '../session/subagent_rows.dart';
import '../transcript/transcript_item.dart';
import '../transcript/transcript_projector.dart';
import '../usage/usage_decoder.dart';
import '../usage/usage_fold.dart';
import '../usage/usage_ledger_decoder.dart';
import '../usage/usage_ledger_models.dart';
import '../usage/usage_models.dart';
import 'client_workspace_exception.dart';
import 'workspace_state.dart';
import 'workspace_target.dart';

/// Рабочее пространство клиента ACP: одно соединение с агентом и его сессии.
///
/// Почему: подключение, переподключение и сессии раньше жили в Flutter-Cubit
/// app, и CLI не мог их переиспользовать (`09-10`, этап 5). Kit держит эту
/// логику на чистом Dart, а хосты только отображают [WorkspaceState].
///
/// Для чего: владелец состояния соединения и списка сессий; публикует
/// [state] при каждом изменении и выдаёт [SessionHandle] для работы с
/// сессией.
///
/// Как использовать: composition root создаёт `ClientWorkspace(backend:
/// AcpClientBackend(application), resolvers: [...])`; затем [connect] →
/// [newSession] / [activate]; [dispose] при закрытии хоста. Ошибки
/// транспорта и агента уходят вызывающему исключениями `codelab_client_acp`
/// после публикации `ConnectionFailed`; отказы самого kit —
/// [ClientWorkspaceException].
abstract interface class ClientWorkspace {
  /// [snapshots] включает восстановление после перезапуска хоста
  /// ([restoreProject], design D6 change `add-session-list-and-reload`).
  factory ClientWorkspace({
    required AgentBackend backend,
    required List<TransportResolver> resolvers,
    WorkspaceSnapshotStore? snapshots,

    /// Хранилище организации сессий (закрепление, `archivedLocal`; change
    /// `add-session-management-actions`, D4). Без него организация живёт
    /// только в памяти запуска.
    SessionOrganizationStore? organization,

    /// Выбор провайдера session-операций по профилю (D12). По умолчанию —
    /// ACP-провайдер для любого профиля: embedded, stdio и ws идут одним
    /// путём поверх соединения.
    SessionOperationsResolver? sessionOperations,

    /// Часы kit для времени работающих строк панели Agents (D49 Т3); по
    /// умолчанию `DateTime.now`, тесты передают поддельные.
    DateTime Function()? clock,

    /// Журнал kit (D14, D21 Т5): `usage.stale`, `usage.decode_failed` и отброс
    /// снимка неизвестной сессии. По умолчанию — `StructuredLogLogger`, как у
    /// `AcpClientApplication`; секретов, сумм и текста уведомлений в записях
    /// нет.
    Logger? logger,

    /// Окно публикации вывода фоновых задач (D17, Q22): по умолчанию то же,
    /// что окно STO (`AcpClientApplication.defaultTerminalOutputInterval`).
    Duration? backgroundOutputInterval,
  }) = DefaultClientWorkspace;

  WorkspaceState get current;

  /// Изменения [current]; доставляются синхронно, чтобы хост видел переход
  /// соединения сразу после события транспорта.
  Stream<WorkspaceState> get state;

  /// Подключается к агенту [profile]; [projectDirectory] — папка проекта,
  /// `cwd` новых сессий и, если профиль просит, процесса агента (корень
  /// процесса [WorkspaceState.agentDirectory] тоже становится ею — путь CLI,
  /// design D15 change `require-project-folder`). Агенту со
  /// `sessionCapabilities.list` после `initialize` отправляется первый
  /// `session/list` проекта — `Future` завершается после него; сбой списка
  /// — диагностика, а не ошибка подключения (design D3 change
  /// `add-session-list-and-reload`).
  ///
  /// При смене назначения с участием удалённого профиля хост до вызова
  /// подтверждает закрытие текущих вкладок и потерю очередей (D4).
  /// В пределах [WorkspaceTarget.sameWorkspaceAs] открытые сессии, как
  /// после [reconnect], загружаются заново через
  /// `session/load` или становятся [SessionStatusView.detached].
  ///
  /// Повторный [connect] или [reconnect], пока прежний ещё идёт (например,
  /// долгий `open` встроенного агента), вытесняет прежнюю попытку: её
  /// `Future` завершается **без ошибки и без изменения состояния**, а итог
  /// читается из [state] / [current] (AGENTS.md §9).
  Future<void> connect(
    ConnectionProfile profile, {
    required String projectDirectory,
  });

  /// Агент профиля окна по требованию хоста: триггеры D13 (выбор проекта,
  /// «New session», фокус на `notLoaded` / `detached`, «Retry») вызывают её
  /// одинаково (design D15 change `require-project-folder`).
  ///
  /// Почему: хост не подключает агента кнопкой, а стартует его сам, и
  /// параллельные триггеры не должны открывать второй транспорт.
  ///
  /// Для чего и как:
  /// * [profile] — профиль старта, иначе профиль текущего или последнего
  ///   соединения; без профиля — [ClientWorkspaceException], резолверы не
  ///   вызываются.
  /// * Для удалённого назначения [directory] обязана совпасть с папкой
  ///   профиля. Смена назначения с участием удалённого профиля начинает
  ///   новую попытку через [connect]. Далее — правила для одной цели.
  /// * `Connected` — no-op, без запросов к агенту.
  /// * Идёт попытка (`Connecting`, `Reconnecting`) — возвращается её
  ///   `Future` (single-flight, `concurrency.md` §29–§30); корень процесса
  ///   задаёт первый триггер, [directory] повторного вызова не важна. Если
  ///   попытку вытеснил явный [connect] / [reconnect], `Future` завершается
  ///   без ошибки (Q25).
  /// * Иначе (`Disconnected`, `ConnectionFailed`, `ConnectionLost`) —
  ///   новая попытка как у [connect]: [directory] становится
  ///   [WorkspaceState.agentDirectory] и отдаётся резолверу, а
  ///   [WorkspaceState.projectDirectory] (выбранный проект, снимок) не
  ///   меняется. Открытые сессии загружаются заново.
  /// * Без `projectDirectory` `session/list` не запрашивается: ACP без `cwd`
  ///   вернул бы сессии всех папок.
  ///
  /// Сам kit попытки не повторяет: после сбоя новую попытку начинает только
  /// действие пользователя (D13).
  Future<void> ensureAgent(String directory, {ConnectionProfile? profile});

  /// Одна попытка переподключения, без повторов (design D4).
  ///
  /// После неё открытые сессии загружаются заново через `session/load`,
  /// начиная с активной; агент без `loadSession` или ошибка загрузки —
  /// сессия [SessionStatusView.detached] с уведомлением в транскрипте. Пока
  /// идёт переподключение, сессии не отправляют промпты и не сливают
  /// очередь. Затем список сессий запрашивается заново, как после [connect]
  /// (design D5 change `add-session-list-and-reload`).
  ///
  /// [profile] заменяет текущий, если передан: хост мог изменить форму
  /// подключения после [connect]. Папки (design D15 change
  /// `require-project-folder`):
  /// * [projectDirectory] задаёт обе — проект и корень процесса (путь CLI);
  /// * [agentDirectory] задаёт только корень процесса и не меняет проект и
  ///   список («Restart agent» с корнем из папки сессии);
  /// * без обоих корень — прежний `agentDirectory`, а без него —
  ///   `projectDirectory`.
  Future<void> reconnect({
    ConnectionProfile? profile,
    String? projectDirectory,
    String? agentDirectory,
  });

  /// Создаёт сессию в [cwd] (по умолчанию — папка проекта).
  ///
  /// [activate] ложно — сессия попадает в список и снимок, но
  /// `WorkspaceState.activeSessionId` не меняется: по нему работают Files и
  /// терминал, и сессия устаревшего намерения не должна переключать их
  /// мимо фокуса чата (D15, D17). По умолчанию сессия становится активной.
  Future<SessionHandle> newSession({String? cwd, bool activate = true});

  SessionHandle? session(SessionId id);

  /// Закрепляет или открепляет сессию [id] на этом клиенте: работает по
  /// `sessionId` без загрузки сессии и без смены активной (D14). Состояние
  /// ведёт и персистит ядро клиента (`SessionOrganizationStore`), хост только
  /// вызывает метод и читает `isPinned` из [WorkspaceState.sessions] и
  /// `SessionView`. Закрепление сохраняет снимок `{title, cwd, updatedAt}`,
  /// по которому закреплённая, но не подгруженная сессия показывается строкой
  /// [SessionStatusView.notLoaded] (D7).
  ///
  /// Без соединения (нет идентичности агента) или для неизвестной сессии —
  /// [ClientWorkspaceException]. Сбой записи — диагностика, а не исключение:
  /// состояние в памяти уже применено.
  Future<void> setSessionPinned(SessionId id, bool pinned);

  /// Провайдер агент-сторонних операций над сессией (list/load/rename/
  /// archive/delete) и набор возможностей текущего соединения (design.md
  /// change `add-session-management-actions`, D12). Хост по
  /// `capabilities` решает, предлагать ли пункт для не загруженной строки,
  /// у которой нет `SessionView`; набор пересчитывается на каждом поколении
  /// соединения, поэтому его читают заново, а не хранят.
  SessionOperationsProvider get sessionOperations;

  /// Переименовывает сессию [id] по `sessionId` БЕЗ загрузки и без смены
  /// активной (D14): `_codelab/session/rename` с `cwd` сессии.
  ///
  /// Заголовок открытой сессии обновляется из `session_info_update` агента;
  /// для не открытой живого события нет, поэтому по ответу kit
  /// подменяет заголовок в строке `session/list` (тот же единственный
  /// источник; второго не заводится), а следующий `session/list` его
  /// согласует. Пустой заголовок, неизвестная сессия и агент без
  /// `sessionActions` — [ClientWorkspaceException] без обращения к агенту;
  /// ошибка агента — `SessionActionException`.
  Future<void> renameSession(SessionId id, String title);

  /// Архивирует или возвращает из архива сессию [id] без загрузки (D4, D14).
  ///
  /// При подтверждённом `sessionActions` — `_codelab/session/archive`, и
  /// `isArchived` берётся из признака агента; без расширения запрос не
  /// отправляется, а в `SessionOrganizationStore` ставится client-local
  /// `archivedLocal` (деградация, нужен профиль подключения). Активную сессию
  /// метод не меняет: стартовый экран при архиве активной — дело хоста.
  Future<void> archiveSession(SessionId id, bool archived);

  /// Удаляет сессию [id] по `sessionId` без загрузки (D2, D14):
  /// `_codelab/session/delete` с `cwd` сессии.
  ///
  /// При успехе сессия уходит из списка и состояния, её запись очищается из
  /// `SessionOrganizationStore`, активная становится «нет активной», а её id
  /// попадает в tombstone поколения: поздний `session_info_update` и страница
  /// `session/list` её не воскрешают (§9). Занятая сессия —
  /// `SessionActionException` с `isBusy`; список не меняется.
  Future<void> deleteSession(SessionId id);

  /// Открывает сессию агента [id] через `session/load`: транскрипт строится
  /// из реплея с нуля, строка списка из [SessionStatusView.notLoaded]
  /// становится открытой. Сессию не активирует — это решает хост.
  ///
  /// Для [SessionStatusView.detached]-сессии успешная загрузка снимает
  /// `detached`: она снова принимает промпты и сливает очередь (D16 change
  /// `require-project-folder`); ошибка оставляет её `detached` с прежним
  /// уведомлением.
  ///
  /// Повторный вызов для той же сессии, пока загрузка в полёте, возвращает
  /// тот же `Future`. Без соединения или без `loadSession` у агента —
  /// [ClientWorkspaceException] без запроса к агенту; ошибка агента —
  /// диагностика и исключение вызывающему, строка остаётся `notLoaded`
  /// (design D4 change `add-session-list-and-reload`).
  Future<SessionHandle> loadSession(SessionId id, {required String cwd});

  /// Запрашивает следующую страницу `session/list`, если
  /// `WorkspaceState.hasMoreSessions`; повторный вызов, пока запрос в
  /// полёте, — no-op. Ошибка — диагностика, список остаётся прежним
  /// (design D3).
  Future<void> loadMoreSessions();

  /// Делает сессию [id] активной; неизвестный id игнорируется.
  void activate(SessionId id);

  /// Шаг 1 восстановления: читает снимок прошлого запуска и возвращает его
  /// проект — хост выбирает его до подключения. Вызывается один раз при
  /// старте хоста; до завершения чтения снимок не пишется, а изменения,
  /// пришедшие во время чтения, записываются после него. Повторный вызов
  /// возвращает результат того же чтения. Без хранилища снимка или
  /// без снимка — `null`; битый снимок — диагностика, снимок удаляется.
  ///
  /// Остальное восстановление идёт само при первом успешном [connect] в
  /// запуске: сессии снимка — в список, активная — через `session/load`;
  /// агент без `loadSession` или ошибка загрузки — новая сессия с
  /// уведомлением `NoticeKind.reconnected` (design D6).
  Future<String?> restoreProject();

  /// Старт без восстановления (D9 change `add-app-general-page`): альтернатива
  /// [restoreProject], когда хост не хочет открывать проект прошлого запуска.
  ///
  /// Снимок не читается, проект не выбирается, первое подключение не
  /// добавляет сессии снимка и не шлёт `session/load`. Запись снимка при этом
  /// разрешена: первая запись заменяет снимок прошлого запуска текущим.
  ///
  /// Хост вызывает при старте ровно один из двух методов; повторный вызов,
  /// вызов после [restoreProject] и [restoreProject] после него — пустая
  /// операция (последний возвращает `null`). Без хранилища снимка — пусто.
  void startWithoutRestore();

  /// Выбирает папку проекта: `WorkspaceState.projectDirectory` и снимок.
  ///
  /// При `Connected` и другой папке сбрасывает список и курсор и запрашивает
  /// первую страницу `session/list` нового проекта (агенту с
  /// `sessionCapabilities.list`); запрос прежнего проекта, пришедший позже,
  /// список не меняет (D15). Агента выбор проекта не трогает: стартует его
  /// хост через [ensureAgent].
  void selectProject(String path);

  /// Дожидается записи снимка, начатой до вызова; если снимок ещё читается —
  /// и записи, которую начнёт конец чтения, но чтение ждёт не дольше 2 с
  /// (зависшее хранилище не держит закрытие). Без хранилища — сразу.
  Future<void> flushSnapshot();

  /// Запрашивает журнал usage сессии [id] (`_codelab/session/usage/ledger`,
  /// change `add-usage-ledger`, D10) и ведёт `SessionView.usageLedger`.
  ///
  /// Без объявленного `usageLedger` запрос не уходит, состояние остаётся
  /// `unavailable`. На сессию — не больше одного запроса в полёте; вызовы
  /// во время полёта сливаются в один следующий, `rebuild` побеждает. Ответ
  /// применяется, только если не сменились поколение соединения и поколение
  /// загрузки сессии. Ошибки агента не бросаются: они — состояние `failed`.
  Future<void> refreshUsageLedger(SessionId id, {bool rebuild = false});

  /// Останавливает фоновую задачу вызова [toolCallId] сессии [sessionId] по
  /// просьбе пользователя: `_codelab/background/kill` с `jobId` из метки
  /// вызова (change `stream-background-job-output`, D13, D14).
  ///
  /// Почему здесь, а не только на [SessionHandle]: хосту достаточно
  /// `ToolCallView.canStopBackground` и пары id строки вызова; `jobId` UI не
  /// знает. Запрос уходит только при `canStopBackground == true`; для
  /// неизвестной сессии или вызова, которому остановка недоступна, —
  /// [ClientWorkspaceException] без запроса. Ошибка агента —
  /// `BackgroundKillException` (диагностика пишется).
  Future<void> stopBackgroundJob(SessionId sessionId, ToolCallId toolCallId);

  /// Исходы ходов всех сессий — и отправленных хостом, и ушедших из
  /// очереди сами; доставляются синхронно.
  Stream<PromptOutcome> get promptOutcomes;

  /// Диагностика событий, которыми владеет kit: исходы ходов, отмена,
  /// ответы на одобрения, опции, неожиданная потеря соединения. Уже без
  /// секретов; доставляется синхронно, после публикации состояния.
  Stream<WorkspaceDiagnostic> get diagnostics;

  /// Буфер кадров ACP соединения: создаётся вместе с рабочим пространством и
  /// закрывается в [dispose]. Кадры не входят в [WorkspaceState] (design.md
  /// change `redesign-protocol-pane`, D5).
  ProtocolFrameLog get protocolFrames;

  /// Отписывается от бэкенда и закрывает потоки; бэкенд закрывает его
  /// владелец.
  Future<void> dispose();
}

/// Сессия рабочего пространства.
///
/// Почему: хосту нужен объект сессии, а не id и выборка из общего списка.
///
/// Для чего: текущее [SessionView] и его изменения, отправка промптов с
/// очередью, отмена хода, ответы на одобрения и опции конфигурации.
/// [current] обновляется синхронно с изменением сессии в ядре клиента, до
/// остальных подписчиков `sessionChanges`, подписанных позже рабочего
/// пространства (design D6).
///
/// Как использовать: [send] — свободная сессия отправляет `session/prompt`
/// сразу, занятая (`SessionView.status` — `running` или `cancelling`) ставит
/// промпт в [queue]. Future [send] завершается после конца хода и слива
/// очереди сессии, которую этот ход освободил, — как прежний
/// `CodeLabShellCubit.submitPrompt`.
abstract interface class SessionHandle {
  SessionId get id;

  String get cwd;

  SessionView get current;

  Stream<SessionView> get view;

  PromptQueue get queue;

  Future<PromptOutcome> send(String text);

  /// Отправляет `session/cancel`; ход остаётся `cancelling`, пока агент не
  /// ответит на его `session/prompt` (fix-prompt-cancel-tool-calls/design.md,
  /// D2). Ошибки — исключения `codelab_client_acp`.
  Future<PromptTurn> cancel();

  /// Повторяет последний сорвавшийся ход: его `prompt` уходит новым
  /// `session/prompt`, прежние ходы не меняются (design D4 change
  /// `add-connection-and-error-states`). Исход публикуется в
  /// `ClientWorkspace.promptOutcomes`, как у [send]. При ложном
  /// `SessionView.canRetry` — [ClientWorkspaceException] без запроса.
  Future<PromptOutcome> retry();

  /// Отвечает на одобрение [approval] этой сессии вариантом [option]
  /// (отказ — тоже вариант: в ACP нет отдельного «отклонить»). Одобрение
  /// другой сессии отклоняет ядро клиента (PERM-003,
  /// `docs/architecture/permissions.md`).
  Future<ApprovalRequest> respond(
    ApprovalRequestId approval,
    PermissionOptionId option,
  );

  /// Отправляет `session/set_config_option`; пока запрос в полёте,
  /// `SessionView.configOptionInFlight` — [configId], а повторный вызов —
  /// no-op. Показываемое значение приходит из ответа агента, а не
  /// выставляется заранее. Ошибка — диагностика и исключение вызывающему.
  Future<void> setConfigOption(String configId, String valueId);

  /// Останавливает фоновую задачу вызова [toolCallId] по просьбе
  /// пользователя: `_codelab/background/kill` (change
  /// `stream-background-job-output`, D13, D14).
  ///
  /// Только при `ToolCallView.canStopBackground` вызова; иначе
  /// [ClientWorkspaceException] без запроса. Результат на представление не
  /// влияет напрямую: завершение показывает `_codelab/background/exit`.
  /// Ошибка агента — `BackgroundKillException` (диагностика пишется).
  Future<void> stopBackgroundJob(ToolCallId toolCallId);
}

/// Реализация [ClientWorkspace] по умолчанию.
final class DefaultClientWorkspace implements ClientWorkspace {
  DefaultClientWorkspace({
    required AgentBackend backend,
    required List<TransportResolver> resolvers,
    WorkspaceSnapshotStore? snapshots,
    SessionOrganizationStore? organization,
    SessionOperationsResolver? sessionOperations,
    DateTime Function()? clock,
    Logger? logger,
    Duration? backgroundOutputInterval,
  }) : clock = clock ?? DateTime.now,
       _backgroundOutputInterval =
           backgroundOutputInterval ??
           AcpClientApplication.defaultTerminalOutputInterval,
       _localOrganization = organization,
       _snapshots = snapshots,
       _operationsResolver =
           sessionOperations ?? const AcpSessionOperationsResolver(),
       _backend = backend,
       _resolvers = List.unmodifiable(resolvers),
       _logger = (logger ?? StructuredLogLogger('codelab_client_core')).bind({
         logComponentKey: clientComponent,
       }) {
    if (snapshots != null) {
      _restorer = WorkspaceRestorer(snapshots, _RestoreHostAdapter(this));
    }
    _connectionSubscription = backend.connectionStates.listen(
      _handleConnectionState,
    );
    _sessionSubscription = backend.sessionChanges.listen(_handleSession);
    _usageSubscription = backend.usageNotifications.listen(_handleUsage);
    _backgroundSubscription = backend.backgroundNotifications.listen(
      _handleBackground,
    );
    protocolFrames = ProtocolFrameLog(backend: backend, logger: _logger);
  }

  /// Часы kit: момент первого появления вызова `agent` для времени строк
  /// панели Agents (D49 Т3); в `_SessionHandle` передаются при создании.
  final DateTime Function() clock;
  final AgentBackend _backend;
  final List<TransportResolver> _resolvers;

  /// Восстановление и запись снимка; `null` — хранилища снимка нет.
  WorkspaceRestorer? _restorer;

  /// Хранилище организации сессий; `null` — только память запуска.
  final SessionOrganizationStore? _localOrganization;
  final WorkspaceSnapshotStore? _snapshots;
  SessionOrganizationStore? get _organizationStore =>
      _current.profile?.isRemote == true ? null : _localOrganization;

  /// Поколение назначения, в отличие от попытки, переживает reconnect.
  int _destination = 0;
  Future<void>? _retiring;

  /// D4. Запоминаем параметры до первого await. Обёртки Freezed запрещают
  /// менять список через геттер, но исходная коллекция остаётся у хоста.
  ConnectionProfile _freeze(ConnectionProfile profile) =>
      profile is StdioProfile
      ? profile.copyWith(
          args: List.unmodifiable(profile.args),
          env: Map.unmodifiable(profile.env),
        )
      : profile;

  String _directory(ConnectionProfile? profile, String path) {
    final remote = profile?.remoteCwd;
    if (remote == null) return path;
    if (!remote.matches(path) ||
        profile is StdioProfile && profile.runInProjectDirectory) {
      throw const ClientWorkspaceException(
        'The remote profile requires its own project directory.',
      );
    }
    return remote.value;
  }

  /// Отвязка синхронна: подписчик первой публикации с новым профилем
  /// никогда не увидит старый id. Завершения записей ждём до открытия.
  void _switchDestination(ConnectionProfile profile) {
    _destination++;
    _listRequest++;
    _listing = null;
    _nextCursor = null;
    _listed.clear();
    _loading.clear();
    _reloading.clear();
    _ledgerFlights.clear();
    _pendingUsage.clear();
    _pendingBackground.clear();
    _pendingBackgroundBytes.clear();
    _operations = null;
    _operationsProfile = null;
    _orgEntries.clear();
    _orgIdentity = null;
    _unread.clear();
    _agentArchived.clear();
    _tombstones.clear();
    _capabilities = const AgentCapabilities();
    _order.clear();
    final retiring = <Future<void>>[
      ?_retiring,
      if (_backendAttempt > 0) Future<void>.sync(_backend.disconnectWorkspace),
      ?_restorer?.retire(),
      for (final handle in _handles.values) handle.close(),
    ];
    _backendAttempt = 0;
    _handles.clear();
    protocolFrames.setTrace(false);
    protocolFrames.clear();
    _restorer = null;
    final snapshots = _snapshots;
    if (!profile.isRemote && snapshots != null) {
      // Хост явно выбрал локальный проект. Восстановление старых вкладок
      // без его участия могло бы вернуть другой проект.
      _restorer = WorkspaceRestorer(snapshots, _RestoreHostAdapter(this))
        ..skip();
    }
    if (retiring.isNotEmpty) {
      final barrier = Future.wait(retiring).then<void>((_) {});
      _retiring = barrier;
      unawaited(_observeRetirement(barrier));
    }
  }

  /// Наблюдаем сразу: без резолвера connect завершается до ожидания.
  /// Активная попытка получает ошибку из самого barrier. Следующий запуск
  /// ждёт только незавершённое закрытие, включая параллельную смену цели.
  Future<void> _observeRetirement(Future<void> barrier) async {
    Object? failure;
    try {
      await barrier;
    } on Object catch (error) {
      failure = error;
    } finally {
      if (identical(_retiring, barrier)) _retiring = null;
    }
    // Поток синхронный: подписчик может повторить connect уже в обработчике
    // диагностики. Завершённое закрытие к этому моменту отвязано.
    if (failure != null) {
      _report(
        WorkspaceDiagnostic(
          severity: DiagnosticSeverity.error,
          source: 'disconnect',
          message:
              'Failed to close workspace: ${_diagnosticFailureText(failure)}',
        ),
      );
    }
  }

  /// Организация сессий текущей идентичности агента ([_orgIdentity] — id
  /// профиля): кэш, потому что проекция в `SessionView` синхронна, а порт
  /// асинхронный. Владелец — это рабочее пространство, Cubit-ы app только
  /// читают флаги (D4).
  final _orgEntries = <SessionId, SessionOrganizationEntry>{};
  String? _orgIdentity;

  /// Хвост очереди записей организации: записи не накладываются и идут по
  /// порядку; ошибка записи уходит в диагностику, очередь продолжается.
  Future<void> _orgTail = Future<void>.value();

  /// Фоновые сессии с непрочитанным результатом. Только память запуска:
  /// выводится из живого статуса и не персистится (D9).
  final _unread = <SessionId>{};

  /// Провайдер session-операций текущего профиля (D12): кэшируется, потому
  /// что `_summaries` обращается к нему на каждую строку.
  SessionOperationsProvider? _operations;
  ConnectionProfile? _operationsProfile;
  final SessionOperationsResolver _operationsResolver;

  /// Признак `archived` по агенту и «номер изменения», при котором он
  /// получен: страница `session/list`, начатая ДО изменения, не откатывает
  /// его (§9). Не сбрасывается обрывом и переподключением: пока идёт
  /// реконнект, архив на агенте не должен «разархивироваться» в списке;
  /// первая страница нового соединения перезаписывает значения.
  final _agentArchived = <SessionId, ({bool value, int seq})>{};

  /// Удалённые на этом поколении сессии (сбрасываются со сменой поколения): их кадры и строки страниц
  /// отбрасываются до смены поколения (spec acp-client-kit, tombstone).
  final _tombstones = <SessionId>{};

  /// Счётчик изменений признака архива/удаления; страница фиксирует его при
  /// отправке запроса.
  var _mutationSeq = 0;

  /// Поколение соединения, к которому относятся [_tombstones]; при
  /// расхождении с бэкендом они сбрасываются ([_syncActionsGeneration]).
  var _actionsGeneration = -1;
  var _disposed = false;
  final _states = StreamController<WorkspaceState>.broadcast(sync: true);
  final _outcomes = StreamController<PromptOutcome>.broadcast(sync: true);
  final _diagnostics = StreamController<WorkspaceDiagnostic>.broadcast(
    sync: true,
  );

  /// Счётчик id элементов очереди: общий для всех сессий, чтобы id не
  /// повторялись в пределах рабочего пространства.
  var _nextQueuedPromptId = 0;
  final _handles = <SessionId, _SessionHandle>{};

  /// Порядок открытых сессий: от новой к старой.
  final _order = <SessionId>[];

  /// Ещё не открытые сессии агента из `session/list` в его порядке.
  final _listed = <SessionId, SessionInfo>{};

  /// `nextCursor` последней страницы; непрозрачен и наружу не отдаётся
  /// (`04-Session List.md`, «Pagination»).
  String? _nextCursor;

  /// Запрос следующей страницы ([loadMoreSessions]) в полёте. Защищает только
  /// от повторного `loadMoreSessions`: первая страница нового проекта или
  /// соединения его не ждёт и сбрасывает (D15).
  Future<void>? _listing;

  /// Номер запроса `session/list`: растёт на каждой первой странице
  /// (подключение, `selectProject`). Ответ с устаревшим номером после `await`
  /// не трогает [_listed], курсор и `hasMoreSessions` — late events прежнего
  /// проекта или соединения не меняют актуальный список (AGENTS.md §9; D15,
  /// D17 change `require-project-folder`).
  var _listRequest = 0;

  /// `Future` идущей попытки подключения (`connect`, `reconnect` или
  /// `ensureAgent`): single-flight для [ensureAgent] (D15). Вытесненная
  /// попытка в поле заменяется следующей; чистит поле завершившаяся попытка,
  /// если её не заменили.
  Future<void>? _attemptFuture;

  /// Возможности агента из ответа `initialize` текущего соединения.
  AgentCapabilities _capabilities = const AgentCapabilities();

  final _loading = <SessionId, Future<SessionHandle>>{};

  /// Сессии, загружаемые через `session/load`: их следующий снимок из ядра —
  /// реплей, и проекция транскрипта строится заново (design D4).
  final _reloading = <SessionId>{};

  /// Снимки `_codelab/session/usage`, пришедшие для сессии, которую ещё
  /// грузят и которой нет в рабочем пространстве (change `add-usage-ledger`,
  /// D10): порядок потока сессий и потока уведомлений ядра клиента не
  /// гарантирован (§9), поэтому снимок `trigger: "load"` ждёт регистрации
  /// сессии. Хранится последний по `seq`; применяется в [_track], при сбое
  /// загрузки отбрасывается с `usage.unknown_session`.
  final _pendingUsage = <SessionId, _PendingUsage>{};

  /// Запросы журнала usage в полёте по сессиям: слияние вызовов (D10).
  final _ledgerFlights = <SessionId, _LedgerFlight>{};

  /// Пары «сессия, поле», по которым `usage.ledger.decode_failed` уже записан
  /// (не чаще раза на сессию и поле); очищается со сбросом соединения.
  final _ledgerWarned = <String>{};

  static const _ledgerDecoder = UsageLedgerDecoder();

  late final StreamSubscription<ClientConnectionState> _connectionSubscription;
  late final StreamSubscription<AcpSession> _sessionSubscription;

  /// Подписка на `_codelab/session/usage`: владелец — рабочее пространство,
  /// `dispose` её отменяет (`AGENTS.md` §9).
  late final StreamSubscription<UsageNotification> _usageSubscription;

  /// Подписка на `_codelab/background/output|exit` (D14, D17): владелец —
  /// рабочее пространство, отменяется в [dispose].
  late final StreamSubscription<BackgroundNotification> _backgroundSubscription;

  static const _backgroundDecoder = BackgroundEventDecoder();

  /// Уведомления вывода фоновых задач сессии, которую ещё грузят и которой
  /// нет в рабочем пространстве: догон агента приходит сразу за ответом
  /// `session/load`, раньше регистрации сессии. Применяются в [_track];
  /// при сбое загрузки отбрасываются.
  final _pendingBackground = <SessionId, List<BackgroundEvent>>{};

  /// Окно публикации вывода фоновых задач сессий (D17, Q22).
  final Duration _backgroundOutputInterval;

  /// Объём ожидающего догона по сессиям (сумма байт текста и условная цена
  /// события), параллельно [_pendingBackground].
  final _pendingBackgroundBytes = <SessionId, int>{};

  /// Предел [_pendingBackground] на сессию по объёму, а не по числу событий:
  /// загрузка короткая, а вывод недоверенный (D18), и 1024 события по 64 КиБ
  /// дали бы 64 МиБ на загружаемую сессию. 2 МиБ с запасом покрывают кольцо
  /// агента за короткое окно загрузки; лишнее отбрасывается с
  /// `background.dropped` (`reason: pending_overflow`), а недостающее
  /// показывается как пропуск по `offset` (`truncated`).
  static const _maxPendingBackgroundBytes = 2 * 1024 * 1024;

  /// Условная цена события без текста (`exit`) в [_pendingBackgroundBytes]:
  /// поток `exit` тоже не может расти без предела.
  static const _pendingEventCost = 512;
  final Logger _logger;
  static const _usageDecoder = UsageDecoder();

  /// Пары «сессия, поле», по которым `usage.decode_failed` уже записан:
  /// предупреждение не чаще раза на сессию и поле (D14), иначе агент с
  /// постоянным дефектом заливал бы журнал на каждом шаге.
  final _usageWarned = <String>{};
  var _current = const WorkspaceState();

  /// Какой переход ведёт явный вызов: промежуточные состояния ядра
  /// (`disconnected`, `connecting`, `initializing`) при переподключении
  /// остаются `Reconnecting`, а не мигают `Connecting`.
  _Transition _transition = _Transition.none;

  /// Номер последней начатой попытки подключения (поколение): растёт на
  /// каждом `connect`/`reconnect` и на `dispose`. Устаревшая попытка не
  /// публикует состояние, не трогает сессии и не сбрасывает [_transition]
  /// (AGENTS.md §9; см. [_isStale]).
  var _attempt = 0;

  /// Номер попытки kit, которая последней передала транспорт бэкенду.
  ///
  /// Почему: ядро ведёт попытку на своём поколении и не знает про [_attempt].
  /// События ядра принадлежат текущей попытке, только если она сама отдала
  /// транспорт бэкенду (`_backendAttempt == _attempt`); иначе это хвост
  /// вытесненной попытки, пока новая ещё открывает транспорт или уже упала на
  /// `open` (`_transition == none`), и [_handleConnectionState] отбрасывает
  /// любое такое состояние. Начальные значения равны (0): хост, ведущий ядро
  /// сам без `connect` kit, события не теряет. `dispose` увеличивает
  /// [_attempt], и события после него отбрасываются.
  var _backendAttempt = 0;

  /// Последний сбой соединения, объявленный ядром во время явной попытки
  /// подключения, с поколением ядра на этот момент.
  ///
  /// Почему поле: в окне явной попытки [_handleConnectionState] сбой не
  /// публикует (см. там), а причина (`reason`, `message` ядра) нужна
  /// [_publishFailure]. Поколение отличает сбой текущей попытки от сбоя
  /// вытесненной: сбой новой попытки возникает после замены транспорта, то
  /// есть на поколении выше того, что было при её старте.
  ({int generation, ConnectionView failure})? _coreFailure;

  @override
  WorkspaceState get current => _current;

  @override
  Stream<WorkspaceState> get state => _states.stream;

  @override
  Stream<PromptOutcome> get promptOutcomes => _outcomes.stream;

  @override
  Stream<WorkspaceDiagnostic> get diagnostics => _diagnostics.stream;

  @override
  late final ProtocolFrameLog protocolFrames;

  @override
  Future<void> connect(
    ConnectionProfile profile, {
    required String projectDirectory,
  }) => _begin(
    _connect(
      profile,
      agentDirectory: projectDirectory,
      projectDirectory: projectDirectory,
    ),
  );

  @override
  Future<void> ensureAgent(String directory, {ConnectionProfile? profile}) {
    final target = profile ?? _current.profile;
    if (target == null) {
      return Future.error(
        const ClientWorkspaceException(
          'Select a connection profile before starting the agent.',
        ),
      );
    }
    if (target.remoteCwd?.matches(directory) == false) {
      return Future.error(
        const ClientWorkspaceException('Invalid remote project directory.'),
      );
    }
    if (!target.sameWorkspaceAs(_current.profile)) {
      return connect(target, projectDirectory: directory);
    }
    switch (_current.connection) {
      case Connected():
        return Future.value();
      case Connecting() || Reconnecting():
        // Параллельные триггеры (D13) ждут одну попытку; корень процесса
        // задал первый из них (D15, `concurrency.md` §29–§30).
        return _attemptFuture ?? Future.value();
      case Disconnected() || ConnectionFailed() || ConnectionLost():
        // Проект не перезаписывается: `ensureAgent` не выбирает проект, а
        // только поднимает агента (D15).
        return _begin(_connect(target, agentDirectory: directory));
    }
  }

  /// Запоминает [attempt] как идущую попытку для single-flight.
  ///
  /// Почему не `whenComplete`: он создал бы производный `Future` с той же
  /// ошибкой, которого никто не ждёт (необработанное исключение); ошибку
  /// получает только вызывающий.
  Future<void> _begin(Future<void> attempt) {
    _attemptFuture = attempt;
    unawaited(
      attempt
          .then<void>((_) {}, onError: (Object _) {})
          .then<void>(
            (_) => identical(_attemptFuture, attempt)
                ? _attemptFuture = null
                : null,
          ),
    );
    return attempt;
  }

  /// Выбор раннера терминалов соединения профиля (D6 change
  /// `show-embedded-exec-output`): раннер от [TerminalRunnerSource] —
  /// [ConnectionTerminalRunner]; без него встроенный профиль получает
  /// [NoTerminalRunner] (раннер приложения встроенному агенту не подставляется,
  /// ENV-6), остальные — [ApplicationTerminalRunner].
  ///
  /// Может бросить исключение источника: вызывающий обязан вызывать метод
  /// внутри `try`, чтобы сбой стал опубликованным состоянием, а не потерялся.
  TerminalRunnerChoice _terminalChoice(
    TransportResolver resolver,
    ConnectionProfile profile,
  ) {
    if (profile.isRemote) return const NoTerminalRunner();
    final source = resolver is TerminalRunnerSource
        ? resolver as TerminalRunnerSource
        : null;
    final runner = source?.terminalRunnerFor(profile);
    if (runner != null) {
      return ConnectionTerminalRunner(runner);
    }
    return profile is EmbeddedProfile
        ? const NoTerminalRunner()
        : const ApplicationTerminalRunner();
  }

  /// Общее тело [connect] и [ensureAgent].
  ///
  /// [agentDirectory] — корень процесса, его получает резолвер;
  /// [projectDirectory] `null` — проект не меняется (путь `ensureAgent`).
  Future<void> _connect(
    ConnectionProfile profile, {
    required String agentDirectory,
    String? projectDirectory,
  }) async {
    profile = _freeze(profile);
    agentDirectory = _directory(profile, agentDirectory);
    if (profile.isRemote) projectDirectory = agentDirectory;
    final switched = !profile.sameWorkspaceAs(_current.profile);
    final attempt = ++_attempt;
    if (switched) _switchDestination(profile);
    final resolver = _resolverFor(profile);
    if (resolver == null) {
      throw _rejectUnsupported(profile, agentDirectory, projectDirectory);
    }

    _publish(
      (switched ? const WorkspaceState() : _current).copyWith(
        connection: const ConnectionView.connecting(),
        profile: profile,
        agentDirectory: agentDirectory,
        projectDirectory: projectDirectory ?? _current.projectDirectory,
      ),
    );
    _transition = _Transition.connecting;
    final baseGeneration = _backend.generation;
    _coreFailure = null;
    // Повторный Connect — новый процесс агента, а то и другой агент из
    // диалога подключения: открытые сессии он не знает. Как при Reconnect,
    // они не шлют промпты, пока не перезагружены, а после подключения
    // загружаются заново или становятся detached; иначе промпт уходил агенту
    // и падал «Session not found».
    final reattach = _handles.isNotEmpty;
    for (final handle in _handles.values) {
      handle.suspend();
    }
    try {
      if (_retiring case final retiring?) {
        await retiring;
        if (_isStale(attempt)) return;
      }
      // До открытия транспорта: сбой источника раннера не должен оставить
      // открытый транспорт без владельца (§9).
      final choice = _terminalChoice(resolver, profile);
      final transport = await resolver.open(
        profile,
        projectDirectory: agentDirectory,
      );
      if (_isStale(attempt)) {
        // Транспорт ещё не передан бэкенду, владельца у него нет (§9).
        await _closeSuperseded(transport);
        return;
      }
      _backendAttempt = attempt;
      final connectionState = await _backend.connect(
        transport,
        terminal: choice,
        remoteWorkspace: profile.isRemote,
      );
      if (_isStale(attempt)) {
        // Транспорт уже у бэкенда: следующая попытка заменит и закроет его.
        return;
      }
      _capabilities = _capabilitiesOf(connectionState);
      _resetUsage();
      _publishConnection(_viewFor(connectionState));
    } on Object catch (error) {
      if (_isStale(attempt)) {
        return;
      }
      for (final handle in _handles.values) {
        handle.resume();
      }
      _publishFailure(error, baseGeneration);
      _transition = _Transition.none;
      rethrow;
    }
    _transition = _Transition.none;
    if (reattach) {
      await _reattachSessions(attempt);
    }
    if (_isStale(attempt)) {
      return;
    }
    await _listFirstPage();
    if (_isStale(attempt)) {
      return;
    }
    await _restorer?.restoreAfterConnect();
  }

  @override
  Future<void> reconnect({
    ConnectionProfile? profile,
    String? projectDirectory,
    String? agentDirectory,
  }) => _begin(
    _reconnect(
      profile: profile,
      projectDirectory: projectDirectory,
      agentDirectory: agentDirectory,
    ),
  );

  Future<void> _reconnect({
    ConnectionProfile? profile,
    String? projectDirectory,
    String? agentDirectory,
  }) async {
    final requested = profile ?? _current.profile;
    final target = requested == null ? null : _freeze(requested);
    if (target != null && target.isRemote) {
      if (agentDirectory != null) _directory(target, agentDirectory);
      if (projectDirectory != null) _directory(target, projectDirectory);
      projectDirectory = target.remoteCwd!.value;
      agentDirectory = projectDirectory;
    }
    if (target != null &&
        (_retiring != null || !target.sameWorkspaceAs(_current.profile))) {
      if (projectDirectory == null) {
        throw const ClientWorkspaceException(
          'Select a local project before switching.',
        );
      }
      return _connect(
        target,
        agentDirectory: projectDirectory,
        projectDirectory: projectDirectory,
      );
    }
    // Корень процесса (D15): явный `agentDirectory`, затем папка проекта из
    // параметра (путь CLI задаёт обе), затем прежний корень и проект.
    final directory =
        agentDirectory ??
        projectDirectory ??
        _current.agentDirectory ??
        _current.projectDirectory;
    if (target == null || directory == null) {
      throw const ClientWorkspaceException(
        'Connect an agent before reconnecting.',
      );
    }
    final resolver = _resolverFor(target);
    if (resolver == null) {
      throw _rejectUnsupported(target, directory, projectDirectory);
    }

    _publish(
      _current.copyWith(
        connection: const ConnectionView.reconnecting(attempt: 1),
        profile: target,
        agentDirectory: directory,
        projectDirectory: projectDirectory ?? _current.projectDirectory,
      ),
    );
    _transition = _Transition.reconnecting;
    final attempt = ++_attempt;
    final baseGeneration = _backend.generation;
    _coreFailure = null;
    // Ход, оборванный заменой транспорта, не должен слить очередь в новое
    // соединение раньше, чем сессия загружена в нём.
    for (final handle in _handles.values) {
      handle.suspend();
    }
    try {
      // Внутри `try`: сбой источника раннера публикуется как ошибка
      // переподключения, а не теряется после `suspend` сессий (§9, §12).
      final choice = _terminalChoice(resolver, target);
      final connectionState = await _backend.reconnect(
        ReconnectCommand(
          terminal: choice,
          remoteWorkspace: target.isRemote,
          transportFactory: () async {
            final transport = await resolver.open(
              target,
              projectDirectory: directory,
            );
            if (_isStale(attempt)) {
              // Бэкенд ещё не принял транспорт: закрываем его сами и
              // прерываем попытку до замены текущего транспорта.
              await _closeSuperseded(transport);
              throw const _SupersededAttempt();
            }
            // Транспорт уходит бэкенду: дальше события ядра — этой попытки.
            _backendAttempt = attempt;
            return transport;
          },
        ),
      );
      if (_isStale(attempt)) {
        return;
      }
      _capabilities = _capabilitiesOf(connectionState);
      _resetUsage();
      _publishConnection(_viewFor(connectionState));
    } on Object catch (error) {
      if (_isStale(attempt)) {
        return;
      }
      for (final handle in _handles.values) {
        handle.resume();
      }
      _publishFailure(error, baseGeneration);
      _transition = _Transition.none;
      rethrow;
    }
    _transition = _Transition.none;
    await _reattachSessions(attempt);
    if (_isStale(attempt)) {
      return;
    }
    await _listFirstPage();
  }

  /// Попытка подключения [attempt] вытеснена более новой или `dispose`.
  ///
  /// Почему: повторный `connect`/`reconnect` во время долгого `open`
  /// (встроенный агент, решение L4 `add-embedded-agent-mode`) — штатный способ
  /// прервать подключение, а завершение старой попытки не должно менять
  /// состояние новой (AGENTS.md §9: late events старого request не меняют
  /// актуальный state).
  bool _isStale(int attempt) => attempt != _attempt;

  /// Закрывает транспорт вытесненной попытки, который не достался бэкенду.
  ///
  /// Ошибка закрытия не важна: транспорт уже не нужен никому, а сбой не
  /// должен подменить результат актуальной попытки.
  Future<void> _closeSuperseded(AcpTransport transport) async {
    try {
      await transport.close();
    } on Object {
      // Намеренно проглочено, см. выше.
    }
  }

  /// Загружает открытые сессии в новом соединении, активную первой: её
  /// транскрипт пользователь видит сразу, а фоновые его не задерживают.
  Future<void> _reattachSessions(int attempt) async {
    final active = _current.activeSessionId;
    final ids = [
      if (active != null && _handles.containsKey(active)) active,
      for (final id in _order)
        if (id != active) id,
    ];
    for (final id in ids) {
      if (_isStale(attempt)) {
        // Новая попытка сама приостановила сессии и перезагрузит их.
        return;
      }
      final handle = _handles[id]!;
      if (!_capabilities.loadSession) {
        handle.detach(
          'The agent cannot restore sessions after reconnecting.',
          const SessionRestoreReason(SessionRestoreCause.agentCannotRestore),
        );
        continue;
      }
      try {
        await _load(id, handle.cwd);
        if (!_isStale(attempt)) {
          handle.resume();
        }
      } on Object {
        if (_isStale(attempt)) {
          return;
        }
        handle.detach(
          'Session ${id.value} could not be restored after reconnecting.',
          SessionRestoreReason(
            SessionRestoreCause.restoreFailed,
            sessionId: id,
          ),
        );
      }
    }
    _publish(_current.copyWith(sessions: _summaries()));
  }

  @override
  Future<SessionHandle> newSession({String? cwd, bool activate = true}) async {
    if (_current.connection is! Connected) {
      throw const ClientWorkspaceException(
        'Connect an agent before creating a session.',
      );
    }
    // `cwd` без проекта допустим: сессия `ensureAgent` без выбранного проекта
    // (D13, триггер 3) живёт в своей папке.
    final directory = cwd ?? _current.projectDirectory;
    if (directory == null) {
      throw const ClientWorkspaceException(
        'Select a project folder before creating a session.',
      );
    }

    final destination = _destination;
    final session = await _backend.createSession(
      CreateSessionCommand(cwd: _directory(_current.profile, directory)),
    );
    if (_destination != destination) {
      throw const ClientWorkspaceException('Workspace changed.');
    }
    final handle = _track(session);
    _publish(
      _current.copyWith(
        sessions: _summaries(),
        // Сессия устаревшего намерения не забирает фокус Files и терминала
        // (D17).
        activeSessionId: activate ? session.id : _current.activeSessionId,
      ),
    );
    return handle;
  }

  @override
  SessionHandle? session(SessionId id) => _handles[id];

  @override
  Future<void> stopBackgroundJob(SessionId sessionId, ToolCallId toolCallId) {
    final handle = _handles[sessionId];
    if (handle == null) {
      return Future.error(
        ClientWorkspaceException('Unknown session ${sessionId.value}.'),
      );
    }
    return handle.stopBackgroundJob(toolCallId);
  }

  @override
  Future<void> refreshUsageLedger(SessionId id, {bool rebuild = false}) {
    final handle = _handles[id];
    if (handle == null) {
      return Future.error(
        ClientWorkspaceException('Unknown session ${id.value}.'),
      );
    }
    // Без объявленного `usageLedger` кадр не уходит, состояние — `unavailable`.
    if (!_ledgerDeclared || _disposed) {
      return Future.value();
    }
    final flight = _ledgerFlights[id];
    if (flight != null) {
      // Вызов во время полёта сливается в один следующий запрос; `rebuild`
      // побеждает (D10).
      flight.queuedRebuild = flight.queuedRebuild || rebuild;
      // Контекст последнего слитого вызова: перед запросом он сверяется с
      // текущим (соединение и загрузка сессии могли смениться за полёт).
      flight.queuedEpoch = handle.ledgerEpoch;
      flight.queuedGeneration = _backend.generation;
      return (flight.queued ??= Completer<void>()).future;
    }
    return _driveLedger(handle, rebuild);
  }

  /// Цикл запросов журнала сессии: текущий, затем (если во время него были
  /// вызовы) один слитый следующий.
  Future<void> _driveLedger(_SessionHandle handle, bool rebuild) async {
    final flight = _ledgerFlights[handle.id] = _LedgerFlight();
    var next = rebuild;
    Completer<void>? waiter;
    try {
      while (true) {
        try {
          await _requestLedger(handle, next);
        } finally {
          waiter?.complete();
        }
        waiter = flight.queued;
        if (waiter == null) {
          return;
        }
        next = flight.queuedRebuild;
        final epoch = flight.queuedEpoch;
        final generation = flight.queuedGeneration;
        flight.queued = null;
        flight.queuedRebuild = false;
        // Слитый запрос уходит, только если условия вызова всё ещё верны
        // (D10, §9): не закрыто рабочее пространство, не сменились эпоха
        // журнала и поколение соединения. Иначе ожидающие завершаются без
        // кадра, а состояние — `idle` или `unavailable`, не `failed`.
        // Проверка `_ledgerDeclared` ЗАЩИТНАЯ и дублирует проверку поколения:
        // возможности агента меняются только с новым `Ready`, а каждый
        // `connect`/`reconnect` ядра клиента сначала заменяет транспорт и
        // увеличивает поколение, поэтому объявление не может пропасть при том
        // же поколении. Оставлена на случай будущего источника возможностей
        // без смены поколения; отдельного теста у неё нет (недостижима).
        if (_disposed ||
            !identical(_handles[handle.id], handle) ||
            !_ledgerDeclared ||
            handle.ledgerEpoch != epoch ||
            _backend.generation != generation) {
          if (!_disposed) {
            _logger
                .withCorrelation(
                  sessionId: handle.id.value,
                  connectionGeneration: _backend.generation,
                )
                .debug('usage.ledger.stale');
            if (handle.ledgerEpoch == epoch) {
              handle.setLedger(handle.ledgerBase());
            }
          }
          waiter.complete();
          return;
        }
      }
    } finally {
      if (identical(_ledgerFlights[handle.id], flight)) {
        _ledgerFlights.remove(handle.id);
      }
      flight.queued?.complete();
    }
  }

  /// Один запрос журнала: `loading` → `loaded` | `failed` | отброс как
  /// устаревшего (поколение соединения или загрузка сессии сменились).
  Future<void> _requestLedger(_SessionHandle handle, bool rebuild) async {
    final id = handle.id;
    final epoch = handle.ledgerEpoch;
    final generation = _backend.generation;
    final log = _logger.withCorrelation(
      sessionId: id.value,
      connectionGeneration: generation,
    );
    handle.setLedger(UsageLedgerState.loading(previous: handle.ledgerView));
    log.debug('usage.ledger.requested', context: {'rebuild': rebuild});

    bool stale() =>
        handle.ledgerEpoch != epoch || _backend.generation != generation;
    void drop() {
      log.debug('usage.ledger.stale');
      // Сброс уже вернул `idle`; если соединение сменилось, а сброс ещё не
      // дошёл (ошибка ожидавшего запроса приходит раньше), не оставляем
      // вечный `loading`.
      if (handle.ledgerEpoch == epoch) {
        handle.setLedger(handle.ledgerBase());
      }
    }

    final UsageLedgerReply reply;
    try {
      reply = await _backend.requestUsageLedger(
        sessionId: id,
        rebuild: rebuild,
      );
    } on Object catch (error) {
      if (stale() || _disposed) {
        if (!_disposed) {
          drop();
        }
        return;
      }
      final cause = error is AcpClientApplicationException ? error.cause : null;
      final code = cause is JsonRpcError ? cause.code : null;
      // Ответ не объектом ядро клиента отвергает как нарушение формы: для
      // хоста это сбой разбора, а не сбой запроса.
      final malformed = cause is JsonRpcProtocolException;
      handle.setLedger(
        UsageLedgerState.failed(
          UsageLedgerFailure(
            kind: malformed
                ? UsageLedgerFailureKind.decode
                : code == null
                ? UsageLedgerFailureKind.request
                : UsageLedgerFailureKind.agentError,
            code: code,
          ),
          previous: handle.ledgerView,
        ),
      );
      log.warning(
        'usage.ledger.failed',
        context: {
          'code': ?code,
          if (code == null) 'reason': malformed ? 'malformed' : 'request',
        },
      );
      return;
    }
    if (stale() || reply.generation != _backend.generation || _disposed) {
      if (!_disposed) {
        drop();
      }
      return;
    }
    void warn(String field, String reason) {
      if (_ledgerWarned.add('${id.value}|$field')) {
        log.warning(
          'usage.ledger.decode_failed',
          context: {'field': field, 'reason': reason},
        );
      }
    }

    final view = _ledgerDecoder.decode(reply.result, onWarning: warn);
    // Ответ о другой сессии не применяется (значение в запись не попадает).
    if (view != null && view.sessionId != id) {
      warn('sessionId', 'mismatch');
    }
    if (view == null || view.sessionId != id) {
      handle.setLedger(
        UsageLedgerState.failed(
          const UsageLedgerFailure(kind: UsageLedgerFailureKind.decode),
          previous: handle.ledgerView,
        ),
      );
      return;
    }
    handle.setLedger(UsageLedgerState.loaded(view));
    log.debug(
      'usage.ledger.received',
      context: {'seq': view.seq, 'turns': view.turns.length},
    );
  }

  @override
  Future<SessionHandle> loadSession(SessionId id, {required String cwd}) {
    if (_current.profile?.isRemote == true) {
      try {
        _cwdOf(id);
        cwd = _directory(_current.profile, cwd);
      } on ClientWorkspaceException catch (error) {
        return Future.error(error);
      }
    }
    final inFlight = _loading[id];
    if (inFlight != null) {
      return inFlight;
    }
    if (_current.connection is! Connected) {
      return Future.error(
        const ClientWorkspaceException(
          'Connect an agent before loading a session.',
        ),
      );
    }
    if (!_capabilities.loadSession) {
      return Future.error(
        const ClientWorkspaceException('The ACP agent cannot load sessions.'),
      );
    }
    final loading = _loadAndResume(id, cwd);
    _loading[id] = loading;
    return loading.whenComplete(() {
      if (identical(_loading[id], loading)) _loading.remove(id);
    });
  }

  /// Загрузка по запросу хоста. `detached`-сессия после успешного
  /// `session/load` снова связана с агентом: принимает промпты и сливает
  /// очередь (D16). Ошибка загрузки идёт вызывающему, сессия остаётся
  /// `detached` с прежним уведомлением.
  Future<SessionHandle> _loadAndResume(SessionId id, String cwd) async {
    final attempt = _attempt;
    final wasDetached = _handles[id]?.isDetached ?? false;
    final handle = await _load(id, cwd);
    // Соединение могло смениться во время загрузки: `_load` тогда уже бросил
    // `_StaleSessionLoadException`, досюда управление не доходит. Проверка
    // остаётся для смены поколения уже после возврата `_load`; новая попытка
    // сама перезагрузит сессию (§9).
    if (wasDetached && !_isStale(attempt)) {
      _handles[id]?.resume();
      _publish(_current.copyWith(sessions: _summaries()));
    }
    return handle;
  }

  Future<SessionHandle> _load(SessionId id, String cwd) async {
    final destination = _destination;
    _reloading.add(id);
    // Сброс расхода и журнала — В НАЧАЛЕ загрузки, до отправки запроса (D10):
    // снимок `load` приходит после ответа, но может быть обработан раньше
    // обновления сессии по ответу, и сброс по ответу его стёр бы.
    _handles[id]?.beginLoad();
    // Поколение отправки: ответ прежнего соединения не применяется (§9).
    _syncActionsGeneration();
    final generation = _backend.generation;
    try {
      final session = await _backend.loadSession(
        LoadSessionCommand(sessionId: id, cwd: cwd),
      );
      // Сессию могли удалить (tombstone) или соединение сменилось, пока
      // шёл `session/load`: поздний ответ не регистрирует handle и не
      // возвращает строку в список (§9, D22). AcpSession — значение без
      // ресурсов, закрывать нечего; вызывающий получает типизированную
      // ошибку, а не handle удалённой сессии.
      if (destination != _destination || _isStaleAction(id, generation)) {
        throw _StaleSessionLoadException(
          'Session ${id.value} was deleted or the connection changed '
          'while it was loading.',
        );
      }
      // Строка `session/list` остаётся: из неё заголовок и время изменения,
      // а дубля нет — открытая сессия в [_summaries] вытесняет её.
      final handle = _track(session);
      _publish(_current.copyWith(sessions: _summaries()));
      return handle;
    } on _StaleSessionLoadException {
      // Ожидаемая гонка с удалением пользователя или со сменой соединения:
      // не сбой, поэтому без error-диагностики (§16); след — debug-лог.
      _logger
          .withCorrelation(
            sessionId: id.value,
            connectionGeneration: generation,
          )
          .debug('session.load.stale');
      rethrow;
    } on Object catch (error) {
      _report(
        WorkspaceDiagnostic(
          severity: DiagnosticSeverity.error,
          source: 'session',
          message:
              'Failed to load ACP session ${id.value}: '
              '${_diagnosticFailureText(error)}',
        ),
      );
      rethrow;
    } finally {
      if (destination == _destination) {
        _reloading.remove(id);
        // Сессия не зарегистрирована (сбой загрузки): ожидавший снимок
        // отбрасывается, состояние рабочего пространства не меняется (D10).
        _pendingBackground.remove(id);
        _pendingBackgroundBytes.remove(id);
        final dropped = _pendingUsage.remove(id);
        if (dropped != null) {
          _logger
              .withCorrelation(
                sessionId: id.value,
                connectionGeneration: dropped.generation,
              )
              .debug('usage.unknown_session');
        }
      }
    }
  }

  @override
  Future<void> loadMoreSessions() async {
    final cursor = _nextCursor;
    if (cursor == null || _listing != null) {
      return;
    }
    final listing = _fetchPage(cursor, _listRequest);
    _listing = listing;
    try {
      await listing;
    } finally {
      // Первая страница нового проекта могла уже сбросить защиту (D15).
      if (identical(_listing, listing)) {
        _listing = null;
      }
    }
  }

  /// Первая страница списка после подключения или смены проекта: прежний
  /// список и курсор принадлежали старому соединению или проекту (design D3).
  ///
  /// Без `projectDirectory` запроса нет: ACP без `cwd` вернул бы сессии всех
  /// папок, а сайдбар показывает список проекта (D15).
  Future<void> _listFirstPage() async {
    final request = ++_listRequest;
    _listing = null;
    _listed.clear();
    _nextCursor = null;
    await _loadOrganization(request);
    if (request != _listRequest) {
      return;
    }
    if (_capabilities.sessionCapabilities.list == null ||
        _current.projectDirectory == null) {
      _publish(
        _current.copyWith(sessions: _summaries(), hasMoreSessions: false),
      );
      return;
    }
    await _fetchPage(null, request);
  }

  Future<void> _fetchPage(String? cursor, int request) async {
    // Номер изменения на момент запроса: страница не откатывает то, что
    // изменилось позже (признак архива из апдейта или ответа, §9).
    final startSeq = _mutationSeq;
    try {
      final page = await _backend.listSessions(
        cwd: _current.projectDirectory,
        cursor: cursor,
      );
      if (request != _listRequest) {
        return;
      }
      _syncActionsGeneration();
      for (final info in page.sessions) {
        if (_current.profile?.remoteCwd?.matches(info.cwd) == false) continue;
        // Удалённая на этом поколении сессия не возвращается поздней
        // страницей (tombstone).
        if (_tombstones.contains(info.sessionId)) {
          continue;
        }
        _listed.putIfAbsent(info.sessionId, () => info);
        final known = _agentArchived[info.sessionId];
        if (known == null || known.seq <= startSeq) {
          _agentArchived[info.sessionId] = (value: info.archived, seq: 0);
        }
      }
      _syncAllOrganization();
      _nextCursor = page.nextCursor;
    } on Object catch (error) {
      if (request != _listRequest) {
        return;
      }
      _report(
        WorkspaceDiagnostic(
          severity: DiagnosticSeverity.error,
          source: 'session',
          message:
              'Failed to list ACP sessions: ${_diagnosticFailureText(error)}',
        ),
      );
    }
    _publish(
      _current.copyWith(
        sessions: _summaries(),
        hasMoreSessions: _nextCursor != null,
      ),
    );
  }

  @override
  void activate(SessionId id) {
    if (!_handles.containsKey(id) || _current.activeSessionId == id) {
      return;
    }
    _publish(_current.copyWith(activeSessionId: id));
  }

  @override
  Future<void> setSessionPinned(SessionId id, bool pinned) async {
    final identity = _requireOrgIdentity('pin a session');
    final row = _summaries().where((row) => row.id == id).firstOrNull;
    if (row == null) {
      throw ClientWorkspaceException('Unknown session ${id.value}.');
    }
    final base =
        _orgEntries[id] ??
        SessionOrganizationEntry(identity: identity, sessionId: id);
    _putEntry(
      base.copyWith(
        pinned: pinned,
        snapshot: pinned
            ? SessionRowSnapshot(
                title: row.title,
                cwd: row.cwd,
                updatedAt: row.updatedAt,
              )
            : null,
        clearSnapshot: !pinned,
      ),
    );
    _syncOrganization(id);
    _publish(_current.copyWith(sessions: _summaries()));
    await _orgTail;
  }

  /// Идентичность агента для записи организации; без профиля —
  /// [ClientWorkspaceException]. Смена идентичности сбрасывает кэш записей.
  String _requireOrgIdentity(String action) {
    final identity = _current.profile?.id;
    if (identity == null) {
      throw ClientWorkspaceException(
        'Cannot $action: no agent connection profile.',
      );
    }
    if (_orgIdentity != identity) {
      _orgEntries.clear();
      _orgIdentity = identity;
    }
    return identity;
  }

  /// Каталог сессии [id] для by-id запроса: открытая, строка `session/list`
  /// или снимок закреплённой. Неизвестная — [ClientWorkspaceException]:
  /// `cwd` агент проверяет на абсолютность, подставлять его самим нельзя.
  String _cwdOf(SessionId id) {
    _syncActionsGeneration();
    final cwd =
        _handles[id]?.cwd ?? _listed[id]?.cwd ?? _entryOf(id)?.snapshot?.cwd;
    if (cwd == null || _tombstones.contains(id)) {
      throw ClientWorkspaceException('Unknown session ${id.value}.');
    }
    return _directory(_current.profile, cwd);
  }

  /// Ответ запроса принадлежит прежнему соединению или сессия удалена:
  /// результат не применяется (§9).
  bool _isStaleAction(SessionId id, int generation) {
    _syncActionsGeneration();
    return generation != _backend.generation || _tombstones.contains(id);
  }

  /// Debug-след by-id операции: `session.action.done` или
  /// `session.action.stale` (ответ прежнего поколения или удалённой сессии
  /// отброшен). Только `session_id`, поколение и операция, без заголовков и
  /// секретов (§16). Ожидаемое — не сбой, поэтому не диагностика, как и
  /// `session.load.stale`.
  void _logSessionAction(
    String event,
    String operation,
    SessionId id,
    int generation,
  ) {
    _logger
        .withCorrelation(sessionId: id.value, connectionGeneration: generation)
        .debug(event, context: {'operation': operation});
  }

  /// Диагностика сбоя by-id операции. `sessionBusy` — ожидаемый отказ,
  /// который хост показывает сам, шума в диагностике он не даёт.
  void _reportSessionAction(String operation, SessionId id, Object error) {
    if (error is SessionActionException && error.isBusy) {
      return;
    }
    final cause = error is SessionActionException
        ? (error.cause ?? error)
        : error;
    _report(
      WorkspaceDiagnostic(
        severity: DiagnosticSeverity.error,
        source: 'session',
        message:
            'Failed to $operation session ${id.value}: '
            '${_diagnosticFailureText(cause)}',
      ),
    );
  }

  @override
  Future<void> renameSession(SessionId id, String title) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty) {
      throw const ClientWorkspaceException(
        'A session title must not be empty.',
      );
    }
    final destination = _destination;
    final cwd = _cwdOf(id);
    final SessionActionReply reply;
    try {
      reply = await sessionOperations.rename(id, cwd: cwd, title: trimmed);
    } on SessionOperationUnsupportedException {
      rethrow;
    } on Object catch (error) {
      _reportSessionAction('rename', id, error);
      rethrow;
    }
    if (destination != _destination || _isStaleAction(id, reply.generation)) {
      _logSessionAction('session.action.stale', 'rename', id, reply.generation);
      return;
    }
    _logSessionAction('session.action.done', 'rename', id, reply.generation);
    // Не открытая сессия живого `session_info_update` не получит: заголовок
    // подменяется в той же строке списка, а следующий `session/list` его
    // согласует (D1, D14).
    final listed = _listed[id];
    if (listed != null) {
      _listed[id] = listed.copyWith(title: trimmed);
    }
    final entry = _entryOf(id);
    final snapshot = entry?.snapshot;
    if (entry != null &&
        entry.pinned &&
        snapshot != null &&
        !_handles.containsKey(id) &&
        listed == null) {
      _putEntry(
        entry.copyWith(
          snapshot: SessionRowSnapshot(
            title: trimmed,
            cwd: snapshot.cwd,
            updatedAt: snapshot.updatedAt,
          ),
        ),
      );
    }
    _publish(_current.copyWith(sessions: _summaries()));
  }

  @override
  Future<void> archiveSession(SessionId id, bool archived) async {
    final destination = _destination;
    final cwd = _cwdOf(id);
    final SessionArchiveResult result;
    try {
      result = await sessionOperations.archive(
        id,
        cwd: cwd,
        archived: archived,
      );
    } on Object catch (error) {
      _reportSessionAction('archive', id, error);
      rethrow;
    }
    if (destination != _destination) return;
    switch (result.target) {
      case SessionArchiveTarget.agent:
        if (_isStaleAction(id, result.generation)) {
          _logSessionAction(
            'session.action.stale',
            'archive',
            id,
            result.generation,
          );
          return;
        }
        _logSessionAction(
          'session.action.done',
          'archive',
          id,
          result.generation,
        );
        // Источник истины — агент: запись организации не трогается (D4).
        _agentArchived[id] = (value: archived, seq: ++_mutationSeq);
      case SessionArchiveTarget.clientLocal:
        final identity = _requireOrgIdentity('archive a session locally');
        _logSessionAction(
          'session.action.done',
          'archive',
          id,
          result.generation,
        );
        _putEntry(
          (_orgEntries[id] ??
                  SessionOrganizationEntry(identity: identity, sessionId: id))
              .copyWith(archivedLocal: archived),
        );
    }
    _syncOrganization(id);
    // Архив активной сессии снимает активную в состоянии kit (как
    // `deleteSession`): иначе хост сам показал бы стартовый экран, а
    // `WorkspaceRestorer.observe` записал бы архивную сессию активной в снимок
    // и после перезапуска она вернулась бы (change
    // `add-session-management-actions`, spec acp-client-kit «Архив активной
    // сессии снимает активную»; AGENTS.md клиента §8: хост только отображает).
    // Разархивирование и архив неактивной активную сессию не трогают.
    final clearsActive = archived && _current.activeSessionId == id;
    _publish(
      clearsActive
          ? _current.copyWith(activeSessionId: null, sessions: _summaries())
          : _current.copyWith(sessions: _summaries()),
    );
    await _orgTail;
  }

  @override
  Future<void> deleteSession(SessionId id) async {
    final destination = _destination;
    final cwd = _cwdOf(id);
    // Идентичность фиксируется ДО await: пока шёл запрос, профиль мог смениться,
    // и очистка хранилища по новой идентичности стёрла бы чужую запись.
    final identity = _orgIdentity ?? _current.profile?.id;
    final SessionActionReply reply;
    try {
      reply = await sessionOperations.delete(id, cwd: cwd);
    } on SessionOperationUnsupportedException {
      rethrow;
    } on Object catch (error) {
      _reportSessionAction('delete', id, error);
      rethrow;
    }
    if (destination != _destination) return;
    final stale = _isStaleAction(id, reply.generation);
    // Агент сессию уже удалил, поэтому персистентная очистка нужна и при
    // устаревшем ответе (прежнее поколение или параллельный delete): иначе
    // закрепление и запись снимка пережили бы удаление. Меняется только
    // состояние в памяти — оно уже принадлежит новому поколению (§9), поэтому
    // `_orgEntries` здесь не трогаем: строка в памяти относится к текущей
    // идентичности, а очищается хранилище прежней (идентичность взята до await).
    if (stale) {
      _logSessionAction('session.action.stale', 'delete', id, reply.generation);
      _restorer?.forget(id);
      final store = _organizationStore;
      if (store != null && identity != null) {
        _enqueueOrganization(() => store.remove(identity, id));
      }
      await _orgTail;
      return;
    }
    _logSessionAction('session.action.done', 'delete', id, reply.generation);
    _tombstones.add(id);
    // Снимок восстановления забывает id (D22): иначе строка из снимка
    // прошлого запуска вернулась бы призраком `notLoaded` после перезапуска.
    _restorer?.forget(id);
    _mutationSeq++;
    final handle = _handles.remove(id);
    _order.remove(id);
    _listed.remove(id);
    _unread.remove(id);
    _loading.remove(id);
    _pendingUsage.remove(id);
    _pendingBackground.remove(id);
    _pendingBackgroundBytes.remove(id);
    _ledgerFlights.remove(id);
    _agentArchived.remove(id);
    // Запись организации (закрепление, `archivedLocal`, снимок) стирается:
    // иначе закреплённая удалённая сессия вернулась бы строкой «not loaded».
    final store = _organizationStore;
    _orgEntries.remove(id);
    if (store != null && identity != null) {
      _enqueueOrganization(() => store.remove(identity, id));
    }
    _publish(
      _current.copyWith(
        activeSessionId: _current.activeSessionId == id
            ? null
            : _current.activeSessionId,
        sessions: _summaries(),
      ),
    );
    await handle?.close();
    await _orgTail;
  }

  /// Запись организации сессии в кэш и (через очередь) в хранилище; пустая
  /// запись удаляется.
  void _putEntry(SessionOrganizationEntry entry) {
    final store = _organizationStore;
    if (entry.isEmpty) {
      _orgEntries.remove(entry.sessionId);
      if (store != null) {
        _enqueueOrganization(
          () => store.remove(entry.identity, entry.sessionId),
        );
      }
      return;
    }
    _orgEntries[entry.sessionId] = entry;
    if (store != null) {
      _enqueueOrganization(() => store.put(entry));
    }
  }

  void _enqueueOrganization(Future<void> Function() operation) {
    _orgTail = _orgTail
        .then((_) => operation())
        .then<void>(
          (_) {},
          onError: (Object error) => _report(
            WorkspaceDiagnostic(
              severity: DiagnosticSeverity.error,
              source: 'session',
              message:
                  'Failed to save session organization: '
                  '${_diagnosticFailureText(error)}',
            ),
          ),
        );
  }

  /// Загружает организацию сессий идентичности текущего профиля до первой
  /// страницы списка: закреплённые строки «not loaded» должны попасть в тот
  /// же снимок состояния. Поздний результат прежней попытки ([request] не
  /// текущий) кэш не трогает (`AGENTS.md` §9).
  Future<void> _loadOrganization(int request) async {
    final identity = _current.profile?.id;
    if (identity == null) {
      return;
    }
    if (_orgIdentity != identity) {
      _orgEntries.clear();
      _orgIdentity = identity;
    }
    final store = _organizationStore;
    if (store == null) {
      return;
    }
    // После записей, поставленных в очередь раньше: загрузка не воскрешает
    // только что снятое закрепление.
    await _orgTail;
    final List<SessionOrganizationEntry> loaded;
    try {
      loaded = await store.load(identity);
    } on Object catch (error) {
      _report(
        WorkspaceDiagnostic(
          severity: DiagnosticSeverity.error,
          source: 'session',
          message:
              'Failed to load session organization: '
              '${_diagnosticFailureText(error)}',
        ),
      );
      return;
    }
    if (request != _listRequest || _orgIdentity != identity) {
      return;
    }
    for (final entry in loaded) {
      _orgEntries.putIfAbsent(entry.sessionId, () => entry);
    }
    for (final id in _handles.keys) {
      _syncOrganization(id);
    }
  }

  /// Запись организации, если она принадлежит текущему агенту.
  SessionOrganizationEntry? _entryOf(SessionId id, {String? identity}) =>
      _orgIdentity != null && _orgIdentity == (identity ?? _current.profile?.id)
      ? _orgEntries[id]
      : null;

  @override
  SessionOperationsProvider get sessionOperations {
    final cached = _operations;
    if (cached != null && _operationsProfile == _current.profile) {
      return cached;
    }
    _operationsProfile = _current.profile;
    return _operations = _DestinationOperations(
      this,
      _destination,
      _operationsResolver.resolve(_current.profile, _backend),
    );
  }

  /// Агент подтвердил `sessionActions` (D3): архив — его состояние, а не
  /// клиентское. Источник — возможности последнего `Ready` ([_capabilities]):
  /// они переживают обрыв и заменяются на следующем `Ready`, поэтому архив
  /// агента не откатывается к `archivedLocal` на время реконнекта.
  /// Живой набор `sessionOperations.capabilities` для этого не годится: без
  /// `Ready` он пуст.
  bool get _agentConfirmsSessionActions =>
      CodelabExtensions.parse(_capabilities.meta).sessionActions;

  /// Признак `archived` агента: из страницы `session/list`,
  /// `session_info_update` и ответа на `archive`; `null` — не присылал.
  bool? _agentArchivedFlag(SessionId id) {
    _syncActionsGeneration();
    return _agentArchived[id]?.value;
  }

  /// Новое поколение соединения — tombstone прежнего соединения не
  /// действует (список строится заново из `session/list`).
  void _syncActionsGeneration() {
    final generation = _backend.generation;
    if (generation == _actionsGeneration) {
      return;
    }
    _actionsGeneration = generation;
    _tombstones.clear();
  }

  bool _isPinned(SessionId id) => _entryOf(id)?.pinned ?? false;

  bool _isArchived(SessionId id) => resolveArchived(
    agentConfirmed: _agentConfirmsSessionActions,
    agentFlag: _agentArchivedFlag(id),
    archivedLocal: _entryOf(id)?.archivedLocal ?? false,
  );

  /// Переносит флаги организации в представление открытой сессии.
  void _syncOrganization(SessionId id) => _handles[id]?.applyOrganization(
    isPinned: _isPinned(id),
    isArchived: _isArchived(id),
    isUnread: _unread.contains(id),
    canRename: sessionOperations.capabilities.rename,
    canArchive: _canArchive,
  );

  /// Архив возможен только на `Ready` (D21): провайдер операций зовёт
  /// `_requireReady` до выбора агента или client-local пути, поэтому без
  /// соединения недоступен и локальный архив. Не константа.
  bool get _canArchive => _backend.connectionState is ClientConnectionReady;

  /// Пересчёт производных флагов всех открытых сессий: подтверждение агента
  /// и признаки меняются со сменой соединения, а не только сессии.
  void _syncAllOrganization() {
    for (final id in _handles.keys.toList()) {
      _syncOrganization(id);
    }
  }

  /// Активация сессии снимает «непрочитано» (D9): делается здесь, а не в
  /// `activate`, чтобы любой путь смены активной сессии (`newSession`,
  /// восстановление) был покрыт и снимок состояния вышел одной ревизией.
  WorkspaceState _withActiveRead(WorkspaceState next) {
    final active = next.activeSessionId;
    if (active == null || !_unread.remove(active)) {
      return next;
    }
    _syncOrganization(active);
    return next.copyWith(
      sessions: _summaries(projectDirectory: next.projectDirectory),
    );
  }

  @override
  Future<String?> restoreProject() async {
    final active = _restorer;
    final project = await active?.readProject();
    return identical(active, _restorer) ? project : null;
  }

  @override
  void startWithoutRestore() => _restorer?.skip();

  @override
  void selectProject(String path) {
    path = _directory(_current.profile, path);
    final changed = _current.projectDirectory != path;
    _publish(_current.copyWith(projectDirectory: path));
    // Агент уже работает: список нового проекта нужен сразу. Без агента его
    // запросит подключение (`ensureAgent` / `connect`) по `projectDirectory`
    // на момент запроса, поэтому A -> B -> A во время старта даёт один список.
    if (changed && !_disposed && _current.connection is Connected) {
      unawaited(_listFirstPage());
    }
  }

  @override
  Future<void> flushSnapshot() => _restorer?.flush() ?? Future<void>.value();

  /// Добавляет сессии снимка строками `notLoaded`, если их нет в списке.
  void _rememberSessions(List<SessionRef> sessions) {
    _syncActionsGeneration();
    for (final session in sessions) {
      if (!_handles.containsKey(session.id) &&
          !_tombstones.contains(session.id)) {
        _listed.putIfAbsent(
          session.id,
          () => SessionInfo(sessionId: session.id, cwd: session.cwd),
        );
      }
    }
    _publish(_current.copyWith(sessions: _summaries()));
  }

  Future<SessionHandle> _newSessionWithNotice(
    String cwd,
    String text, {
    required SessionRestoreReason reason,
  }) async {
    final handle = await newSession(cwd: cwd);
    _handles[handle.id]!.notify(
      NoticeItem(
        id: '${handle.id.value}/reconnected',
        kind: NoticeKind.reconnected,
        text: text,
        reason: reason,
      ),
    );
    return handle;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _attempt++;
    // Последняя запись снимка не теряется при закрытии хоста (design D6).
    try {
      await _retiring;
    } on Object {
      // _observeRetirement уже сообщает об ошибке. Остальные ресурсы
      // закрываем и при одновременном dispose и смене назначения.
    }
    await _restorer?.flush();
    // Последняя запись организации сессий тоже не теряется.
    await _orgTail;
    await _connectionSubscription.cancel();
    await _sessionSubscription.cancel();
    await _usageSubscription.cancel();
    await _backgroundSubscription.cancel();
    await protocolFrames.dispose();
    for (final handle in _handles.values) {
      await handle.close();
    }
    await _states.close();
    await _outcomes.close();
    await _diagnostics.close();
  }

  TransportResolver? _resolverFor(ConnectionProfile profile) {
    for (final resolver in _resolvers) {
      if (resolver.supports(profile)) {
        return resolver;
      }
    }
    return null;
  }

  /// Публикует сбой профиля без резолвера и возвращает исключение для
  /// вызывающего; транспорт не открывается.
  UnsupportedConnectionProfileException _rejectUnsupported(
    ConnectionProfile profile,
    String agentDirectory,
    String? projectDirectory,
  ) {
    final error = UnsupportedConnectionProfileException(profile);
    _publish(
      (profile.sameWorkspaceAs(_current.profile)
              ? _current
              : const WorkspaceState())
          .copyWith(
            connection: ConnectionView.failed(
              reason: ConnectionFailureReason.startFailed,
              message: error.message,
            ),
            profile: profile,
            agentDirectory: agentDirectory,
            projectDirectory: projectDirectory ?? _current.projectDirectory,
          ),
    );
    return error;
  }

  /// Принимает состояния соединения ядра и публикует их как вид соединения.
  ///
  /// Состояние ядра не несёт поколения, поэтому принадлежность определяется
  /// двумя признаками (§9, спецификация `acp-client-kit`, «Явный автомат
  /// соединения»):
  ///  * `_backendAttempt != _attempt` — транспорт текущей попытки бэкенду ещё
  ///    не передан (идёт `resolver.open` или он упал), любое состояние ядра —
  ///    хвост вытесненной попытки (`disconnect`/`connect`/`initialize` так же
  ///    затёрли бы сбой новой попытки, как `ready`/`fail`); оно отбрасывается
  ///    целиком независимо от [_transition];
  ///  * `_transition != none` — идёт явная попытка kit, которая уже отдала
  ///    транспорт: её исход публикует вызывающий (`_connect`/`_reconnect`,
  ///    [_publishFailure]), `ready`/`fail` не публикуются, а сбой ядра
  ///    запоминается в [_coreFailure]; промежуточные состояния проходят.
  /// Ветка «хост ведёт ядро сам» и `ConnectionLost` не затронуты:
  /// `_backendAttempt == _attempt` и `_transition == none`. Вдобавок ядро не
  /// делает переходов вытесненной попытке после замены транспорта
  /// (`AcpClientApplication._establishConnection`).
  void _handleConnectionState(ClientConnectionState connectionState) {
    if (_backendAttempt != _attempt) {
      return;
    }
    if (_transition != _Transition.none) {
      if (connectionState is ClientConnectionFailed) {
        _coreFailure = (
          generation: _backend.generation,
          failure: _viewFor(connectionState),
        );
      }
      if (connectionState is ClientConnectionReady ||
          connectionState is ClientConnectionFailed) {
        return;
      }
    }
    // Возможности агента берутся и из потока состояний: хост может вести
    // `AcpClientApplication` сам (прогон фикстур), без `connect` kit, а
    // объявление `usage` и `usageLedger` нужно операциям kit (D10).
    if (connectionState is ClientConnectionReady) {
      _capabilities = _capabilitiesOf(connectionState);
    }
    final wasConnected = _current.connection is Connected;
    final view = _viewFor(connectionState);
    // Сбой явного connect/reconnect сообщает вызывающий; здесь — только
    // неожиданная потеря установленного соединения. Она публикуется как
    // `ConnectionLost`, а не `ConnectionFailed` (design D1 change
    // `add-connection-and-error-states`).
    if (view is ConnectionFailed &&
        wasConnected &&
        _transition == _Transition.none) {
      _publishConnection(
        ConnectionView.lost(reason: view.reason, message: view.message),
      );
      _report(
        WorkspaceDiagnostic(
          severity: DiagnosticSeverity.error,
          source: 'transport',
          message: 'Connection to ACP agent lost: ${view.message}',
        ),
      );
      return;
    }
    _publishConnection(view);
  }

  /// Текст сбоя для записи диагностики ([WorkspaceDiagnostic]), а не для
  /// пользователя (design.md change `redesign-protocol-pane`, D3, «Текст
  /// ошибки агента»).
  ///
  /// Почему: `JsonRpcError.message` и `data` агента — payload (пути,
  /// фрагменты данных). При базовой `metadataOnly` диагностика несёт только
  /// метаданные (`describeFailureMetadata`), при `full` — замаскированный
  /// текст (`describeFailure`). Политику читает порт у ядра клиента — второго
  /// источника нет. Текст для пользователя (`PromptFailed.error`, заметка
  /// транскрипта, баннер) по-прежнему строит `describeFailure`.
  String _diagnosticFailureText(Object error) =>
      describeFailureForDiagnostic(error, _backend.protocolPayloads);

  /// Публикует диагностику после редакции секретов.
  void _report(WorkspaceDiagnostic diagnostic) {
    if (_diagnostics.isClosed) {
      return;
    }
    _diagnostics.add(
      WorkspaceDiagnostic(
        severity: diagnostic.severity,
        source: diagnostic.source,
        message: _redactor.redactText(diagnostic.message),
      ),
    );
  }

  /// Объявил ли агент текущего соединения `usage` (D3, D21 Т4).
  bool get _usageDeclared => CodelabExtensions.parse(_capabilities.meta).usage;

  /// Объявил ли агент текущего соединения `usageLedger` (D7, D10).
  bool get _ledgerDeclared =>
      CodelabExtensions.parse(_capabilities.meta).usageLedger;

  /// Новое соединение — новый агент: расход каждой открытой сессии
  /// сбрасывается, даже если сессию новое соединение не загрузило
  /// (`detached`). Сброс идёт здесь, по готовому `initialize` нового
  /// соединения, а не в `suspend()` начала `reconnect`: до замены транспорта
  /// старый агент ещё может прислать снимок (D21 Т2); дальше поколение
  /// снимка защищает от него в `UsageFold`.
  ///
  /// В окне до сброса (между новым соединением и готовым `initialize`) агент
  /// CodeLab снимков не шлёт — первый снимок идёт только после первого хода
  /// (Q7), поэтому там нечего терять. Ключи [_usageWarned] очищаются
  /// вместе со сбросом: набор не растёт за жизнь рабочего пространства, а
  /// новый агент снова вправе получить одну запись `usage.decode_failed`.
  void _resetUsage() {
    _usageWarned.clear();
    _ledgerWarned.clear();
    for (final handle in _handles.values) {
      handle.resetUsage();
      // Согласование `background` — свойство соединения: представления
      // пересобираются по новому (D14). Принятый вывод сохраняется.
      handle.refreshBackground();
    }
  }

  /// Уведомление `_codelab/background/output|exit` (D14, D17, D18): проверка
  /// формы, поколения и сессии, затем идемпотентное применение по `offset`.
  ///
  /// Во всех записях — только коды причин и счётчики, без текста вывода
  /// (`AGENTS.md` §16, D18).
  void _handleBackground(BackgroundNotification notification) {
    final log = _logger.withCorrelation(
      connectionGeneration: notification.generation,
    );
    // Кадры прежнего соединения ядро клиента отсеивает до маршрутизации;
    // здесь страховка от уведомления, пережившего замену транспорта.
    if (notification.generation != _backend.generation) {
      log.debug('background.dropped', context: {'reason': 'stale_generation'});
      return;
    }
    final event = _backgroundDecoder.decode(
      notification.method,
      notification.params,
      onReject: (reason) =>
          log.debug('background.dropped', context: {'reason': reason}),
    );
    if (event == null) {
      return;
    }
    final sessionId = SessionId(event.sessionId);
    final sessionLog = log.withCorrelation(
      sessionId: event.sessionId,
      connectionGeneration: notification.generation,
    );
    final handle = _handles[sessionId];
    if (handle == null) {
      if (_reloading.contains(sessionId)) {
        final waiting = _pendingBackground.putIfAbsent(sessionId, () => []);
        final cost = switch (event) {
          BackgroundOutputEvent(:final bytes) => bytes + _pendingEventCost,
          BackgroundExitEvent() => _pendingEventCost,
        };
        final used = _pendingBackgroundBytes[sessionId] ?? 0;
        if (used + cost <= _maxPendingBackgroundBytes) {
          _pendingBackgroundBytes[sessionId] = used + cost;
          waiting.add(event);
        } else {
          sessionLog.debug(
            'background.dropped',
            context: {'reason': 'pending_overflow'},
          );
        }
        return;
      }
      sessionLog.debug(
        'background.dropped',
        context: {'reason': 'unknown_session'},
      );
      return;
    }
    _deliverBackground(handle, event, sessionLog);
  }

  void _deliverBackground(
    _SessionHandle handle,
    BackgroundEvent event,
    Logger log,
  ) {
    final result = handle.applyBackground(event);
    if (result == BackgroundDelivery.applied) {
      return;
    }
    log.debug(
      'background.dropped',
      context: {
        'reason': switch (result) {
          BackgroundDelivery.duplicate => 'duplicate',
          BackgroundDelivery.afterExit => 'after_exit',
          BackgroundDelivery.unknownJob => 'unknown_job',
          BackgroundDelivery.applied => 'applied',
        },
        'job_id': event.jobId,
      },
    );
  }

  /// Снимок `_codelab/session/usage` (D7, D14, D21 Т4, Т5): разбор, свёртка
  /// по `seq` и поколению, одна ревизия `SessionView` на применённый снимок.
  void _handleUsage(UsageNotification notification) {
    final sessionId = notification.sessionId.value;
    final handle = _handles[notification.sessionId];
    // Поколение соединения снимка — в каждую запись kit (D14, §16).
    final log = _logger.withCorrelation(
      sessionId: sessionId,
      connectionGeneration: notification.generation,
    );
    final loading =
        handle == null && _reloading.contains(notification.sessionId);
    if (handle == null && !loading) {
      log.debug('usage.unknown_session');
      return;
    }
    final snapshot = _usageDecoder.decode(
      notification.params,
      onWarning: (field, reason) {
        if (_usageWarned.add('$sessionId|$field')) {
          log.warning(
            'usage.decode_failed',
            context: {'field': field, 'reason': reason},
          );
        }
      },
    );
    if (snapshot == null) {
      return;
    }
    if (handle == null) {
      // Загрузка идёт, сессии ещё нет: хранится последний снимок по `seq`.
      final waiting = _pendingUsage[notification.sessionId];
      if (waiting == null ||
          notification.generation > waiting.generation ||
          (notification.generation == waiting.generation &&
              snapshot.seq > waiting.snapshot.seq)) {
        _pendingUsage[notification.sessionId] = _PendingUsage(
          snapshot,
          notification.generation,
        );
      }
      return;
    }
    final lastSeq = handle.current.usage.lastSeq;
    if (!handle.applyUsage(snapshot, generation: notification.generation)) {
      log.debug(
        'usage.stale',
        context: {'seq': snapshot.seq, 'last_seq': lastSeq},
      );
    }
  }

  void _handleSession(AcpSession session) {
    if (_current.profile?.remoteCwd?.matches(session.cwd) == false) return;
    // Поздний кадр удалённой сессии не воскрешает её (tombstone).
    _syncActionsGeneration();
    if (_tombstones.contains(session.id)) {
      return;
    }
    final previous = _handles[session.id];
    final previousArchived = previous?._session.archived;
    final previousStatus = previous?.current.status;
    final previousTitle = previous?.title;
    final hadApprovals = previous?.current.pendingApprovals.isNotEmpty ?? false;
    // Реплей `session/load` — не новая работа агента, непрочитанным не
    // считается.
    final replaying = _reloading.contains(session.id);
    final handle = _track(session);
    // Признак архива из `session_info_update`: меняется только при смене
    // значения в самом AcpSession, иначе старое значение перебивало бы
    // свежий ответ на `archive` на любом следующем кадре.
    var archivedChanged = false;
    final archived = session.archived;
    if (archived != null &&
        archived != previousArchived &&
        _agentArchived[session.id]?.value != archived) {
      _agentArchived[session.id] = (value: archived, seq: ++_mutationSeq);
      archivedChanged = true;
      _syncOrganization(session.id);
    }
    var unreadChanged = false;
    if (previous != null &&
        !replaying &&
        _current.activeSessionId != session.id) {
      final now = handle.current;
      final wasBusy =
          previousStatus == SessionStatusView.running ||
          previousStatus == SessionStatusView.cancelling;
      final turnFinished =
          wasBusy &&
          (now.status == SessionStatusView.idle ||
              now.status == SessionStatusView.failed);
      final approvalAppeared = !hadApprovals && now.pendingApprovals.isNotEmpty;
      if ((turnFinished || approvalAppeared) && _unread.add(session.id)) {
        unreadChanged = true;
        _syncOrganization(session.id);
      }
    }
    if (unreadChanged ||
        archivedChanged ||
        previousStatus != handle.current.status ||
        previousTitle != handle.title) {
      _publish(_current.copyWith(sessions: _summaries()));
    }
  }

  /// Регистрирует сессию, если она новая, и возвращает её handle.
  _SessionHandle _track(AcpSession session) {
    final existing = _handles[session.id];
    final reloaded = _reloading.remove(session.id);
    if (existing != null) {
      if (reloaded) {
        existing.reload(session);
      } else {
        existing.update(session);
      }
      return existing;
    }
    final destination = _destination;
    final handle = _SessionHandle(
      session,
      backend: _backend,
      nextQueuedPromptId: () => 'queued-${_nextQueuedPromptId++}',
      onOutcome: (outcome) {
        if (destination == _destination && !_outcomes.isClosed) {
          _outcomes.add(outcome);
        }
      },
      onDiagnostic: (value) {
        if (destination == _destination) _report(value);
      },
      failureText: _diagnosticFailureText,
      isConnected: () => _current.connection is Connected,
      clock: clock,
      usageDeclared: () => _usageDeclared,
      ledgerDeclared: () => _ledgerDeclared,
      backgroundNegotiated: () => _backend.backgroundNegotiated,
      backgroundOutputInterval: _backgroundOutputInterval,
    );
    _handles[session.id] = handle;
    _order.insert(0, session.id);
    _syncOrganization(session.id);
    // Снимок `load`, пришедший до регистрации сессии (D10).
    final waiting = _pendingUsage.remove(session.id);
    if (waiting != null) {
      handle.applyUsage(waiting.snapshot, generation: waiting.generation);
    }
    // Догон вывода фоновых задач, пришедший до регистрации сессии (D14).
    final pendingBackground = _pendingBackground.remove(session.id);
    _pendingBackgroundBytes.remove(session.id);
    if (pendingBackground != null) {
      for (final event in pendingBackground) {
        _deliverBackground(
          handle,
          event,
          _logger.withCorrelation(sessionId: session.id.value),
        );
      }
    }
    return handle;
  }

  /// Строки списка: открытые сессии, затем неоткрытые из `session/list`,
  /// затем закреплённые из снимка, которых агент не вернул; сессия, которая
  /// есть в нескольких источниках, показывается один раз (открытая важнее
  /// списка, список важнее снимка).
  ///
  /// Заодно освежает снимки закреплённых сессий по живым данным (запись
  /// идёт только при изменении) — иначе «not loaded» после перезапуска
  /// показывала бы устаревший заголовок (D7). Закреплённые из снимка
  /// ограничены проектом [projectDirectory] (по умолчанию текущим): список
  /// агента тоже посчитан по его `cwd`.
  List<SessionSummaryView> _summaries({String? projectDirectory}) {
    final project = projectDirectory ?? _current.projectDirectory;
    SessionSummaryView row(
      SessionId id, {
      required String cwd,
      required SessionStatusView status,
      String? title,
      DateTime? updatedAt,
    }) => SessionSummaryView(
      id: id,
      cwd: cwd,
      status: status,
      title: title,
      updatedAt: updatedAt,
      isPinned: _isPinned(id),
      isArchived: _isArchived(id),
      isUnread: _unread.contains(id),
      canRename: sessionOperations.capabilities.rename,
      canArchive: _canArchive,
    );
    final rows = [
      for (final id in _order)
        row(
          id,
          cwd: _handles[id]!.cwd,
          status: _handles[id]!.current.status,
          title: _handles[id]!.title ?? _listed[id]?.title,
          updatedAt: _parseTime(_listed[id]?.updatedAt),
        ),
      for (final info in _listed.values)
        if (!_handles.containsKey(info.sessionId))
          row(
            info.sessionId,
            cwd: info.cwd,
            status: SessionStatusView.notLoaded,
            title: info.title,
            updatedAt: _parseTime(info.updatedAt),
          ),
    ];
    final shown = {for (final live in rows) live.id};
    for (final live in rows) {
      final entry = _entryOf(live.id);
      if (entry == null || !entry.pinned) {
        continue;
      }
      final snapshot = SessionRowSnapshot(
        title: live.title ?? entry.snapshot?.title,
        cwd: live.cwd,
        updatedAt: live.updatedAt ?? entry.snapshot?.updatedAt,
      );
      if (snapshot != entry.snapshot) {
        _putEntry(entry.copyWith(snapshot: snapshot));
      }
    }
    if (_orgIdentity != null && _orgIdentity == _current.profile?.id) {
      for (final entry in _orgEntries.values) {
        final snapshot = entry.snapshot;
        if (!entry.pinned ||
            snapshot == null ||
            shown.contains(entry.sessionId) ||
            (project != null && snapshot.cwd != project)) {
          continue;
        }
        rows.add(
          row(
            entry.sessionId,
            cwd: snapshot.cwd,
            status: SessionStatusView.notLoaded,
            title: snapshot.title,
            updatedAt: snapshot.updatedAt,
          ),
        );
      }
    }
    return rows;
  }

  static DateTime? _parseTime(String? value) =>
      value == null ? null : DateTime.tryParse(value);

  static AgentCapabilities _capabilitiesOf(ClientConnectionState state) =>
      switch (state) {
        ClientConnectionReady(:final capabilities) => capabilities,
        _ => const AgentCapabilities(),
      };

  ConnectionView _viewFor(ClientConnectionState connectionState) {
    final reconnecting = _transition == _Transition.reconnecting;
    return switch (connectionState) {
      ClientConnectionReady() => const ConnectionView.connected(),
      ClientConnectionFailed(:final reason, :final message) =>
        ConnectionView.failed(reason: reason, message: message),
      ClientConnectionDisconnected() ||
      ClientConnectionConnecting() ||
      ClientConnectionInitializing() when reconnecting => _current.connection,
      ClientConnectionDisconnected()
          when _transition == _Transition.connecting =>
        _current.connection,
      ClientConnectionDisconnected() => const ConnectionView.disconnected(),
      ClientConnectionConnecting() ||
      ClientConnectionInitializing() => const ConnectionView.connecting(),
    };
  }

  /// Ошибка явного подключения: если ядро объявило сбой этой попытки
  /// ([_coreFailure] на поколении выше [baseGeneration]), публикуется он, с
  /// причиной ядра; иначе (резолвер не открыл транспорт) — сбой запуска с
  /// сообщением [error]. Сбой вытесненной попытки сюда не попадает: поколение
  /// её сбоя не выше [baseGeneration].
  void _publishFailure(Object error, int baseGeneration) {
    final core = _coreFailure;
    if (core != null && core.generation > baseGeneration) {
      _publishConnection(core.failure);
      return;
    }
    _publishConnection(
      ConnectionView.failed(
        reason: ConnectionFailureReason.startFailed,
        // Текст для пользователя (баннер): `describeFailure` берёт сообщение
        // известных исключений и маскирует секреты в любом тексте, в том
        // числе в `toString()` прочего объекта (D3).
        message: describeFailure(error),
      ),
    );
  }

  void _publishConnection(ConnectionView connection) {
    // Согласованные расширения зависят от соединения: `canRename`/`canDelete`
    // и источник `isArchived` пересчитываются для уже открытых сессий.
    _syncAllOrganization();
    // Признаки строк (`canRename`/`canArchive`/`canDelete`) зависят от
    // соединения и у неоткрытых строк (D21): список пересчитывается на каждой
    // смене соединения, `_publish` сама отбрасывает неизменившееся состояние.
    _publish(_current.copyWith(connection: connection, sessions: _summaries()));
  }

  void _publish(WorkspaceState candidate) {
    final next = _withActiveRead(candidate);
    if (next == _current) {
      return;
    }
    _current = next;
    if (!_states.isClosed) {
      _states.add(next);
    }
    _restorer?.observe(next);
  }
}

/// Ожидающий регистрации сессии снимок usage с поколением соединения (D10).
final class _PendingUsage {
  const _PendingUsage(this.snapshot, this.generation);

  final UsageSnapshot snapshot;
  final int generation;
}

/// Запрос журнала usage в полёте и слитый следующий (D10).
final class _LedgerFlight {
  /// Ждущие слитые вызовы; `null` — следующего запроса нет.
  Completer<void>? queued;
  bool queuedRebuild = false;

  /// Эпоха журнала сессии и поколение соединения на момент последнего
  /// слитого вызова.
  int queuedEpoch = 0;
  int queuedGeneration = 0;
}

/// [RestoreHost] поверх закрытых операций рабочего пространства.
final class _RestoreHostAdapter implements RestoreHost {
  _RestoreHostAdapter(this._workspace);

  final DefaultClientWorkspace _workspace;

  @override
  WorkspaceState get current => _workspace.current;

  @override
  AgentCapabilities get capabilities => _workspace._capabilities;

  @override
  void rememberSessions(List<SessionRef> sessions) =>
      _workspace._rememberSessions(sessions);

  @override
  Future<SessionHandle> loadSession(SessionId id, {required String cwd}) =>
      _workspace.loadSession(id, cwd: cwd);

  @override
  void activate(SessionId id) => _workspace.activate(id);

  @override
  Future<SessionHandle> newSessionWithNotice(
    String cwd,
    String notice, {
    required SessionRestoreReason reason,
  }) => _workspace._newSessionWithNotice(cwd, notice, reason: reason);

  @override
  void report(WorkspaceDiagnostic diagnostic) => _workspace._report(diagnostic);

  @override
  String diagnosticFailureText(Object error) =>
      _workspace._diagnosticFailureText(error);
}

enum _Transition { none, connecting, reconnecting }

/// Внутренний сигнал: попытка вытеснена, пока `open` ещё шёл. Прерывает
/// `ReconnectCommand.transportFactory` до замены транспорта; наружу не
/// выходит — `reconnect` распознаёт устаревшую попытку по номеру.
final class _SupersededAttempt implements Exception {
  const _SupersededAttempt();
}

/// Связь открытой сессии с соединением агента.
enum _Link {
  /// Сессия работает в текущем соединении.
  attached,

  /// Идёт переподключение: сессия ждёт `session/load` в новом соединении.
  reattaching,

  /// Новое соединение сессию не знает.
  detached,
}

const _redactor = SecretRedactor();

final class _SessionHandle implements SessionHandle, PromptQueue {
  _SessionHandle(
    AcpSession session, {
    required AgentBackend backend,
    required String Function() nextQueuedPromptId,
    required void Function(PromptOutcome outcome) onOutcome,
    required void Function(WorkspaceDiagnostic diagnostic) onDiagnostic,
    required String Function(Object error) failureText,
    required bool Function() isConnected,
    required DateTime Function() clock,
    required bool Function() usageDeclared,
    required bool Function() ledgerDeclared,
    required bool Function() backgroundNegotiated,
    required Duration backgroundOutputInterval,
  }) : id = session.id,
       cwd = session.cwd,
       _session = session,
       _backend = backend,
       _nextQueuedPromptId = nextQueuedPromptId,
       _onOutcome = onOutcome,
       _onDiagnostic = onDiagnostic,
       _failureText = failureText,
       _isConnected = isConnected,
       _clock = clock,
       _usageDeclared = usageDeclared,
       _ledgerDeclared = ledgerDeclared,
       _backgroundWindowLength = backgroundOutputInterval,
       _background = BackgroundOutputs(negotiated: backgroundNegotiated),
       _usage = UsageFold.initial(declared: usageDeclared()) {
    _project(session);
    _current = _sessionFields(
      SessionView(
        revision: 0,
        status: SessionStatusView.idle,
        usage: _usage.view,
        usageLedger: ledgerBase(),
      ),
      session,
    );
  }

  @override
  final SessionId id;

  @override
  final String cwd;

  final AgentBackend _backend;
  final String Function() _nextQueuedPromptId;
  final void Function(PromptOutcome outcome) _onOutcome;
  final void Function(WorkspaceDiagnostic diagnostic) _onDiagnostic;

  /// Текст сбоя для диагностики по базовой политике payload (D3);
  /// `ClientWorkspace._diagnosticFailureText`.
  final String Function(Object error) _failureText;

  /// Установлено ли соединение рабочего пространства.
  ///
  /// Почему: ход, прерванный обрывом, завершается сбоем и освобождает
  /// сессию; без этой проверки очередь сразу уходила бы в оборванное
  /// соединение и срывалась, хотя должна дождаться переподключения
  /// (артборд States, «Detached session»; fix к change
  /// `add-connection-and-error-states`).
  final bool Function() _isConnected;
  final _views = StreamController<SessionView>.broadcast(sync: true);
  final _projector = TranscriptProjector();

  /// Часы и память строк панели Agents (D49 Т3, Т4): первое появление вызова
  /// и защёлка итога живут столько же, сколько сессия, и переживают
  /// `reload`, чтобы реплей не сдвигал время.
  final DateTime Function() _clock;
  final _rowMemory = SubagentRowMemory();
  late SessionView _current;
  AcpSession _session;

  /// Объявил ли агент текущего соединения `usage`: читается при каждом
  /// сбросе, потому что соединение меняется быстрее сессии.
  final bool Function() _usageDeclared;

  /// Объявил ли агент текущего соединения `usageLedger` (D7, D10).
  final bool Function() _ledgerDeclared;

  /// Состояние вывода фоновых задач сессии (D14, D17): владелец буферов;
  /// живёт, пока жива сессия в клиенте, и удаляется вместе с ней.
  final BackgroundOutputs _background;

  /// Окно публикации вывода фоновых задач (D17, правило STO D5): первое
  /// после паузы — сразу, остальные склеиваются до конца окна; `null` —
  /// окно закрыто. Отменяется в [close].
  Timer? _backgroundWindow;
  var _closed = false;

  /// Длина окна публикации вывода фоновых задач (по умолчанию число STO,
  /// Q22; задаёт `ClientWorkspace(backgroundOutputInterval:)`).
  final Duration _backgroundWindowLength;

  /// Номер «эпохи» журнала: растёт при сбросе (смена соединения,
  /// `session/load`). Ответ запроса, отправленного в прежней эпохе, не
  /// применяется (D10, §9).
  int ledgerEpoch = 0;

  /// Свёртка снимков расхода сессии (D8, D21 Т4); в `SessionView` попадает
  /// её `view`. Не выводится из `AcpSession`, поэтому `_sessionFields` поле
  /// `usage` не трогает.
  UsageFold _usage;

  @override
  SessionView get current => _current;

  /// Заголовок сессии в ядре клиента (`session_info_update`).
  String? get title => _session.title;

  @override
  Stream<SessionView> get view => _views.stream;

  @override
  PromptQueue get queue => this;

  @override
  List<QueuedPrompt> get items => _current.queue;

  /// Связь сессии с текущим соединением агента (design D5 change
  /// `add-session-list-and-reload`).
  _Link _link = _Link.attached;

  /// Уведомление о связи сессии с агентом: потеря связи ([_Link.detached])
  /// или новая сессия вместо невосстановленной.
  NoticeItem? _notice;

  /// Сколько элементов ходов было в транскрипте, когда пришло [_notice]:
  /// уведомление стоит на этом месте, а не в конце.
  ///
  /// Почему: транскрипт пересобирается из проекции ходов при каждой
  /// публикации, и уведомление, дописанное в конец, уезжало бы под ответы,
  /// пришедшие после него.
  int _noticeAt = 0;

  /// Занята ли сессия: идёт ход (в том числе с ожидающими одобрениями) или
  /// отмена ждёт ответа агента (design D4).
  bool get _isBusy => switch (_current.status) {
    SessionStatusView.running || SessionStatusView.cancelling => true,
    SessionStatusView.idle ||
    SessionStatusView.failed ||
    SessionStatusView.notLoaded ||
    SessionStatusView.detached => false,
  };

  /// Переподключение началось: промпты ставятся в очередь, она не сливается.
  void suspend() {
    if (_link == _Link.attached) {
      _link = _Link.reattaching;
    }
  }

  /// Новое соединение сессию не знает ([_Link.detached]).
  bool get isDetached => _link == _Link.detached;

  /// Сессия снова связана с агентом: очередь сливается, если сессия
  /// свободна.
  ///
  /// Из `detached` (загрузка по фокусу, D16) статус в представлении надо
  /// пересобрать: `reload` публикуется до этого вызова, пока связь ещё
  /// `detached`.
  void resume() {
    final wasDetached = _link == _Link.detached;
    _link = _Link.attached;
    _notice = null;
    if (wasDetached) {
      _publish(
        _sessionFields(
          _current.copyWith(revision: _current.revision + 1),
          _session,
        ),
      );
    }
    unawaited(_drainIfFree());
  }

  /// Новое соединение не знает сессию: статус `detached` и уведомление
  /// [text] в конце транскрипта; [reason] — типизированная причина, по
  /// которой хост строит текст на своём языке (D6 change
  /// `add-desktop-localization`, сценарий «Сессия не восстановлена после
  /// переподключения»).
  void detach(String text, SessionRestoreReason reason) {
    _link = _Link.detached;
    notify(
      NoticeItem(
        id: '${id.value}/detached',
        kind: NoticeKind.detached,
        text: text,
        reason: reason,
      ),
    );
  }

  /// Ставит [notice] в транскрипт после уже пришедших элементов ходов;
  /// элементы следующих ходов идут ниже него.
  void notify(NoticeItem notice) {
    _notice = notice;
    _noticeAt = _projector.items.length;
    _publish(
      _sessionFields(
        _current.copyWith(revision: _current.revision + 1),
        _session,
      ),
    );
  }

  void _requireOpen() {
    if (_closed) throw const ClientWorkspaceException('Session is closed.');
  }

  @override
  Future<PromptOutcome> send(String text) async {
    _requireOpen();
    if (_link == _Link.detached) {
      final error = ClientWorkspaceException(
        'Session ${id.value} is detached from the agent.',
      );
      final outcome = PromptFailed(id, error);
      // Оба места `Failed to send prompt` идут через метаданные (D3).
      _error('prompt', 'Failed to send prompt: ${_failureText(error)}');
      _onOutcome(outcome);
      return outcome;
    }
    if (_isBusy || _link == _Link.reattaching) {
      final item = QueuedPrompt(id: _nextQueuedPromptId(), text: text);
      _setQueue([..._current.queue, item]);
      return PromptQueued(id, item);
    }
    return _dispatch([ContentBlock.text(text: text)]);
  }

  @override
  Future<PromptOutcome> retry() async {
    _requireOpen();
    if (!_current.canRetry || _link != _Link.attached) {
      throw ClientWorkspaceException(
        'Session ${id.value} has no failed turn to retry.',
      );
    }
    return _dispatch(_session.turns.last.prompt);
  }

  @override
  Future<PromptTurn> cancel() async {
    _requireOpen();
    try {
      final turn = await _backend.cancelTurn(CancelTurnCommand(sessionId: id));
      _info('prompt', 'Cancelled prompt turn ${turn.id.value}.');
      return turn;
    } on Object catch (error) {
      _error('prompt', 'Failed to cancel prompt turn: ${_failureText(error)}');
      rethrow;
    }
  }

  @override
  Future<ApprovalRequest> respond(
    ApprovalRequestId approval,
    PermissionOptionId option,
  ) async {
    _requireOpen();
    try {
      final resolved = await _backend.respondToPermission(
        RespondToPermissionCommand.selected(
          sessionId: id,
          approvalId: approval,
          optionId: option,
        ),
      );
      _info(
        'approval',
        'Resolved approval ${resolved.id.value} (${resolved.status.name}).',
      );
      return resolved;
    } on Object catch (error) {
      _error(
        'approval',
        'Failed to respond to approval request: ${_failureText(error)}',
      );
      rethrow;
    }
  }

  @override
  Future<void> setConfigOption(String configId, String valueId) async {
    _requireOpen();
    if (_current.configOptionInFlight != null) {
      return;
    }
    _publish(
      _current.copyWith(
        revision: _current.revision + 1,
        configOptionInFlight: configId,
      ),
    );
    try {
      await _backend.setSessionConfigOption(
        SetSessionConfigOptionCommand(
          sessionId: id,
          configId: SessionConfigId(configId),
          value: SessionConfigValueId(valueId),
        ),
      );
      _clearConfigOptionInFlight();
      _info('session', 'Set config option $configId to $valueId.');
    } on Object catch (error) {
      _clearConfigOptionInFlight();
      _error(
        'session',
        'Failed to set config option $configId: ${_failureText(error)}',
      );
      rethrow;
    }
  }

  void _clearConfigOptionInFlight() => _publish(
    _current.copyWith(
      revision: _current.revision + 1,
      configOptionInFlight: null,
    ),
  );

  void _info(String source, String message) => _onDiagnostic(
    WorkspaceDiagnostic(
      severity: DiagnosticSeverity.info,
      source: source,
      message: message,
    ),
  );

  void _error(String source, String message) => _onDiagnostic(
    WorkspaceDiagnostic(
      severity: DiagnosticSeverity.error,
      source: source,
      message: message,
    ),
  );

  @override
  QueuedPrompt? remove(String itemId) {
    final item = _current.queue.where((q) => q.id == itemId).firstOrNull;
    if (item == null) {
      return null;
    }
    _setQueue([
      for (final queued in _current.queue)
        if (queued.id != itemId) queued,
    ]);
    return item;
  }

  @override
  Future<PromptOutcome?> sendNow(String itemId) async {
    _requireOpen();
    if (!_canDrain) {
      return null;
    }
    final item = remove(itemId);
    if (item == null) {
      return null;
    }
    return _dispatch([ContentBlock.text(text: item.text)]);
  }

  @override
  void clear() {
    if (_current.queue.isNotEmpty) {
      _setQueue(const []);
    }
  }

  /// Один `session/prompt`: исход публикуется в
  /// `ClientWorkspace.promptOutcomes`, затем, если сессия освободилась,
  /// уходит первый элемент очереди — и так, пока очередь не опустеет.
  ///
  /// Слив проверяет условие заново после каждого хода, а не реагирует на
  /// событие статуса: отправка из обработчика синхронного `sessionChanges`
  /// вызвала бы вложенную публикацию в тот же поток.
  Future<PromptOutcome> _dispatch(List<ContentBlock> prompt) async {
    PromptOutcome outcome;
    try {
      final turn = await _backend.sendPrompt(
        SendPromptCommand(sessionId: id, prompt: prompt),
      );
      outcome = PromptCompleted(id, turn);
      _info(
        'prompt',
        'Prompt completed with stopReason ${turn.stopReason?.name ?? 'unknown'}.',
      );
    } on Object catch (error) {
      outcome = PromptFailed(id, error);
      _error('prompt', 'Failed to send prompt: ${_failureText(error)}');
    }
    _onOutcome(outcome);
    await _drainIfFree();
    return outcome;
  }

  /// Можно ли отправлять из очереди: сессия свободна, связана с агентом,
  /// и соединение установлено. После переподключения очередь сливает
  /// `resume`, когда сессия загружена.
  bool get _canDrain =>
      !_closed && !_isBusy && _link == _Link.attached && _isConnected();

  Future<void> _drainIfFree() async {
    if (!_canDrain || _current.queue.isEmpty) {
      return;
    }
    final next = _current.queue.first;
    _setQueue(_current.queue.skip(1).toList());
    await _dispatch([ContentBlock.text(text: next.text)]);
  }

  /// Каждое изменение сессии в ядре — новое представление с `revision + 1`;
  /// повтор того же снимка (`identical`) — no-op.
  void update(AcpSession session) {
    if (identical(session, _session)) {
      return;
    }
    _session = session;
    _project(session);
    _publish(
      _sessionFields(
        _current.copyWith(revision: _current.revision + 1),
        session,
      ),
    );
  }

  /// Проецирует [session] в транскрипт вместе с выводом фоновых задач.
  ///
  /// Задачи синхронизируются с вызовами до проекции: проектор строит
  /// `ToolCallView.backgroundOutput` из опубликованного состояния (D17), а
  /// буферы существующих задач реплей `session/load` не трогает.
  void _project(AcpSession session) {
    _background.sync(session);
    _projector.apply(session, background: _background.projection);
  }

  /// Снимок после `session/load`: проекция транскрипта строится заново,
  /// очередь и флаги представления сохраняются (design D4).
  void reload(AcpSession session) {
    // `detached`-сессия, которую загружают по фокусу (D16), держит
    // уведомление до успеха: его снимает `resume`; при ошибке загрузки оно
    // остаётся прежним.
    if (_link != _Link.detached) {
      _notice = null;
    }
    _projector.reset();
    _session = session;
    _project(session);
    // Расход и журнал сброшены в начале загрузки ([beginLoad], D10): снимок
    // `load` мог прийти и быть применён до этого обновления.
    _publish(
      _sessionFields(
        _current.copyWith(revision: _current.revision + 1),
        session,
      ),
    );
  }

  /// Начало `session/load` этой сессии: расход и журнал usage — в исходное
  /// состояние (агент считает сумму заново, D8, D10); ревизия растёт, только
  /// если вид изменился.
  void beginLoad() => resetUsage();

  /// Сброс расхода и журнала при смене соединения или `session/load`
  /// (D21 Т2, Т4; change `add-usage-ledger`, D10); ревизия растёт, только если
  /// вид изменился.
  void resetUsage() {
    _usage = UsageFold.initial(declared: _usageDeclared());
    ledgerEpoch++;
    final next = _current.copyWith(
      usage: _usage.view,
      usageLedger: ledgerBase(),
    );
    if (next == _current) {
      return;
    }
    _publish(next.copyWith(revision: _current.revision + 1));
  }

  /// Состояние журнала без запросов: `idle` или `unavailable` по объявлению
  /// соединения.
  UsageLedgerState ledgerBase() => _ledgerDeclared()
      ? const UsageLedgerState.idle()
      : const UsageLedgerState.unavailable();

  /// Журнал, показанный последним (`loaded`, а при `loading` и `failed` —
  /// предыдущий), если был.
  UsageLedgerView? get ledgerView => switch (_current.usageLedger) {
    UsageLedgerLoaded(:final view) => view,
    UsageLedgerLoading(:final previous) => previous,
    UsageLedgerFailed(:final previous) => previous,
    _ => null,
  };

  /// Публикует [state] журнала одной ревизией.
  void setLedger(UsageLedgerState state) {
    if (state == _current.usageLedger) {
      return;
    }
    _publish(
      _current.copyWith(revision: _current.revision + 1, usageLedger: state),
    );
  }

  /// Применяет уведомление вывода фоновой задачи (D14, D17).
  ///
  /// Публикация — по правилу STO (D5): первое изменение после паузы уходит
  /// сразу и открывает окно, остальные публикуются одним разом в конце окна;
  /// `exit` — без ожидания окна. Публикация меняет только `revision` и
  /// транскрипт: статус, непрочитанность и снимок восстановления не
  /// затрагиваются, потому что вывод не идёт через `sessionChanges`.
  BackgroundDelivery applyBackground(BackgroundEvent event) {
    if (_closed) {
      return BackgroundDelivery.unknownJob;
    }
    final result = switch (event) {
      BackgroundOutputEvent() => _background.applyOutput(event),
      BackgroundExitEvent() => _background.applyExit(event),
    };
    if (result != BackgroundDelivery.applied) {
      return result;
    }
    if (event is BackgroundExitEvent) {
      _publishBackground();
    } else if (_backgroundWindow == null) {
      _publishBackground();
      _openBackgroundWindow();
    }
    return result;
  }

  void _openBackgroundWindow() {
    _backgroundWindow = Timer(_backgroundWindowLength, () {
      _backgroundWindow = null;
      if (_closed || !_background.hasPending) {
        return;
      }
      _publishBackground();
      // Публикация сама открывает следующее окно: не чаще раза за окно.
      _openBackgroundWindow();
    });
  }

  void _publishBackground() {
    if (!_background.publish()) {
      return;
    }
    _projector.apply(_session, background: _background.projection);
    _publish(
      _sessionFields(
        _current.copyWith(revision: _current.revision + 1),
        _session,
      ),
    );
  }

  /// Согласование `background` изменилось с новым соединением: проекция
  /// пересобирается; ревизия растёт, только если вид изменился.
  void refreshBackground() {
    final before = _projector.items;
    _projector.apply(_session, background: _background.projection);
    if (identical(before, _projector.items)) {
      return;
    }
    _publish(
      _sessionFields(
        _current.copyWith(revision: _current.revision + 1),
        _session,
      ),
    );
  }

  @override
  Future<void> stopBackgroundJob(ToolCallId toolCallId) async {
    _requireOpen();
    final jobId = _stoppableJobOf(toolCallId);
    if (jobId == null) {
      throw ClientWorkspaceException(
        'Background job of call ${toolCallId.value} cannot be stopped.',
      );
    }
    final BackgroundKillReply reply;
    try {
      reply = await _backend.requestKillBackgroundJob(
        sessionId: id,
        jobId: jobId,
      );
    } on Object catch (error) {
      _error(
        'background',
        'Failed to stop background job $jobId: ${_failureText(error)}',
      );
      rethrow;
    }
    // Итог остановки приходит уведомлением `exit` (D14); ответ нового
    // соединения на запрос старого сюда не доходит: ожидающий запрос
    // завершается ошибкой при замене транспорта.
    _info(
      'background',
      'Stopped background job $jobId (state: ${reply.state}).',
    );
  }

  /// `jobId` метки вызова [toolCallId], если `ToolCallView.canStopBackground`
  /// вызова истинно; иначе `null`.
  ///
  /// Почему по опубликованному виду: остановка предлагается тем же
  /// значением, что видит пользователь, — проверка не расходится с кнопкой
  /// (D17). Берётся последний вызов с таким id: после reconnect id
  /// нумеруются заново.
  String? _stoppableJobOf(ToolCallId toolCallId) {
    final view = _callViewOf(_current.transcript, toolCallId);
    if (view == null || !view.canStopBackground) {
      return null;
    }
    for (final turn in _session.turns.reversed) {
      final jobId = turn.toolCalls[toolCallId]?.backgroundMeta?['jobId'];
      if (jobId is String && jobId.isNotEmpty) {
        return jobId;
      }
    }
    return null;
  }

  /// Представление последнего вызова [toolCallId], в том числе вложенного в
  /// дерево вызовов потомков.
  ToolCallView? _callViewOf(List<TranscriptItem> items, ToolCallId toolCallId) {
    for (final item in items.reversed) {
      if (item is! ToolCallItem) {
        continue;
      }
      final nested = _callViewOf(item.children, toolCallId);
      if (nested != null) {
        return nested;
      }
      if (item.toolCallId == toolCallId) {
        return item.details;
      }
    }
    return null;
  }

  /// Применяет [snapshot] соединения поколения [generation]; `false` —
  /// дубль или опоздание, ревизия не растёт (D7, VIEW-6).
  bool applyUsage(UsageSnapshot snapshot, {required int generation}) {
    // Момент применения — по часам рабочего пространства (D9, «Часы»); у
    // снимка, отложенного до регистрации сессии, это время применения.
    final next = _usage.apply(
      snapshot,
      generation: generation,
      receivedAt: _clock(),
    );
    if (next == null) {
      return false;
    }
    _usage = next;
    _publish(
      _current.copyWith(revision: _current.revision + 1, usage: next.view),
    );
    return true;
  }

  /// [items] с [notice] на месте [_noticeAt]; проекция могла стать короче
  /// (например, после сброса), тогда уведомление — в конце.
  List<TranscriptItem> _withNotice(
    List<TranscriptItem> items,
    NoticeItem notice,
  ) {
    final at = _noticeAt.clamp(0, items.length);
    return List.unmodifiable([...items.take(at), notice, ...items.skip(at)]);
  }

  /// Поля представления, которые выводятся из снимка сессии ядра.
  SessionView _sessionFields(SessionView view, AcpSession session) {
    final status = _link == _Link.detached
        ? SessionStatusView.detached
        : SessionStatusView.of(session.status);
    final plan = planOf(session);
    return view.copyWith(
      status: status,
      canRetry: _canRetry(session, status),
      transcript: switch (_notice) {
        null => _projector.items,
        final notice => _withNotice(_projector.items, notice),
      },
      // Строки по проекции без уведомления: оно не вызов (D49 Т2).
      subagents: subagentRowsOf(
        session: session,
        transcript: _projector.items,
        plan: plan,
        memory: _rowMemory,
        clock: _clock,
      ),
      configOptions: [
        for (final option in session.configOptions ?? const [])
          ConfigOptionView.of(option),
      ],
      agentCommands: [
        for (final command in session.availableCommands)
          AgentCommandView.of(command),
      ],
      pendingApprovals: pendingApprovalViews(session),
      approvalWaits: approvalWaitViews(session),
      plan: plan,
    );
  }

  /// Правила повтора — spec `acp-client-kit` «Повтор сорвавшегося хода».
  bool _canRetry(AcpSession session, SessionStatusView status) {
    if (_link != _Link.attached ||
        status == SessionStatusView.running ||
        status == SessionStatusView.cancelling ||
        session.turns.isEmpty) {
      return false;
    }
    final last = session.turns.last;
    if (last.status != PromptTurnStatus.failed) {
      return false;
    }
    return switch (last.failure) {
      ConnectionLostPromptFailure() => false,
      AgentPromptFailure(retryable: false) => false,
      _ => true,
    };
  }

  void _setQueue(List<QueuedPrompt> queue) => _publish(
    _current.copyWith(
      revision: _current.revision + 1,
      queue: List.unmodifiable(queue),
    ),
  );

  /// Применяет флаги организации сессии (закрепление, архив, «непрочитано»),
  /// которые ведёт рабочее пространство. Публикует новую ревизию, только
  /// если что-то изменилось; `_sessionFields` флаги не трогает, поэтому
  /// стрим-обновления их не стирают.
  void applyOrganization({
    required bool isPinned,
    required bool isArchived,
    required bool isUnread,
    required bool canRename,
    required bool canArchive,
  }) {
    if (_current.isPinned == isPinned &&
        _current.canArchive == canArchive &&
        _current.isArchived == isArchived &&
        _current.isUnread == isUnread &&
        _current.canRename == canRename) {
      return;
    }
    _publish(
      _current.copyWith(
        revision: _current.revision + 1,
        isPinned: isPinned,
        isArchived: isArchived,
        isUnread: isUnread,
        canRename: canRename,
        canArchive: canArchive,
      ),
    );
  }

  void _publish(SessionView next) {
    _current = next;
    if (!_views.isClosed) {
      _views.add(next);
    }
  }

  /// Закрывает сессию в клиенте: отменяет окно публикации вывода фоновых
  /// задач (владелец таймера — эта сессия, `AGENTS.md` §9) и поток видов.
  Future<void> close() {
    _closed = true;
    _backgroundWindow?.cancel();
    _backgroundWindow = null;
    return _views.close();
  }
}

/// Поздний ответ `session/load` устарел: сессию удалили (tombstone) или
/// соединение сменилось (§9, D22).
///
/// Почему: это ожидаемая гонка с действием самого пользователя, а не сбой
/// загрузки; общий обработчик `_load` не должен публиковать для неё
/// error-диагностику (AGENTS.md §16). Вызывающий по-прежнему получает
/// [ClientWorkspaceException], подкласс приватен и нужен только `_load`.
class _StaleSessionLoadException extends ClientWorkspaceException {
  const _StaleSessionLoadException(super.message);
}

/// Ссылка на публичный провайдер не должна переживать назначение (D4).
/// Отдельно проверяем прямые вызовы хоста, минующие методы workspace.
final class _DestinationOperations implements SessionOperationsProvider {
  _DestinationOperations(this._workspace, this._destination, this._delegate);

  final DefaultClientWorkspace _workspace;
  final int _destination;
  final SessionOperationsProvider _delegate;

  @override
  ConnectionProfile? get profile => _delegate.profile;

  @override
  SessionOperationCapabilities get capabilities =>
      _destination == _workspace._destination
      ? _delegate.capabilities
      : SessionOperationCapabilities(
          generation: _workspace._backend.generation,
        );

  String? _check(String? path, [SessionId? id]) {
    if (_destination != _workspace._destination || _workspace._disposed) {
      throw const ClientWorkspaceException('Workspace changed.');
    }
    final target = _workspace.current.profile;
    final remote = target?.remoteCwd;
    if (remote == null) return path;
    if (id != null) _workspace._cwdOf(id);
    return _workspace._directory(target, path ?? remote.value);
  }

  @override
  Future<SessionListPage> list({String? cwd, String? cursor}) async {
    final page = await _delegate.list(cwd: _check(cwd), cursor: cursor);
    _check(cwd);
    final remote = _workspace.current.profile?.remoteCwd;
    if (remote == null) return page;
    return page.copyWith(
      sessions: page.sessions.where((s) => remote.matches(s.cwd)).toList(),
    );
  }

  @override
  Future<AcpSession> load(SessionId id, {required String cwd}) async =>
      _delegate.load(id, cwd: _check(cwd, id)!);

  @override
  Future<SessionActionReply> rename(
    SessionId id, {
    required String cwd,
    required String title,
  }) async => _delegate.rename(id, cwd: _check(cwd, id)!, title: title);

  @override
  Future<SessionArchiveResult> archive(
    SessionId id, {
    required String cwd,
    required bool archived,
  }) async => _delegate.archive(id, cwd: _check(cwd, id)!, archived: archived);

  @override
  Future<SessionActionReply> delete(
    SessionId id, {
    required String cwd,
  }) async => _delegate.delete(id, cwd: _check(cwd, id)!);
}
