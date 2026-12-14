import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

import '../connection/connection_profile.dart';
import '../background/background_output_models.dart';
import '../connection/connection_view.dart';
import '../queue/prompt_queue.dart';
import '../session/session_views.dart';
import '../session/subagent_rows.dart';
import '../transcript/transcript_item.dart';
import '../usage/usage_ledger_models.dart';
import '../usage/usage_models.dart';

part 'workspace_state.freezed.dart';

/// Снимок рабочего пространства: соединение, профиль, проект и сессии.
///
/// Почему: UI и CLI читают одно неизменяемое значение вместо нескольких
/// потоков ядра клиента (`09-10`, «Публичный API `codelab_client_core`»).
///
/// Для чего: публикуется `ClientWorkspace.state` при каждом изменении
/// соединения, списка сессий, статуса сессии или активной сессии.
///
/// Как использовать: подписаться на `ClientWorkspace.state` или прочитать
/// `ClientWorkspace.current`. [sessions] — список сайдбара проекта: сначала
/// сессии, открытые в этом запуске, от новой к старой, затем ещё не
/// открытые сессии агента из `session/list` в его порядке ([SessionStatusView.notLoaded]);
/// [hasMoreSessions] — у агента есть следующая страница
/// (`ClientWorkspace.loadMoreSessions`, design D3 change
/// `add-session-list-and-reload`).
@freezed
abstract class WorkspaceState with _$WorkspaceState {
  const factory WorkspaceState({
    @Default(ConnectionView.disconnected()) ConnectionView connection,
    ConnectionProfile? profile,
    String? projectDirectory,
    String? agentDirectory,
    @Default([]) List<SessionSummaryView> sessions,
    SessionId? activeSessionId,
    @Default(false) bool hasMoreSessions,
  }) = _WorkspaceState;
}

/// Строка списка сессий: id, рабочая папка, статус, заголовок и время
/// последнего изменения.
///
/// [title] — заголовок сессии в ядре клиента (`session_info_update`), а у
/// неоткрытой — из `session/list`; [updatedAt] — из `session/list`, если
/// агент его прислал.
@freezed
abstract class SessionSummaryView with _$SessionSummaryView {
  const factory SessionSummaryView({
    required SessionId id,
    required String cwd,
    required SessionStatusView status,
    String? title,
    DateTime? updatedAt,

    /// Организация сессии (change `add-session-management-actions`): те же
    /// признаки, что в [SessionView], но и для неоткрытых строк, у которых
    /// `SessionView` нет. Выводит их ядро клиента, хост только отображает.
    @Default(false) bool isPinned,
    @Default(false) bool isArchived,
    @Default(false) bool isUnread,

    /// Признаки меню строки (D21): равны `SessionView.can*` загруженной
    /// сессии, но есть и у неоткрытой строки. Ведёт рабочее пространство,
    /// пересчитывая при смене соединения; хост только отображает и
    /// `ClientWorkspace.sessionOperations` для меню не читает. Без `Ready`
    /// все три ложны (провайдер требует `Ready` и для client-local архива).
    @Default(false) bool canRename,
    @Default(false) bool canArchive,
  }) = _SessionSummaryView;

  const SessionSummaryView._();

  /// Удаление строки: то же правило, что у `SessionView.canDelete` — общая
  /// функция занятости [SessionStatusView.isBusy] (D21, D5).
  bool get canDelete => canRename && !status.isBusy;
}

/// Представление одной сессии для отображения.
///
/// Почему: UI сравнивает представления дёшево по [revision], а не обходом
/// полей (`09-10`, «Публичный API»).
///
/// Для чего: `SessionHandle.current` и поток `SessionHandle.view`.
@freezed
abstract class SessionView with _$SessionView {
  const SessionView._();

  const factory SessionView({
    required int revision,
    required SessionStatusView status,

    /// Транскрипт сессии; строит `TranscriptProjector` (design D5).
    @Default([]) List<TranscriptItem> transcript,

    /// Отложенные промпты сессии по порядку отправки (design D7).
    @Default([]) List<QueuedPrompt> queue,

    /// Опции конфигурации сессии; `configOptionInFlight` — `configId`
    /// запроса `session/set_config_option` в полёте (design D4).
    @Default([]) List<ConfigOptionView> configOptions,
    String? configOptionInFlight,

    /// Команды агента из последнего `available_commands_update`.
    @Default([]) List<AgentCommandView> agentCommands,

    /// Запросы `session/request_permission`, ждущие ответа пользователя.
    @Default([]) List<PendingApprovalView> pendingApprovals,

    /// Ожидания одобрений корня текущего хода (design.md change
    /// `fix-usage-pane-live-cards`, D3): хост вычитает их из Time. Список
    /// неизменяемый и сравнивается по значению.
    @Default(<ApprovalWaitView>[]) List<ApprovalWaitView> approvalWaits,

    /// План последнего `plan` сессии в порядке агента; каждое обновление
    /// заменяет его целиком (design.md change `add-codelab-cli`, D14).
    @Default([]) List<PlanEntryView> plan,

    /// Можно ли повторить последний ход через `SessionHandle.retry`: он
    /// сорвался не из-за потери соединения, агент не запретил повтор
    /// (`retryable: false`), а сессия свободна и связана с агентом
    /// (design D4 change `add-connection-and-error-states`). Соединение
    /// хост проверяет сам — оно в `WorkspaceState.connection`.
    @Default(false) bool canRetry,

    /// Строки панели Agents v1 (D33): вызовы `agent` сессии обходом
    /// транскрипта в глубину; пусто без субагентов и у стороннего агента.
    @Default(<SubagentRowView>[]) List<SubagentRowView> subagents,

    /// Расход сессии по снимкам `_codelab/session/usage` (change
    /// `add-usage-extension`, D8): без расширения агента — `unknown`, числа
    /// не рисуются. Единственное поле, которое не выводится из `AcpSession`:
    /// его ведёт `UsageFold`, а сбрасывают `session/load` и смена
    /// соединения.
    @Default(UsageView()) UsageView usage,

    /// Журнал usage сессии по запросу `_codelab/session/usage/ledger`
    /// (change `add-usage-ledger`, D10): `unavailable` — агент не объявил
    /// `usageLedger`, `idle` — не запрашивали или сброшен переподключением и
    /// `session/load`, затем `loading`, `loaded` или `failed`. Не выводится из
    /// `AcpSession`: состояние ведёт `ClientWorkspace.refreshUsageLedger`;
    /// со снимками `usage` kit журнал не складывает (хост сравнивает
    /// `view.seq` с `usage.lastSeq`).
    @Default(UsageLedgerState.unavailable()) UsageLedgerState usageLedger,

    /// Сессия закреплена на этом клиенте (`SessionOrganizationStore`, D4).
    /// Как и [usage], не выводится из `AcpSession`: ведёт ядро клиента, а
    /// `_sessionFields` поле не трогает.
    @Default(false) bool isPinned,

    /// Сессия архивная: признак агента при подтверждённом `sessionActions`,
    /// иначе client-local `archivedLocal` (D4; `resolveArchived`).
    @Default(false) bool isArchived,

    /// Фоновая сессия завершила ход или ждёт одобрения, а пользователь её ещё
    /// не открывал. Выводится в памяти из живого статуса, не персистится,
    /// активация снимает (D9).
    @Default(false) bool isUnread,

    /// Агент подтвердил `sessionActions` на текущем соединении: доступны
    /// переименование и (при свободной сессии) удаление по id (change
    /// `add-session-management-actions`, D3). Как и [isPinned], не выводится
    /// из `AcpSession`: ведёт рабочее пространство и пересчитывает при смене
    /// соединения для всех открытых сессий.
    @Default(false) bool canRename,

    /// Архив доступен на `Ready`: при подтверждённом `sessionActions` он идёт
    /// на агент, иначе деградирует к client-local `archivedLocal` (D4, D21).
    /// Не константа: провайдер операций зовёт `_requireReady` до выбора
    /// агента или клиента, поэтому без `Ready` архив невозможен и признак
    /// ложен. Выводит рабочее пространство, как и [canRename].
    @Default(false) bool canArchive,

    /// Вывод фоновых задач по `toolCallId` вызова `exec`, запустившего задачу
    /// (change `stream-background-job-output`, D14, D17): карточка находит
    /// своё представление по id вызова и `_meta` не разбирает. Вызова без
    /// источника вывода в карте нет. Как и [usage], не выводится из
    /// `AcpSession`: ведёт `BackgroundOutputs` сессии по уведомлениям агента.
    @Default(<ToolCallId, BackgroundOutputView>{})
    Map<ToolCallId, BackgroundOutputView> backgroundOutputs,
  }) = _SessionView;

  /// Удаление доступно при подтверждённом `sessionActions`, пока в сессии не
  /// идёт ход: занятую агент отклонит `sessionBusy` (D5), поэтому пункт не
  /// предлагается заранее. Сам отказ агента всё равно возвращается
  /// вызывающему (гонка с началом хода).
  bool get canDelete => canRename && !status.isBusy;

  /// Число строк [subagents] в состоянии [state] (счётчики заголовка панели).
  int subagentCount(SubagentRowState state) =>
      subagents.where((row) => row.state == state).length;
}

/// Статус сессии для UI и CLI.
///
/// Почему: `SessionLifecycleStatus` ядра различает ожидание одобрения и
/// ход, а для «занята ли сессия» это одно состояние (design D4).
///
/// Для чего: [running] — идёт ход, в том числе с ожидающими одобрениями;
/// [cancelling] — отмена отправлена, ход ждёт ответа агента; обе значат
/// «сессия занята»; [notLoaded] — сессия есть у агента (`session/list`), но
/// в этом запуске не открыта: у неё нет `SessionHandle`, открывает её
/// `ClientWorkspace.loadSession` (design D3 change
/// `add-session-list-and-reload`); [detached] — сессия была открыта, но
/// после переподключения новое соединение её не знает: промпты в неё не
/// отправляются, очередь не сливается (design D5).
enum SessionStatusView {
  idle,
  running,
  cancelling,
  failed,
  notLoaded,
  detached;

  /// Сессия занята ходом: [running] или [cancelling] (D4/D5). Единственная
  /// реализация правила занятости для `SessionView.canDelete` и
  /// `SessionSummaryView.canDelete` (D21): строки не расходятся с сессией.
  bool get isBusy => this == running || this == cancelling;

  /// Статус представления для статуса жизненного цикла ядра клиента.
  static SessionStatusView of(SessionLifecycleStatus status) =>
      switch (status) {
        SessionLifecycleStatus.idle ||
        SessionLifecycleStatus.active => SessionStatusView.idle,
        SessionLifecycleStatus.runningTurn ||
        SessionLifecycleStatus.awaitingApproval => SessionStatusView.running,
        SessionLifecycleStatus.cancellingTurn => SessionStatusView.cancelling,
        SessionLifecycleStatus.failed => SessionStatusView.failed,
      };
}
