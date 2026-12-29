import 'dart:async';
import 'dart:math' as math;

import 'package:codelab_ui/codelab_ui.dart';
import 'package:fluent_ui/fluent_ui.dart';

import '../../../../core/platform/link_policy.dart';
import '../../../../l10n/l10n.dart';
import '../../application/shell_cubit.dart';
import '../../application/ui_mappers.dart' show projectNameOf;
import '../workbench_shell.dart'
    show openConnectionSettings, selectPaletteCommand;
import '../workbench_focus.dart';
import 'open_project_screen.dart';
import 'provider_setup_banner.dart';

class WorkbenchMainPane extends StatelessWidget {
  const WorkbenchMainPane({
    required this.state,
    required this.cubit,
    this.secretMigrationBanner,
    super.key,
  });

  final CodeLabShellState state;
  final CodeLabShellCubit cubit;

  /// Предупреждение о секретах в файле конфига встроенного агента (D8
  /// change `add-config-literal-secrets-and-migrate`). Слот, а не прямое
  /// обращение к `SecretMigrationCubit`: панель остаётся зависимой только от
  /// фасада рабочего места, а предупреждение собирает `CodeLabShell`.
  final Widget? secretMigrationBanner;

  @override
  Widget build(BuildContext context) {
    // Hidden once every entry is completed, not shown as "All Done" — see
    // add-plan-progress-checklist/design.md, Decisions (we don't carry
    // Zed's transcript-snapshot-on-completion behavior, so keeping it
    // visible would mean it stays until manually dismissed).
    final plan = state.currentPlan;
    final activityBarSections = <CodeLabActivityBarSection>[
      // Пока в доке открыта панель Plan, сводка её дублирует и скрыта
      // (agent-workbench-ui «Чек-лист задач…», D27 change
      // `add-subagents-and-tasks`).
      if (plan != null &&
          !state.openPanes.contains(ToolPane.plan) &&
          plan.any((entry) => entry.status != CodeLabPlanEntryStatus.completed))
        CodeLabProgressChecklist.section(
          id: 'plan',
          entries: plan,
          onDismiss: cubit.dismissPlan,
        ),
      if (state.queuedPrompts.isNotEmpty)
        CodeLabPromptQueuePanel.section(
          id: 'queue',
          items: state.queuedPrompts,
          onEdit: cubit.editQueuedPrompt,
          onDelete: cubit.deleteQueuedPrompt,
          onSendNow: cubit.sendQueuedPromptNow,
          onClearAll: cubit.clearQueuedPrompts,
        ),
    ];

    // Пока соединение не установлено, пустая лента показывает стартовый экран
    // (агент стартует сам, D13, D18) или экран сбоя с «Retry»; пустая сессия
    // при соединении показывает пустую ленту с подсказкой (требование «Empty
    // session after connecting», change `redesign-transcript-rows`, D7).
    final showConnectionScreen =
        state.transcriptRows.isEmpty &&
        state.connectionStatus != CodeLabConnectionStatus.connected;
    final startFailed =
        state.connectionStatus == CodeLabConnectionStatus.failed ||
        state.connectionStatus == CodeLabConnectionStatus.lost;
    // Встроенный агент не открылся только из-за отсутствия провайдера: вместо
    // сырого текста проблем — понятная причина и «Add provider» (D26).
    final notice = state.connectionStatus == CodeLabConnectionStatus.failed
        ? state.providerSetupNotice
        : null;
    // Текст «нет провайдера» — текст app по каталогу; причина сбоя иначе
    // приходит из состояния готовой (ядро клиента или отказ app, D5).
    final connectionMessage = notice == null
        ? state.connectionMessage
        : context.l10n.workbenchNoProviderConfigured;
    final Widget content;
    if (showConnectionScreen) {
      content = startFailed
          ? _failureScreen(context, connectionMessage, notice)
          : _startScreen(context);
    } else {
      // Политику ссылок и изображений ответа агента принимает app (D2, D5,
      // D6): кит получает функции-решения и колбэки действий пользователя.
      content = CodeLabMarkdownScope(
        canOpenLink: isOpenableLink,
        // Устойчивые функции (tear-off метода Cubit и функции верхнего уровня):
        // смена ссылок на них перестраивала бы картинки в ленте (DSK-3).
        // `Future` от `openExternalLink` намеренно не ждём: клик — событие.
        onOpenLink: cubit.openExternalLink,
        canLoadImage: isLoadableImage,
        // Лимит тела, редиректы только на https и декодирование не больше
        // 1440×1440 (D6, R4) — за портом в графе; загрузка начинается только
        // после «Show image».
        imageFor: cubit.imageFor,
        shownImages: state.shownImages,
        onShowImage: cubit.showImage,
        onImageFailed: cubit.reportImageFailure,
        child: CodeLabTranscriptPanel(
          rows: state.transcriptRows,
          viewMode: state.viewMode,
          expansionOverrides: state.transcriptExpansion,
          showRequest: state.transcriptShowRequest,
          onShowRequestDone: cubit.finishTranscriptShow,
          onApprovalFocusReleased: WorkbenchFocus.maybeOf(
            context,
          )?.onApprovalFocusReleased,
          approvalVisibility: WorkbenchFocus.maybeOf(
            context,
          )?.approvalVisibility,
          onExpansionChanged: (change) =>
              cubit.setTranscriptRowExpanded(change.rowId, change.expanded),
          emptyLabel: state.activeSessionId == null
              ? context.l10n.workbenchTranscriptEmptyNoSession
              : context.l10n.workbenchTranscriptEmptySession,
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!showConnectionScreen) ...[
          _SessionHeader(state: state),
          const SizedBox(height: 12),
          // Пока виден экран подключения, состояние соединения показывает
          // он (design D6 change `add-connection-and-error-states`).
          if (_bannerStatusOf(state.connectionStatus) case final status?) ...[
            CodeLabConnectionBanner(
              status: status,
              message: connectionMessage,
              onReconnect: cubit.retryStart,
              reconnectLabel: context.l10n.commonRetry,
              onConfigureConnection: () => openConnectionSettings(context),
              extraAction: notice == null
                  ? null
                  : providerSetupAction(context, cubit, notice),
            ),
            const SizedBox(height: 12),
          ],
          if (state.isRemote &&
              state.connectionStatus == CodeLabConnectionStatus.connected &&
              connectionMessage != null)
            InfoBar(
              title: Text(connectionMessage),
              action: Button(
                onPressed: () => openConnectionSettings(context),
                child: Text(context.l10n.settingsPageConnectionTitle),
              ),
              severity: InfoBarSeverity.error,
            ),
          if (state.isRemote && cubit.sessionIdForPendingApproval != null)
            Text(context.l10n.shellRemoteApproval),
          ?secretMigrationBanner,
          // Платформа отказала открыть ссылку из ответа (D5).
          if (state.linkNote case final note?) ...[
            InfoBar(
              title: Text(switch (note) {
                ShellLinkNote.openFailed =>
                  context.l10n.workbenchLinkOpenFailed,
              }),
              severity: InfoBarSeverity.warning,
              onClose: cubit.dismissLinkNote,
            ),
            const SizedBox(height: 12),
          ],
        ],
        Expanded(
          child: _ContentWithActivityBar(
            content: content,
            activityBarSections: activityBarSections,
          ),
        ),
        const SizedBox(height: 12),
        CodeLabPromptComposer(
          key: ValueKey(state.workspaceRevision),
          textFocusNode: WorkbenchFocus.maybeOf(context)?.composerNode,
          enabled: state.isPromptEnabled,
          isSubmitting: state.isPromptSubmitting,
          canCancel: state.canCancel,
          initialPrompt: state.composerDraft,
          draftRevision: state.composerDraftRevision,
          onDraftPresenceChanged: cubit.reportDraft,
          onSubmit: cubit.submitPrompt,
          onCancel: cubit.cancelTurn,
          commandActions: state.paletteActions,
          search: state.searchPalette,
          onCommandSelected: (action) =>
              selectPaletteCommand(context, cubit, action),
          configOptions: state.configOptions,
          onConfigOptionSelected: cubit.setSessionConfigOption,
          isRespondingToConfigOption: state.isRespondingToConfigOption,
        ),
        // Строка статуса — только у показываемой сессии: композер виден и на
        // стартовом экране, где «usage» говорить не о чем (D23 Т1, D11).
        if (state.activeSessionId != null && state.statusBar != null) ...[
          const SizedBox(height: 6),
          CodeLabSessionStatusBar(
            data: state.statusBar!,
            // Клик открывает панель Usage только когда она доступна (D6, D10).
            onTap: state.usageAvailable ? cubit.openUsagePane : null,
          ),
        ],
      ],
    );
  }

  /// Экран сбоя старта (D18): причина, «Retry» (повторяет намерение, вызвавшее
  /// старт), «Configure connection» и при повторе `Failed again (n)`.
  Widget _failureScreen(
    BuildContext context,
    String? connectionMessage,
    ProviderSetupNotice? notice,
  ) {
    final repeat = state.connectionRepeat;
    final l10n = context.l10n;
    final reason = connectionMessage ?? l10n.workbenchConnectionStartFailed;
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SessionHeader(state: state),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: constraints.maxHeight > 180
                      ? constraints.maxHeight - 180
                      : 0,
                ),
                child: CodeLabConnectionScreen(
                  status: state.connectionStatus,
                  transportLabel: state.transportLabel,
                  profileLabel: state.profileLabel,
                  detail: state.connectionDetail,
                  // Причина сбоя видна и до первой записи ленты, а не только
                  // в баннере над ней.
                  description: repeat > 0
                      ? l10n.workbenchConnectionFailedAgain(reason, repeat)
                      : reason,
                  extraAction: notice == null
                      ? null
                      : providerSetupAction(context, cubit, notice),
                  // С «Add provider» третья кнопка перенесла бы ряд на вторую
                  // строку, а «Retry» после записи провайдера даёт баннер.
                  onReconnect: notice == null ? cubit.retryStart : null,
                  reconnectLabel: l10n.commonRetry,
                  onConfigureConnection: () => openConnectionSettings(context),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Стартовый экран без сессии в фокусе (D18): без проекта — «Open
  /// folder…», с проектом — «New session»; пока агент стартует — индикатор
  /// `Starting <profile>…`.
  Widget _startScreen(BuildContext context) {
    final l10n = context.l10n;
    final project = state.selectedProjectPath;
    final starting =
        state.connectionStatus == CodeLabConnectionStatus.connecting ||
        state.connectionStatus == CodeLabConnectionStatus.reconnecting;
    final busy = starting ? l10n.workbenchStarting(state.profileLabel) : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SessionHeader(state: state),
        Expanded(
          child: project == null
              ? WorkbenchOpenProjectScreen(state: state, cubit: cubit)
              : CodeLabStartScreen(
                  message: l10n.workbenchStartNewSessionIn(
                    projectNameOf(project),
                  ),
                  actionLabel: l10n.commonNewSession,
                  actionKey: const ValueKey('start-new-session'),
                  onAction: () => unawaited(cubit.createSession()),
                  busyLabel: busy,
                ),
        ),
      ],
    );
  }
}

/// Состояние баннера над непустой лентой; `null` — соединение в порядке или
/// ещё не устанавливалось (spec `agent-workbench-ui` «Connection banner
/// above a non-empty transcript»).
CodeLabConnectionBannerStatus? _bannerStatusOf(
  CodeLabConnectionStatus status,
) => switch (status) {
  CodeLabConnectionStatus.lost => CodeLabConnectionBannerStatus.lost,
  CodeLabConnectionStatus.failed => CodeLabConnectionBannerStatus.failed,
  CodeLabConnectionStatus.reconnecting =>
    CodeLabConnectionBannerStatus.reconnecting,
  CodeLabConnectionStatus.idle ||
  CodeLabConnectionStatus.connecting ||
  CodeLabConnectionStatus.connected ||
  CodeLabConnectionStatus.disconnected => null,
};

/// Делит высоту между лентой (или экраном подключения) и activity bar.
///
/// Почему: развёрнутый план вместе с очередью и композером с рядом чипов
/// настроек не помещался в низкое окно — колонка переполнялась, а лента
/// сжималась до нуля. Это нарушало требование `agent-workbench-ui` «Full
/// checklist has a bounded, independently scrollable height»: план не должен
/// выталкивать ленту и композер.
///
/// Для чего: activity bar получает не больше [_maxActivityBarShare] высоты
/// этой области и оставляет ленте хотя бы [_minContentHeight]; не
/// поместившееся содержимое activity bar прокручивается внутри неё.
///
/// Как использовать: [WorkbenchMainPane] кладёт виджет в `Expanded` между
/// панелью сессии и композером; при пустом [activityBarSections] вся высота
/// достаётся [content].
class _ContentWithActivityBar extends StatelessWidget {
  const _ContentWithActivityBar({
    required this.content,
    required this.activityBarSections,
  });

  /// Минимальная высота ленты: в ней должна оставаться видна хотя бы одна
  /// строка записи, иначе ход агента не видно совсем.
  static const double _minContentHeight = 64;

  /// Доля высоты, которую activity bar может занять в высоком окне.
  static const double _maxActivityBarShare = 0.5;

  static const double _gap = 12;

  final Widget content;
  final List<CodeLabActivityBarSection> activityBarSections;

  @override
  Widget build(BuildContext context) {
    // Структура одна и та же с activity bar и без неё: иначе появление плана
    // или очереди переносило бы ленту в другое место дерева, и она теряла бы
    // состояние прокрутки.
    return LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.maxHeight;
        final maxActivityBarHeight = math.max(
          0.0,
          math.min(
            height * _maxActivityBarShare,
            height - _minContentHeight - _gap,
          ),
        );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: content),
            if (activityBarSections.isNotEmpty) ...[
              const SizedBox(height: _gap),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxActivityBarHeight),
                // Своя прокрутка: в низком окне развёрнутый план выше
                // отведённой доли, и без неё колонка снова переполнилась бы.
                child: SingleChildScrollView(
                  child: CodeLabActivityBar(sections: activityBarSections),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Шапка панели сессии по состоянию рабочего места (change
/// `redesign-workbench-shell`, D7): название, папка проекта, режим.
class _SessionHeader extends StatelessWidget {
  const _SessionHeader({required this.state});

  final CodeLabShellState state;

  @override
  Widget build(BuildContext context) {
    // Подпись сессии — её `cwd`, а без него id; чип проекта только для пути.
    final detail = state.currentSessionDetail;
    final cwd =
        state.activeSessionId != null &&
            (detail.contains('/') || detail.contains(r'\'))
        ? detail
        : null;
    return CodeLabSessionPaneHeader(
      title: state.isRemote
          ? context.l10n.shellRemoteProject(
              state.selectedProjectPath ?? state.currentSessionLabel,
            )
          : state.currentSessionLabel,
      projectName: cwd == null ? null : projectNameOf(cwd),
      projectPath: cwd,
      mode: state.sessionMode,
      turnState: state.turnState,
    );
  }
}
