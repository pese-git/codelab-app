import 'dart:async';

import 'package:fluent_ui/fluent_ui.dart';

import '../atomics/atomics.dart';
import '../l10n/codelab_localizations.dart';
import '../l10n/strings.dart';

typedef CodeLabSessionSelected = void Function(String sessionId);

enum CodeLabSessionStatus {
  idle,
  running,
  awaitingApproval,
  completed,
  failed,
  cancelled,

  /// Сессия есть у агента (`session/list`), но в этом запуске не открыта;
  /// выбор строки загружает её (change `add-session-list-and-reload`, D7).
  notLoaded,

  /// Сессия была открыта, но после переподключения агент её не знает.
  detached,
}

class CodeLabSessionListItem {
  const CodeLabSessionListItem({
    required this.id,
    required this.title,
    required this.status,
    this.subtitle,
    this.updatedLabel,
    this.pinned = false,
    this.archived = false,
    this.unread = false,
    this.canRename = false,
    this.canArchive = false,
    this.canDelete = false,
  });

  final String id;
  final String title;
  final CodeLabSessionStatus status;

  /// Организация строки (change `add-session-management-actions`): виджет её
  /// только рисует и ничего не выводит сам — признаки и порядок даёт хост из
  /// `SessionView`/`SessionSummaryView` ядра клиента (D4, D9, D21).
  ///
  /// [pinned] — иконка закрепления `session-row-pinned`; [unread] — точка
  /// `session-row-unread`; [archived] — строка из представления «Archived»
  /// (пункт меню читается `Unarchive`).
  final bool pinned;
  final bool archived;
  final bool unread;

  /// Доступность пунктов меню строки `Rename`/`Archive`/`Delete` — признаки
  /// самой строки (D21). `Pin` доступен всегда.
  final bool canRename;
  final bool canArchive;
  final bool canDelete;

  /// Вторая строка (обычно `cwd`); в сайдбаре по проектам — подсказка строки,
  /// проект и так виден заголовком группы.
  final String? subtitle;
  final String? updatedLabel;
}

/// Недавний проект для UI — уже без времени открытия: порядок по свежести
/// применяет app до передачи списка (add-open-project-picker/design.md,
/// Decision 5). Из него app строит свёрнутые группы [CodeLabSidebarProject].
class CodeLabRecentProject {
  const CodeLabRecentProject({required this.path});

  final String path;

  @override
  bool operator ==(Object other) =>
      other is CodeLabRecentProject && other.path == path;

  @override
  int get hashCode => path.hashCode;
}

/// Группа проекта в сайдбаре.
///
/// [current] — выбранный проект: группа раскрыта и содержит [sessions];
/// остальные группы — недавние проекты без сессий, их выбор переключает
/// проект (change `redesign-workbench-shell`, D4).
class CodeLabSidebarProject {
  const CodeLabSidebarProject({
    required this.path,
    required this.name,
    this.current = false,
    this.expanded = false,
    this.sessions = const [],
    this.archivedSessions = const [],
  });

  /// Полный путь папки — идентификатор группы и подсказка заголовка.
  final String path;

  /// Имя папки — заголовок группы.
  final String name;
  final bool current;

  /// Группа раскрыта, хотя она не выбранная (Q23 change
  /// `require-project-folder`): в ней сессия, которая идёт, ждёт одобрения или
  /// упала. Параметр без логики — решение принимает хост.
  final bool expanded;
  final List<CodeLabSessionListItem> sessions;

  /// Архивные сессии группы: показываются отдельным представлением
  /// «Archived» (`session-archived-view`), в [sessions] их нет (хост делит
  /// список; `add-session-management-actions`, D4).
  final List<CodeLabSessionListItem> archivedSessions;
}

/// Сайдбар сессий по проектам.
///
/// Почему: прежний сайдбар был плоским списком под выпадающим выбором
/// проекта с полными путями; макет (артборд Main, A13 шаг 0) группирует
/// сессии по проектам и ставит New session, поиск, Open folder и Settings в
/// сам сайдбар (change `redesign-workbench-shell`, D3, D4).
///
/// Для чего: организм в визуальном языке `NavigationPane` без самого
/// `NavigationView` — тот владеет телом страницы и переключается по своим
/// порогам (D3). Фильтр по названию — временное состояние окна, поэтому
/// живёт в виджете.
///
/// Как использовать: хост передаёт [projects], активную сессию и колбэки.
/// [onLoadMore] — `null`, если у текущего проекта больше нет страниц
/// `session/list`. При ширине меньше [compactThreshold] сайдбар рисует только
/// иконки (свёрнутый режим по Cmd/Ctrl+B).
class CodeLabSessionSidebar extends StatefulWidget {
  const CodeLabSessionSidebar({
    required this.projects,
    required this.onSessionSelected,
    this.activeSessionId,
    this.onNewSession,
    this.newSessionShortcut = 'Ctrl+N',
    this.onProjectSelected,
    this.onLoadMore,
    this.onOpenFolder,
    this.openFolderShortcut,
    this.onSettings,
    this.emptyLabel,
    this.noProjectsLabel,
    this.onSessionRename,
    this.onSessionPinChanged,
    this.onSessionArchiveChanged,
    this.onSessionDelete,
    super.key,
  });

  static const compactThreshold = 120.0;
  static const filterKey = ValueKey('sidebar-filter');
  static const newSessionKey = ValueKey('new-session-button');
  static const loadMoreKey = ValueKey('sessions-load-more');
  static const openFolderKey = ValueKey('sidebar-open-folder');
  static const settingsKey = ValueKey('sidebar-settings');

  /// Ключ заголовка группы проекта (A13, шаг 8).
  static ValueKey<String> projectKey(String name) =>
      ValueKey('sidebar-project-$name');

  static ValueKey<String> sessionKey(String id) => ValueKey('session-$id');

  /// Кнопка `…` строки сессии (одинаковый ключ у всех строк: искать внутри
  /// [sessionKey]) и пункты её меню (`add-session-management-actions`, D14).
  static const rowActionsKey = ValueKey('session-row-actions');

  /// Обёртка кнопки `…`: стабильное сопоставление элемента при смене соседей
  /// строки (бейдж статуса, точка «непрочитано»), чтобы фокус кнопки не терялся.
  static const rowActionsSlotKey = ValueKey('session-row-actions-slot');
  static const actionRenameKey = ValueKey('session-action-rename');
  static const actionPinKey = ValueKey('session-action-pin');
  static const actionArchiveKey = ValueKey('session-action-archive');
  static const actionDeleteKey = ValueKey('session-action-delete');

  /// Признаки строки и представление «Archived».
  static const rowPinnedKey = ValueKey('session-row-pinned');
  static const rowUnreadKey = ValueKey('session-row-unread');
  static const archivedToggleKey = ValueKey('session-archived-toggle');
  static const archivedViewKey = ValueKey('session-archived-view');

  final List<CodeLabSidebarProject> projects;
  final String? activeSessionId;
  final CodeLabSessionSelected onSessionSelected;
  final VoidCallback? onNewSession;
  final String newSessionShortcut;

  /// Выбор другого проекта по его пути.
  final ValueChanged<String>? onProjectSelected;

  /// Подгрузка следующей страницы сессий текущего проекта; `null` — страниц
  /// больше нет (design D7 change `add-session-list-and-reload`).
  final VoidCallback? onLoadMore;
  final VoidCallback? onOpenFolder;

  /// Подсказка сочетания «Open folder…» справа от подписи (`Ctrl+O`, `⌘O`);
  /// `null` — без подсказки. В компактном виде не показывается (D9 change
  /// `add-empty-project-screen`).
  final String? openFolderShortcut;
  final VoidCallback? onSettings;

  /// Текст проекта без сессий; `null` — текст кита («No sessions yet»,
  /// `add-desktop-localization`, D4).
  final String? emptyLabel;

  /// Подпись пустого списка проектов; `null` — текст кита («No recent
  /// projects yet.», `add-empty-project-screen`, D9, D11).
  final String? noProjectsLabel;

  /// Действия меню строки (`add-session-management-actions`, D14): работают
  /// по `sessionId` и НЕ выбирают строку. Пункт показывается, если колбэк
  /// задан и признак строки (`canRename`/`canArchive`/`canDelete`) истинен;
  /// `Pin` — всегда, когда задан [onSessionPinChanged]. Решения («можно ли»,
  /// подтверждение удаления, исполнение) принимает хост, виджет только
  /// сообщает выбор.
  final CodeLabSessionSelected? onSessionRename;
  final void Function(String sessionId, bool pinned)? onSessionPinChanged;
  final void Function(String sessionId, bool archived)? onSessionArchiveChanged;
  final CodeLabSessionSelected? onSessionDelete;

  @override
  State<CodeLabSessionSidebar> createState() => _CodeLabSessionSidebarState();
}

class _CodeLabSessionSidebarState extends State<CodeLabSessionSidebar> {
  final _filter = TextEditingController();

  /// Текущий проект можно свернуть вручную; выбор другого проекта раскрывает
  /// новый текущий заново.
  bool _currentCollapsed = false;
  String? _currentPath;

  /// Показано представление «Archived» вместо основного списка: временное
  /// состояние окна, как и фильтр; решения о том, что архивно, у хоста.
  bool _showArchived = false;

  @override
  void initState() {
    super.initState();
    _filter.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.projects.where((p) => p.current).firstOrNull;
    if (current?.path != _currentPath) {
      _currentPath = current?.path;
      _currentCollapsed = false;
      _showArchived = false;
    }
    final theme = FluentTheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.resources.cardBackgroundFillColorDefault,
        border: Border.all(color: theme.resources.cardStrokeColorDefault),
        borderRadius: BorderRadius.circular(6),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) =>
            constraints.maxWidth < CodeLabSessionSidebar.compactThreshold
            ? _buildCompact(current)
            : _buildOpen(current),
      ),
    );
  }

  Widget _buildOpen(CodeLabSidebarProject? current) {
    final strings = codeLabStringsOf(context);
    final query = _filter.text.trim().toLowerCase();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
          child: _PaneRow(
            key: CodeLabSessionSidebar.newSessionKey,
            icon: FluentIcons.add,
            label: strings.codeLabSidebarNewSession,
            trailing: widget.newSessionShortcut,
            onPressed: widget.onNewSession,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
          child: TextBox(
            key: CodeLabSessionSidebar.filterKey,
            controller: _filter,
            placeholder: strings.codeLabSidebarSearchSessions,
            suffix: const Padding(
              padding: EdgeInsets.only(right: 8),
              child: Icon(FluentIcons.search, size: 12),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 12, 4),
          child: CodeLabText(
            strings.codeLabSidebarProjects,
            role: CodeLabTextRole.strong,
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
            children: [
              if (widget.projects.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
                  child: CodeLabText(
                    widget.noProjectsLabel ??
                        strings.codeLabSidebarNoRecentProjects,
                    role: CodeLabTextRole.caption,
                  ),
                ),
              for (final project in widget.projects)
                ..._projectGroup(project, query),
              // «Open folder…» — продолжение группы «Projects», а не нижней
              // колонки рядом с «Settings» (кадр 11a; D9 change
              // `add-empty-project-screen`).
              _PaneRow(
                key: CodeLabSessionSidebar.openFolderKey,
                icon: FluentIcons.open_folder_horizontal,
                label: strings.codeLabSidebarOpenFolder,
                trailing: widget.openFolderShortcut,
                onPressed: widget.onOpenFolder,
              ),
            ],
          ),
        ),
        const Divider(),
        Padding(
          padding: const EdgeInsets.all(6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _PaneRow(
                key: CodeLabSessionSidebar.settingsKey,
                icon: FluentIcons.settings,
                label: strings.codeLabSidebarSettings,
                onPressed: widget.onSettings,
              ),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _projectGroup(CodeLabSidebarProject project, String query) {
    final strings = codeLabStringsOf(context);
    final expanded =
        (project.current && !_currentCollapsed) || project.expanded;
    final sessions = [
      for (final session in project.sessions)
        if (query.isEmpty || session.title.toLowerCase().contains(query))
          session,
    ];
    return [
      Tooltip(
        message: project.path,
        child: _PaneRow(
          key: CodeLabSessionSidebar.projectKey(project.name),
          icon: expanded ? FluentIcons.chevron_down : FluentIcons.chevron_right,
          secondIcon: FluentIcons.folder_horizontal,
          label: project.name,
          strong: project.current,
          trailing: project.current || project.expanded
              ? '${project.sessions.length}'
              : null,
          onPressed: project.current
              ? () => setState(() => _currentCollapsed = !_currentCollapsed)
              : widget.onProjectSelected == null
              ? null
              : () => widget.onProjectSelected!(project.path),
        ),
      ),
      if (expanded) ...[
        // Без архивных сессий представление «Archived» не держится: после
        // последнего `Unarchive` показывается основной список.
        if (project.current &&
            _showArchived &&
            project.archivedSessions.isNotEmpty)
          ..._archivedView(project, query)
        else ...[
          if (sessions.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(38, 6, 8, 6),
              child: CodeLabText(
                query.isEmpty
                    ? widget.emptyLabel ?? strings.codeLabSidebarNoSessions
                    : strings.codeLabSidebarNoMatchingSessions,
                role: CodeLabTextRole.caption,
              ),
            ),
          for (final session in sessions) _sessionRow(session),
          if (widget.onLoadMore != null && query.isEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 18),
              child: _PaneRow(
                key: CodeLabSessionSidebar.loadMoreKey,
                icon: FluentIcons.chevron_down_med,
                label: strings.codeLabSidebarLoadMore,
                onPressed: widget.onLoadMore,
              ),
            ),
          if (project.current && project.archivedSessions.isNotEmpty)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 18),
              child: _PaneRow(
                key: CodeLabSessionSidebar.archivedToggleKey,
                icon: FluentIcons.archive,
                label: strings.codeLabSidebarArchived,
                trailing: '${project.archivedSessions.length}',
                onPressed: () => setState(() => _showArchived = true),
              ),
            ),
        ],
      ],
    ];
  }

  /// Представление «Archived» (`session-archived-view`): архивные сессии
  /// проекта и возврат к основному списку. Строки те же, что в основном
  /// списке; `Unarchive` — пункт их меню.
  List<Widget> _archivedView(CodeLabSidebarProject project, String query) {
    final strings = codeLabStringsOf(context);
    final archived = [
      for (final session in project.archivedSessions)
        if (query.isEmpty || session.title.toLowerCase().contains(query))
          session,
    ];
    return [
      Padding(
        padding: const EdgeInsetsDirectional.only(start: 18),
        child: _PaneRow(
          icon: FluentIcons.back,
          label: strings.codeLabSidebarArchivedBack,
          onPressed: () => setState(() => _showArchived = false),
        ),
      ),
      KeyedSubtree(
        key: CodeLabSessionSidebar.archivedViewKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (archived.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(38, 6, 8, 6),
                child: CodeLabText(
                  strings.codeLabSidebarNoArchived,
                  role: CodeLabTextRole.caption,
                ),
              ),
            for (final session in archived) _sessionRow(session),
          ],
        ),
      ),
    ];
  }

  Widget _sessionRow(CodeLabSessionListItem session) => _SessionRow(
    key: ValueKey('row-${session.id}'),
    session: session,
    selected: session.id == widget.activeSessionId,
    onSelected: () => widget.onSessionSelected(session.id),
    onRename: widget.onSessionRename,
    onPinChanged: widget.onSessionPinChanged,
    onArchiveChanged: widget.onSessionArchiveChanged,
    onDelete: widget.onSessionDelete,
  );

  Widget _buildCompact(CodeLabSidebarProject? current) {
    final strings = codeLabStringsOf(context);
    return Column(
      children: [
        const SizedBox(height: 6),
        _CompactButton(
          key: CodeLabSessionSidebar.newSessionKey,
          icon: FluentIcons.add,
          tooltip: strings.codeLabSidebarNewSessionTooltip(
            widget.newSessionShortcut,
          ),
          onPressed: widget.onNewSession,
        ),
        const Divider(),
        Expanded(
          child: ListView(
            children: [
              for (final session in current?.sessions ?? const [])
                _CompactButton(
                  key: CodeLabSessionSidebar.sessionKey(session.id),
                  icon: _statusIcon(session.status),
                  tone: _statusTone(session.status),
                  selected: session.id == widget.activeSessionId,
                  tooltip: session.title,
                  onPressed: () => widget.onSessionSelected(session.id),
                ),
            ],
          ),
        ),
        _CompactButton(
          key: CodeLabSessionSidebar.openFolderKey,
          icon: FluentIcons.open_folder_horizontal,
          tooltip: strings.codeLabSidebarOpenFolder,
          onPressed: widget.onOpenFolder,
        ),
        _CompactButton(
          key: CodeLabSessionSidebar.settingsKey,
          icon: FluentIcons.settings,
          tooltip: strings.codeLabSidebarSettings,
          onPressed: widget.onSettings,
        ),
        const SizedBox(height: 6),
      ],
    );
  }
}

/// Строка в стиле пункта `NavigationPane`: высота 36, отступы иконки 12 и
/// подписи 10 (`NavigationPaneThemeData.standard`, спайк 1.1 change
/// `redesign-workbench-shell`).
class _PaneRow extends StatelessWidget {
  const _PaneRow({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.secondIcon,
    this.trailing,
    this.strong = false,
    super.key,
  });

  final IconData icon;
  final IconData? secondIcon;
  final String label;
  final String? trailing;
  final bool strong;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    return HoverButton(
      onPressed: onPressed,
      builder: (context, states) => Container(
        height: 36,
        margin: const EdgeInsets.symmetric(vertical: 1),
        decoration: BoxDecoration(
          color: states.isHovered
              ? theme.resources.subtleFillColorTertiary
              : null,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Row(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Icon(icon, size: 12),
            ),
            if (secondIcon != null) ...[
              Icon(secondIcon, size: 14),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: CodeLabText(
                label,
                role: strong ? CodeLabTextRole.strong : CodeLabTextRole.body,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (trailing != null) ...[
              CodeLabText(trailing!, role: CodeLabTextRole.caption),
              const SizedBox(width: 10),
            ],
          ],
        ),
      ),
    );
  }
}

/// Строка сессии с меню действий (`add-session-management-actions`, D14).
///
/// Почему StatefulWidget: у `FlyoutController` меню должен быть владелец с
/// `dispose`; больше состояния у строки нет — признаки приходят от хоста.
///
/// Как работает меню: кнопка `…` (`session-row-actions`, фокусируется и
/// открывается с клавиатуры) и правый клик по строке открывают один и тот же
/// `MenuFlyout`. Выбор пункта вызывает колбэк хоста по `sessionId`; строка при
/// этом НЕ выбирается и активная сессия не меняется.
class _SessionRow extends StatefulWidget {
  const _SessionRow({
    required this.session,
    required this.selected,
    required this.onSelected,
    required this.onRename,
    required this.onPinChanged,
    required this.onArchiveChanged,
    required this.onDelete,
    super.key,
  });

  final CodeLabSessionListItem session;
  final bool selected;
  final VoidCallback onSelected;
  final CodeLabSessionSelected? onRename;
  final void Function(String sessionId, bool pinned)? onPinChanged;
  final void Function(String sessionId, bool archived)? onArchiveChanged;
  final CodeLabSessionSelected? onDelete;

  @override
  State<_SessionRow> createState() => _SessionRowState();
}

class _SessionRowState extends State<_SessionRow> {
  final _menu = FlyoutController();

  @override
  void dispose() {
    _menu.dispose();
    super.dispose();
  }

  bool get _hasMenu =>
      widget.onPinChanged != null ||
      (widget.session.canRename && widget.onRename != null) ||
      (widget.session.canArchive && widget.onArchiveChanged != null) ||
      (widget.session.canDelete && widget.onDelete != null);

  void _openMenu() {
    if (!_hasMenu) return;
    unawaited(_menu.showFlyout<void>(builder: _buildMenu));
  }

  /// Закрывает меню строки, затем выполняет действие хоста.
  ///
  /// Почему не `closeAfterClick`: пункт Fluent зовёт `maybePop` — он закрывает
  /// меню асинхронно, после `onPressed`. Действия «Переименовать» и «Удалить»
  /// открывают диалог синхронно, и отложенный `pop` закрывал уже диалог, а
  /// меню оставалось на экране. Синхронный `pop` до вызова действия убирает
  /// меню первым, диалог ложится поверх уже закрытого меню.
  void _pick(BuildContext menuContext, VoidCallback action) {
    Navigator.of(menuContext).pop();
    action();
  }

  Widget _buildMenu(BuildContext context) {
    final strings = codeLabStringsOf(context);
    final session = widget.session;
    return MenuFlyout(
      items: [
        if (session.canRename && widget.onRename != null)
          MenuFlyoutItem(
            key: CodeLabSessionSidebar.actionRenameKey,
            leading: const Icon(FluentIcons.rename),
            text: Text(strings.codeLabSessionActionRename),
            closeAfterClick: false,
            onPressed: () => _pick(context, () => widget.onRename!(session.id)),
          ),
        if (widget.onPinChanged != null)
          MenuFlyoutItem(
            key: CodeLabSessionSidebar.actionPinKey,
            leading: Icon(
              session.pinned ? FluentIcons.unpin : FluentIcons.pinned,
            ),
            text: Text(
              session.pinned
                  ? strings.codeLabSessionActionUnpin
                  : strings.codeLabSessionActionPin,
            ),
            closeAfterClick: false,
            onPressed: () => _pick(
              context,
              () => widget.onPinChanged!(session.id, !session.pinned),
            ),
          ),
        if (session.canArchive && widget.onArchiveChanged != null)
          MenuFlyoutItem(
            key: CodeLabSessionSidebar.actionArchiveKey,
            leading: const Icon(FluentIcons.archive),
            text: Text(
              session.archived
                  ? strings.codeLabSessionActionUnarchive
                  : strings.codeLabSessionActionArchive,
            ),
            closeAfterClick: false,
            onPressed: () => _pick(
              context,
              () => widget.onArchiveChanged!(session.id, !session.archived),
            ),
          ),
        if (session.canDelete && widget.onDelete != null) ...[
          const MenuFlyoutSeparator(),
          MenuFlyoutItem(
            key: CodeLabSessionSidebar.actionDeleteKey,
            leading: const Icon(FluentIcons.delete),
            text: Text(strings.codeLabSessionActionDelete),
            closeAfterClick: false,
            onPressed: () => _pick(context, () => widget.onDelete!(session.id)),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    final strings = codeLabStringsOf(context);
    final session = widget.session;
    final badge = _statusBadge(strings, session.status);
    final row = HoverButton(
      key: CodeLabSessionSidebar.sessionKey(session.id),
      onPressed: widget.onSelected,
      builder: (context, states) => Container(
        height: 36,
        margin: const EdgeInsets.symmetric(vertical: 1),
        padding: const EdgeInsetsDirectional.only(start: 30, end: 2),
        decoration: BoxDecoration(
          color: widget.selected
              ? theme.resources.subtleFillColorSecondary
              : states.isHovered
              ? theme.resources.subtleFillColorTertiary
              : null,
          borderRadius: BorderRadius.circular(4),
          border: widget.selected
              ? Border(left: BorderSide(color: theme.accentColor, width: 3))
              : null,
        ),
        child: Row(
          children: [
            if (session.pinned) ...[
              Tooltip(
                message: strings.codeLabSessionPinned,
                child: const Icon(
                  FluentIcons.pinned,
                  key: CodeLabSessionSidebar.rowPinnedKey,
                  size: 11,
                ),
              ),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: CodeLabText(
                session.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (badge != null) ...[
              const SizedBox(width: 6),
              CodeLabBadge(label: badge, tone: _statusTone(session.status)),
            ],
            if (session.unread) ...[
              const SizedBox(width: 6),
              Tooltip(
                message: strings.codeLabSessionUnread,
                child: Container(
                  key: CodeLabSessionSidebar.rowUnreadKey,
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: theme.accentColor,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ],
            if (_hasMenu)
              // Компактная кнопка 24x24: в узком сайдбаре и на русском статус
              // «Не загружена» рядом с обычной (32 px) кнопкой не помещался.
              //
              // Ключ обёртки: перед кнопкой в `Row` появляются и исчезают
              // бейдж статуса и точка «непрочитано» без ключей, и без ключа
              // Flutter сопоставил бы обёртку с прежним `SizedBox(width: 6)`,
              // а элемент кнопки пересоздал — клавиатурный фокус на кнопке
              // терялся при смене статуса хода (фокус после отмены хода не
              // возвращался в композер, `fix-approval-focus`).
              SizedBox(
                key: CodeLabSessionSidebar.rowActionsSlotKey,
                width: 24,
                height: 24,
                child: IconButton(
                  key: CodeLabSessionSidebar.rowActionsKey,
                  icon: const Icon(FluentIcons.more, size: 12),
                  style: ButtonStyle(
                    padding: WidgetStatePropertyAll(EdgeInsets.zero),
                  ),
                  onPressed: _openMenu,
                ),
              ),
          ],
        ),
      ),
    );
    final subtitle = session.subtitle;
    final shown = subtitle == null
        ? row
        : Tooltip(message: subtitle, child: row);
    return FlyoutTarget(
      controller: _menu,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTap: _openMenu,
        child: shown,
      ),
    );
  }
}

class _CompactButton extends StatelessWidget {
  const _CompactButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.tone = CodeLabTone.neutral,
    this.selected = false,
    super.key,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final CodeLabTone tone;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final theme = FluentTheme.of(context);
    return Tooltip(
      message: tooltip,
      child: HoverButton(
        onPressed: onPressed,
        builder: (context, states) => Container(
          height: 36,
          margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
            color: selected
                ? theme.resources.subtleFillColorSecondary
                : states.isHovered
                ? theme.resources.subtleFillColorTertiary
                : null,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Center(child: CodeLabIcon(icon, tone: tone, size: 14)),
        ),
      ),
    );
  }
}

/// Бейдж статуса только у заметных состояний: обычная и завершённая сессия
/// бейджа не получают, как на артборде Main.
String? _statusBadge(
  CodeLabLocalizations strings,
  CodeLabSessionStatus status,
) => switch (status) {
  CodeLabSessionStatus.idle || CodeLabSessionStatus.completed => null,
  CodeLabSessionStatus.running => strings.codeLabSessionRunning,
  CodeLabSessionStatus.awaitingApproval => strings.codeLabSessionApproval,
  CodeLabSessionStatus.failed => strings.codeLabSessionFailed,
  CodeLabSessionStatus.cancelled => strings.codeLabSessionCancelled,
  CodeLabSessionStatus.notLoaded => strings.codeLabSessionNotLoaded,
  CodeLabSessionStatus.detached => strings.codeLabSessionDetached,
};

CodeLabTone _statusTone(CodeLabSessionStatus status) => switch (status) {
  CodeLabSessionStatus.idle => CodeLabTone.neutral,
  CodeLabSessionStatus.running => CodeLabTone.accent,
  CodeLabSessionStatus.awaitingApproval => CodeLabTone.warning,
  CodeLabSessionStatus.completed => CodeLabTone.success,
  CodeLabSessionStatus.failed => CodeLabTone.danger,
  CodeLabSessionStatus.cancelled => CodeLabTone.warning,
  CodeLabSessionStatus.notLoaded => CodeLabTone.neutral,
  CodeLabSessionStatus.detached => CodeLabTone.warning,
};

IconData _statusIcon(CodeLabSessionStatus status) => switch (status) {
  CodeLabSessionStatus.idle => FluentIcons.circle_ring,
  CodeLabSessionStatus.running => FluentIcons.processing,
  CodeLabSessionStatus.awaitingApproval => FluentIcons.permissions,
  CodeLabSessionStatus.completed => FluentIcons.completed,
  CodeLabSessionStatus.failed => FluentIcons.error,
  CodeLabSessionStatus.cancelled => FluentIcons.cancel,
  CodeLabSessionStatus.notLoaded => FluentIcons.history,
  CodeLabSessionStatus.detached => FluentIcons.plug_disconnected,
};
