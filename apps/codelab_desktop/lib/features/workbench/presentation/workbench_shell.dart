import 'dart:async';

import 'package:codelab_ui/codelab_ui.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../app/app_scope.dart';
import '../../../app/navigation/navigation_cubit.dart';
import '../../../app/navigation/settings_page.dart';
import 'workbench_focus.dart';
import '../../../l10n/l10n.dart';
import '../../project_files/presentation/project_files_pane.dart';
import '../../protocol/application/protocol_pane_cubit.dart';
import '../../protocol/application/protocol_pane_state.dart';
import '../../protocol/presentation/protocol_pane.dart';
import '../../terminal/application/terminal_tabs_cubit.dart';
import '../../terminal/presentation/terminal_pane.dart';
import '../../usage/presentation/workbench_usage_pane.dart';
import '../application/sessions_cubit.dart' show PendingRootSession;
import '../application/shell_cubit.dart';
import '../application/ui_mappers.dart'
    show connectionTooltipOf, sidebarProjectsOf;
import 'widgets/main_pane.dart';
import 'widgets/secret_migration_banner.dart';
import 'widgets/session_action_dialogs.dart';
import 'widgets/workbench_agents_pane.dart';

/// Рабочее место CodeLab: каркас из app bar, сайдбара по проектам, панели
/// сессии и дока панелей инструментов (`dart-agent-and-clients` §12.3 A13,
/// шаг 0; change `redesign-workbench-shell`).
///
/// Состояние читает из [CodeLabShellCubit], раскладку по ширине окна
/// выбирает [CodeLabWorkbenchLayout]; здесь — только сборка зон и привязка
/// колбэков.
class CodeLabShell extends StatelessWidget {
  const CodeLabShell({super.key});

  /// Панели дока, для которых есть данные (D5); остальные ждут своих change.
  ///
  /// Files вычисляется: он есть, только когда папка сессии на этой машине и
  /// хост привязал `ProjectFiles` (`CodeLabShellState.projectFilesAvailable`,
  /// design.md change `add-file-preview-and-tree`, D7). Недоступная панель
  /// остаётся в сохранённой раскладке и возвращается вместе с локальным
  /// профилем (spec agent-workbench-ui «Unavailable pane is hidden but kept in
  /// the layout»). Agents — тоже вычисляется: панель есть, пока у сессии в
  /// фокусе есть хотя бы одна строка субагента (`CodeLabShellState.
  /// agentsAvailable`, design.md change `add-subagents-and-tasks`, D49 Т11).
  /// Usage — тоже вычисляется: панель есть, пока у сессии в фокусе есть
  /// `usageLedger` или живые снимки usage (`CodeLabShellState.usageAvailable`,
  /// design.md change `add-desktop-usage-pane`, D1, D10).
  /// Terminal входит, только если на платформе есть PTY
  /// (`add-integrated-terminal`, D12): без него переключателя нет.
  static List<ToolPane> _availablePanesOf(
    CodeLabShellState state, {
    required bool terminal,
  }) => [
    if (state.projectFilesAvailable) ToolPane.files,
    ToolPane.plan,
    if (state.agentsAvailable) ToolPane.agents,
    if (state.usageAvailable) ToolPane.usage,
    ToolPane.protocol,
    if (terminal && !state.isRemote) ToolPane.terminal,
  ];

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<CodeLabShellCubit, CodeLabShellState>(
      builder: (context, state) {
        final cubit = context.read<CodeLabShellCubit>();
        final terminals = context.read<TerminalTabsCubit>();
        final layoutClass = CodeLabLayoutClass.ofContext(context);
        final availablePanes = _availablePanesOf(
          state,
          terminal: terminals.isSupported,
        );
        final openPanes = [
          for (final pane in state.openPanes)
            if (availablePanes.contains(pane)) pane,
        ];
        // В узких классах док выдвигается поверх ленты; скрытый док не значит
        // закрытые панели, поэтому переключатель сначала снова выдвигает
        // его, а подсвечен, только пока панель видна.
        final dockVisible =
            openPanes.isNotEmpty &&
            (layoutClass.dockAsColumn || state.dockOverlayOpen);

        // Панель закрывается, только если она видна и активна; иначе действие
        // её открывает (`togglePane`). Один обработчик на app bar и на
        // Cmd/Ctrl+Shift+I.
        void togglePane(ToolPane pane) {
          if (!availablePanes.contains(pane)) return;
          final opens =
              !(dockVisible &&
                  state.activePane == pane &&
                  openPanes.contains(pane));
          dockVisible ? cubit.togglePane(pane) : cubit.openPane(pane);
          // Открытие действием пользователя создаёт первую вкладку;
          // восстановленный док её не создаёт (D1).
          if (opens && pane == ToolPane.terminal) {
            unawaited(terminals.ensureTab());
          }
        }

        return CodeLabWorkbenchShortcuts(
          onOpenCommandPalette: cubit.openCommandPalette,
          onCancel: state.pendingRootSession != null
              ? cubit.cancelRootSession
              : state.isCommandPaletteOpen
              ? cubit.closeCommandPalette
              : (state.canCancel ? cubit.cancelTurn : null),
          // Привязано всегда: без проекта сочетание делает то же, что кнопка
          // «New session» сайдбара, — открывает выбор папки (правило
          // `require-project-folder`, D5; InfoBar экрана без проекта обещает
          // именно это, change `add-empty-project-screen`, D7а).
          // С проектом и без соединения оно стартует агента (D13).
          onNewSession: () => unawaited(cubit.createSession()),
          // Передаётся всегда: наличие цели проверяется при нажатии, иначе
          // привязка появлялась бы и пропадала с каждым снимком
          // (`fix-approval-focus`, D4, п. 1).
          onGoToApproval: cubit.goToApproval,
          // Ответ сочетанием (D14): кит сообщает только нажатие, решение —
          // application (`answerApprovalByShortcut`); видимость полосы
          // отвечает лента через ручку хоста, без неё — «не видна».
          clock: cubit.clock,
          onAnswerApproval: (kind, held) => cubit.answerApprovalByShortcut(
            kind,
            modifiersHeldFor: held,
            isVisible:
                WorkbenchFocus.maybeOf(context)?.approvalVisibility.isVisible ??
                (_, _) => false,
            visibilityDetail: (session, approval) =>
                WorkbenchFocus.maybeOf(
                  context,
                )?.approvalVisibility.check(session, approval).diagnostic ??
                'no_transcript',
          ),
          // Cmd/Ctrl+O — тот же системный выбор папки, что «Open folder…»
          // (D7 change `add-empty-project-screen`).
          onOpenFolder: () => unawaited(cubit.browseForProject()),
          onOpenSettings: () =>
              _openSettings(context, SettingsOpenSource.shortcut),
          onToggleFiles: state.projectFilesAvailable
              ? () => cubit.togglePane(ToolPane.files)
              : null,
          // Cmd/Ctrl+Shift+I — тот же переключатель, что у app bar (D11).
          onToggleProtocol: () => togglePane(ToolPane.protocol),
          onToggleSidebar: layoutClass.sidebarAsColumn
              ? cubit.toggleSidebarCollapsed
              : cubit.toggleSidebarOverlay,
          child: NavigationView(
            content: Stack(
              children: [
                _ResizableWorkbenchLayout(
                  sessionsPaneWidth: state.sessionsPaneWidth,
                  dockWidth: state.dockWidth,
                  onSessionsPaneResized: cubit.resizeSessionsPane,
                  onDockResized: cubit.resizeDock,
                  sidebarCollapsed: state.sidebarCollapsed,
                  sidebarOverlayOpen: state.sidebarOverlayOpen,
                  dockOverlayOpen: state.dockOverlayOpen,
                  onSidebarOverlayDismiss: cubit.closeSidebarOverlay,
                  onDockOverlayDismiss: cubit.dismissDockOverlay,
                  appBar: CodeLabAppBar(
                    title: 'CodeLab',
                    connectionStatus: state.connectionStatus,
                    // Обозначение клавиш выбирает каталог кита (D3, D4).
                    searchShortcutLabel: CodeLabShortcut
                        .commandPalette
                        .combos
                        .single
                        .compactFor(defaultTargetPlatform),
                    onSearch: cubit.openCommandPalette,
                    paneToggles: [
                      for (final pane in availablePanes)
                        CodeLabPaneToggle(
                          pane: pane,
                          selected:
                              dockVisible &&
                              state.activePane == pane &&
                              openPanes.contains(pane),
                        ),
                    ],
                    onPaneToggled: togglePane,
                    // Проекта нет и агент не запущен: бейдж говорит об этом, а не
                    // о статусе соединения (D8 `add-empty-project-screen`).
                    connectionLabel: state.awaitingProject
                        ? context.l10n.workbenchBadgeNoProject
                        : null,
                    connectionTooltip: state.awaitingProject
                        ? context.l10n.workbenchBadgeNoProjectTooltip
                        : connectionTooltipOf(
                            profileLabel: state.profileLabel,
                            transportLabel: state.transportLabel,
                            connectionDetail: state.connectionDetail,
                          ),
                    // Бейдж без «Connect» (D18): агент стартует сам; в
                    // `lost`/`failed` «Retry» делает то же, что кнопка баннера.
                    onRetry: () => unawaited(cubit.retryStart()),
                    onMenu: layoutClass.sidebarAsColumn
                        ? null
                        : cubit.toggleSidebarOverlay,
                  ),
                  sidebar: CodeLabSessionSidebar(
                    projects: sidebarProjectsOf(
                      selectedProjectPath: state.selectedProjectPath,
                      sessions: state.sessions,
                      recentProjects: state.recentProjects,
                      sessionFolders: state.sessionFolders,
                      l10n: context.l10n,
                    ),
                    activeSessionId: state.activeSessionId,
                    onSessionSelected: (id) {
                      cubit.selectSession(id);
                      cubit.closeSidebarOverlay();
                    },
                    onNewSession: () => unawaited(cubit.createSession()),
                    newSessionShortcut: CodeLabShortcut.newSession.combos.single
                        .compactFor(defaultTargetPlatform),
                    onProjectSelected: (path) =>
                        unawaited(cubit.selectProject(path)),
                    onLoadMore: state.hasMoreSessions
                        ? () => unawaited(cubit.loadMoreSessions())
                        : null,
                    onOpenFolder: () => unawaited(cubit.browseForProject()),
                    openFolderShortcut: CodeLabShortcut.openFolder.combos.single
                        .compactFor(defaultTargetPlatform),
                    onSettings: () =>
                        _openSettings(context, SettingsOpenSource.sidebar),
                    // Меню строки (change `add-session-management-actions`,
                    // D14): действия по id, без загрузки сессии. Доступность
                    // пунктов — признаки самой строки; хост её не вычисляет.
                    onSessionRename: (id) => unawaited(
                      showRenameSessionDialog(
                        context,
                        cubit: cubit,
                        sessionId: id,
                        currentTitle: _titleOfSession(state, id),
                      ),
                    ),
                    onSessionPinChanged: (id, pinned) =>
                        unawaited(cubit.setSessionPinned(id, pinned)),
                    onSessionArchiveChanged: (id, archived) =>
                        unawaited(cubit.setSessionArchived(id, archived)),
                    onSessionDelete: (id) => unawaited(
                      showDeleteSessionDialog(
                        context,
                        cubit: cubit,
                        sessionId: id,
                        title: _titleOfSession(state, id),
                      ),
                    ),
                  ),
                  sessionPane: WorkbenchMainPane(
                    state: state,
                    cubit: cubit,
                    // «Restart agent» — тот же единственный перезапуск с
                    // подтверждением при работе (D22); прежний агент
                    // закрывает резолвер (D6 change `add-embedded-agent-mode`).
                    secretMigrationBanner: SecretMigrationBanner(
                      onRestart: () => unawaited(cubit.restartAgent()),
                    ),
                  ),
                  dock: openPanes.isEmpty
                      ? null
                      : BlocBuilder<ProtocolPaneCubit, ProtocolPaneState>(
                          buildWhen: protocolActionsChanged,
                          builder: (context, protocol) => CodeLabToolDock(
                            active: state.activePane ?? openPanes.last,
                            onSelected: cubit.selectPane,
                            onClosed: cubit.closePane,
                            tabs: [
                              for (final pane in openPanes)
                                CodeLabDockTab(
                                  pane: pane,
                                  content: switch (pane) {
                                    ToolPane.files => const ProjectFilesPane(),
                                    ToolPane.agents =>
                                      const WorkbenchAgentsPane(),
                                    ToolPane.usage =>
                                      const WorkbenchUsagePane(),
                                    ToolPane.plan =>
                                      CodeLabProgressChecklist.list(
                                        entries: state.currentPlan ?? const [],
                                      ),
                                    ToolPane.terminal =>
                                      const WorkbenchTerminalPane(),
                                    ToolPane.protocol =>
                                      const WorkbenchProtocolPane(),
                                    _ => const SizedBox.shrink(),
                                  },
                                  // Действия вкладки Protocol — в строке
                                  // вкладок дока (D1).
                                  actions: pane == ToolPane.protocol
                                      ? protocolDockActionsOf(
                                          context,
                                          context.read<ProtocolPaneCubit>(),
                                          protocol,
                                        )
                                      : null,
                                ),
                            ],
                          ),
                        ),
                ),
                if (state.isCommandPaletteOpen)
                  _CommandPaletteOverlay(state: state, cubit: cubit),
                if (state.pendingRootSession case final pending?)
                  _RootSessionDialog(pending: pending, cubit: cubit),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Заголовок строки сессии [id] для диалогов меню; без строки — сам id.
String _titleOfSession(CodeLabShellState state, String id) {
  for (final row in state.sessions) {
    if (row.id == id) return row.title;
  }
  return id;
}

/// Открывает настройки: Cmd/Ctrl+, и кнопка «Settings» сайдбара.
///
/// Почему через `NavigationCubit`: переход — состояние приложения, а не
/// маршрут (design.md change `add-app-settings-shell`, D1). Открывается
/// последняя страница или «Connection»; при пустом наборе страниц вызов
/// ничего не делает (SETUP-17).
void _openSettings(BuildContext context, SettingsOpenSource source) {
  unawaited(
    codeLabDependenciesOf(context).navigationCubit.openSettings(source: source),
  );
}

/// «Configure connection» экрана подключения и баннера соединения: открывает
/// страницу «Connection» (design.md change `add-app-settings-shell`, D6;
/// вместо прежнего диалога подключения). [source] различает вход в журнале:
/// баннер (по умолчанию) или экран без проекта (`add-empty-project-screen`,
/// D5).
void openConnectionSettings(
  BuildContext context, {
  SettingsOpenSource source = SettingsOpenSource.banner,
}) {
  unawaited(
    codeLabDependenciesOf(context).navigationCubit.openSettings(
      page: SettingsPage.connection,
      source: source,
    ),
  );
}

/// Диалог подтверждения открытия сессии в корне диска (D24).
///
/// Почему: сессия в `/` даёт агенту весь диск; решение, что это опасно,
/// принимает `SessionsCubit` (`pendingRootSession`), а виджет только
/// показывает вопрос и возвращает ответ (AGENTS.md §10). Диалог рисуется по
/// состоянию, поэтому вытеснение новым действием фокуса закрывает его без
/// участия виджета.
class _RootSessionDialog extends StatelessWidget {
  const _RootSessionDialog({required this.pending, required this.cubit});

  final PendingRootSession pending;
  final CodeLabShellCubit cubit;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black.withAlpha(60),
        child: Center(
          child: ContentDialog(
            key: const ValueKey('root-session-dialog'),
            // Предупреждение безопасности (D14): текст сохраняет «весь диск» и
            // «всё равно»; путь — плейсхолдер.
            title: Text(context.l10n.workbenchRootSessionTitle),
            content: Text(context.l10n.workbenchRootSessionBody(pending.cwd)),
            actions: [
              FilledButton(
                key: const ValueKey('root-session-open'),
                onPressed: cubit.confirmRootSession,
                child: Text(context.l10n.commonOpen),
              ),
              Button(
                key: const ValueKey('root-session-cancel'),
                onPressed: cubit.cancelRootSession,
                child: Text(context.l10n.commonCancel),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CommandPaletteOverlay extends StatelessWidget {
  const _CommandPaletteOverlay({required this.state, required this.cubit});

  final CodeLabShellState state;
  final CodeLabShellCubit cubit;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black.withAlpha(60),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520, maxHeight: 480),
            child: CodeLabCommandPaletteSurface(
              actions: state.paletteActions,
              search: state.searchPalette,
              onActionSelected: (action) =>
                  selectPaletteCommand(context, cubit, action),
            ),
          ),
        ),
      ),
    );
  }
}

/// Routes a selected [CodeLabCommandAction] to the right cubit method — shared
/// by the `Ctrl/Cmd+K` overlay and the inline composer trigger so both
/// paths behave identically (see wire-command-palette/design.md).
///
/// `/logs` открывает панель Protocol дока ([CodeLabShellCubit.selectCommand]);
/// полноэкранный просмотр логов — кнопка Expand в этой панели (change
/// `redesign-workbench-shell`, D5).
void selectPaletteCommand(
  BuildContext context,
  CodeLabShellCubit cubit,
  CodeLabCommandAction action,
) {
  if (action.source == CodeLabCommandSource.agent) {
    cubit.insertAgentCommand(action);
    return;
  }
  cubit.selectCommand(action);
}

/// Tracks a live, ephemeral preview of the sidebar and dock widths while
/// the user is dragging a resize divider, so every pointer movement only
/// rebuilds this small wrapper — not the whole cubit-driven workbench tree —
/// and only commits to [CodeLabShellCubit] (a real Bloc emit) once the drag
/// gesture ends. See add-resizable-panels/design.md Risks.
class _ResizableWorkbenchLayout extends StatefulWidget {
  const _ResizableWorkbenchLayout({
    required this.sessionsPaneWidth,
    required this.dockWidth,
    required this.onSessionsPaneResized,
    required this.onDockResized,
    required this.sidebarCollapsed,
    required this.sidebarOverlayOpen,
    required this.dockOverlayOpen,
    required this.onSidebarOverlayDismiss,
    required this.onDockOverlayDismiss,
    required this.appBar,
    required this.sidebar,
    required this.sessionPane,
    required this.dock,
  });

  final double sessionsPaneWidth;
  final double dockWidth;
  final ValueChanged<double> onSessionsPaneResized;
  final ValueChanged<double> onDockResized;
  final bool sidebarCollapsed;
  final bool sidebarOverlayOpen;
  final bool dockOverlayOpen;
  final VoidCallback onSidebarOverlayDismiss;
  final VoidCallback onDockOverlayDismiss;
  final Widget appBar;
  final Widget sidebar;
  final Widget sessionPane;
  final Widget? dock;

  @override
  State<_ResizableWorkbenchLayout> createState() =>
      _ResizableWorkbenchLayoutState();
}

class _ResizableWorkbenchLayoutState extends State<_ResizableWorkbenchLayout> {
  late double _sessionsPaneWidth = widget.sessionsPaneWidth;
  late double _dockWidth = widget.dockWidth;

  @override
  void didUpdateWidget(covariant _ResizableWorkbenchLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sessionsPaneWidth != widget.sessionsPaneWidth) {
      _sessionsPaneWidth = widget.sessionsPaneWidth;
    }
    if (oldWidget.dockWidth != widget.dockWidth) {
      _dockWidth = widget.dockWidth;
    }
  }

  @override
  Widget build(BuildContext context) {
    return CodeLabWorkbenchLayout(
      appBar: widget.appBar,
      sidebar: widget.sidebar,
      sessionPane: widget.sessionPane,
      dock: widget.dock,
      sidebarWidth: _sessionsPaneWidth,
      dockWidth: _dockWidth,
      sidebarCollapsed: widget.sidebarCollapsed,
      sidebarOverlayOpen: widget.sidebarOverlayOpen,
      dockOverlayOpen: widget.dockOverlayOpen,
      onSidebarOverlayDismiss: widget.onSidebarOverlayDismiss,
      onDockOverlayDismiss: widget.onDockOverlayDismiss,
      onSidebarWidthChanged: (dx) => setState(() {
        _sessionsPaneWidth = (_sessionsPaneWidth + dx).clamp(
          kSessionsPaneMinWidth,
          kSessionsPaneMaxWidth,
        );
      }),
      onSidebarResizeEnd: () =>
          widget.onSessionsPaneResized(_sessionsPaneWidth),
      onDockWidthChanged: (dx) => setState(() {
        _dockWidth = (_dockWidth + dx).clamp(kDockMinWidth, kDockMaxWidth);
      }),
      onDockResizeEnd: () => widget.onDockResized(_dockWidth),
    );
  }
}
