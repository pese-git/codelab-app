import 'dart:async';

import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_core/codelab_client_core.dart'
    show
        ClientWorkspace,
        SessionStatusView,
        SessionSummaryView,
        WebSocketProfile,
        WorkspaceState;
import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_ui/codelab_ui.dart';

import '../../../app/language/app_language_cubit.dart' show AppStrings;
import '../../../l10n/app_localizations.dart';
import '../../../l10n/app_localizations_en.dart';
import 'active_session_cubit.dart';
import 'connection_cubit.dart';
import 'project_paths.dart';
import 'settings_cubit.dart';
import 'shell_part.dart';
import 'ui_mappers.dart';

/// Сессия в корне диска, ожидающая подтверждения открытия (D24): её id и
/// нормализованный `cwd` для текста диалога.
typedef PendingRootSession = ({String sessionId, String cwd});

/// Исход действия над сессией из сайдбара (переименование, удаление) для
/// диалога (change `add-session-management-actions`, D5, D14).
///
/// Почему перечисление, а не исключение: виджет не должен видеть
/// `SessionActionException` и тексты исключений (в них бывают пути): он
/// показывает фиксированный InfoBar по исходу. [busy] — агент отказал, потому
/// что в сессии идёт ход (`sessionBusy`); [failed] — любой другой сбой.
enum SessionActionOutcome { done, busy, failed }

/// Список сессий и выбранная сессия.
final class SessionsState {
  const SessionsState({
    required this.currentSessionLabel,
    required this.currentSessionDetail,
    this.sessions = const [],
    this.activeSessionId,
    this.hasMoreSessions = false,
    this.pendingRootSession,
  });

  /// Сессия `notLoaded`, чей `cwd` — корень диска, ждёт подтверждения
  /// пользователя; `null` — подтверждения нет (D24). Решение «ждать» принимает
  /// `SessionsCubit`, виджет только показывает диалог и возвращает ответ.
  final PendingRootSession? pendingRootSession;

  /// Строки сайдбара: открытые сессии, последняя изменившаяся первой, затем
  /// неоткрытые сессии агента (`notLoaded`) в порядке агента.
  final List<CodeLabSessionListItem> sessions;

  /// У агента есть следующая страница сессий.
  final bool hasMoreSessions;
  final String? activeSessionId;

  /// Название и подпись текущей сессии для шапки. Без сессии название — текст
  /// app на языке каталога (пересобирается по `AppStrings.changes`), а подпись
  /// — пустая строка, пока сессии в фокусе нет (change
  /// `add-empty-project-screen`, D11).
  final String currentSessionLabel;
  final String currentSessionDetail;
}

/// Список сессий в сайдбаре и выбор показываемой сессии.
///
/// Почему: создание и выбор сессии — `ClientWorkspace.newSession` и
/// `activate` kit; в app остаётся отображение в `CodeLabSessionListItem` и
/// решение, какую сессию показывать (таблица переноса `09-10`, строка
/// «Сессии»; design D10 change `extract-acp-client-kit`).
///
/// Для чего: единственный подписчик `sessionChanges` среди частей.
/// Строка сайдбара обновляется для любой сессии — ход фоновой сессии виден
/// без переключения на неё; лента и остальное показываемой сессии
/// пересчитываются только для неё (add-multi-session-concurrency/design.md,
/// Decisions).
///
/// Строки открытых сессий строятся из снимков `AcpSession`, как раньше:
/// статус «ждёт одобрения» есть только там, а `SessionStatusView` kit
/// объединяет его с ходом. Из `WorkspaceState` берутся неоткрытые сессии
/// агента, признак `detached` и наличие следующей страницы (design D7 change
/// `add-session-list-and-reload`). Выбор неоткрытой сессии сначала загружает
/// её через `ClientWorkspace.loadSession`.
///
/// Как использовать: создаётся после [ActiveSessionCubit],
/// [ConnectionCubit] и [SettingsCubit] (`CodeLabShellParts`) и после
/// `ClientWorkspace`: рабочее пространство подписано на `sessionChanges`
/// раньше, поэтому `SessionView` kit к обработчику уже обновлён (design D6).
/// Изменение списка и показываемой сессии — один пакет [ShellChanges].
///
/// Язык (`add-desktop-localization`, D5): строки сайдбара и подпись текущей
/// сессии — функция `(снимки сессий, язык)`. Cubit хранит не готовые строки,
/// а снимки `AcpSession` и сводки агента и собирает строки при каждом
/// изменении и при смене языка; одна подписка на `AppStrings.changes` создана
/// в конструкторе и отменяется в `close()`.
final class SessionsCubit extends ShellPartCubit<SessionsState> {
  SessionsCubit({
    required super.changes,
    required AcpClientApplication application,
    required ClientWorkspace workspace,
    required ShellDiagnostics diagnostics,
    required ConnectionCubit connection,
    required SettingsCubit settings,
    required ActiveSessionCubit activeSession,
    required AppStrings strings,
    Logger? eventLogger,
  }) : _application = application,
       _workspace = workspace,
       _diagnostics = diagnostics,
       _connection = connection,
       _settings = settings,
       _activeSession = activeSession,
       _strings = strings,
       _eventLogger = eventLogger,
       super(
         SessionsState(
           currentSessionLabel: strings.current.workbenchNoActiveSession,
           currentSessionDetail: '',
         ),
       ) {
    _languageSubscription = strings.changes.listen(_handleLanguage);
    _sessionSubscription = _application.sessionChanges.listen(
      _handleSessionChange,
    );
    _workspaceSubscription = _workspace.state.listen(_handleWorkspaceState);
  }

  final AcpClientApplication _application;
  final ClientWorkspace _workspace;
  final ShellDiagnostics _diagnostics;
  final ConnectionCubit _connection;
  final SettingsCubit _settings;
  final ActiveSessionCubit _activeSession;
  final AppStrings _strings;
  final Logger? _eventLogger;
  late final StreamSubscription<AppLocalizations> _languageSubscription;

  AppLocalizations get _l10n => _strings.current;

  /// Источник истины для [SessionsState.pendingRootSession]: каждый `emit`
  /// списка переносит его в новое состояние.
  PendingRootSession? _pendingRoot;
  late final StreamSubscription<AcpSession> _sessionSubscription;
  late final StreamSubscription<WorkspaceState> _workspaceSubscription;

  /// Снимки открытых сессий, последняя изменившаяся первой. Строки сайдбара
  /// собираются из них в [_rows] с текущим языком (D5 п. 1).
  var _openSessions = const <AcpSession>[];

  /// Неоткрытые сессии агента и их `cwd` для `session/load`.
  var _availableSummaries = const <SessionSummaryView>[];
  var _availableCwd = const <String, String>{};

  /// Открытые сессии, которые новое соединение не знает.
  var _detached = const <String>{};
  var _hasMore = false;

  /// Отпечаток данных из `WorkspaceState`, которые показывает сайдбар:
  /// изменения статусов открытых сессий сюда не входят, и на них второго
  /// состояния после `sessionChanges` не будет.
  String _workspaceRows = '';

  /// Номер последнего намерения фокуса («новая сессия», «открыть `S`», выбор
  /// открытой сессии). Устаревшее намерение после любого `await` фокус не
  /// меняет (D17).
  var _focusIntent = 0;

  /// Сколько намерений фокуса сейчас в полёте: пока они есть, сессия, у
  /// которой ещё нет показываемой, не становится показываемой сама по
  /// `sessionChanges` — выбор делает последнее намерение (D17).
  var _focusInFlight = 0;

  /// Событие `session.focus_superseded` (D17): без пути, только id сессии.
  void _recordSuperseded(String kind, [String? sessionId]) =>
      _eventLogger?.info(
        'session.focus_superseded',
        context: {'intent': kind, 'session_id': ?sessionId},
      );

  /// Создаёт сессию в папке проекта и сразу показывает её.
  ///
  /// Проект проверяется раньше соединения: без проекта нет папки для `cwd`,
  /// поэтому вместо сессии открывается выбор папки, как «Open folder…», и
  /// агенту ничего не шлётся (agent-workbench-ui «New session без проекта
  /// открывает выбор папки», D5). Выбранная папка становится проектом и
  /// стартует агента (D13), а сессию создаёт повторное «New session». Папка
  /// читается один раз и уходит в `session/new` (D3).
  ///
  /// Триггер старта D13 п. 2: агента нет — `startAgent(project)`, затем
  /// `session/new`. Гонки D17: устаревшее намерение (его обогнал более новый
  /// «New session», выбор сессии или перезапуск агента) фокус не забирает;
  /// созданная им сессия остаётся в списке без фокуса, и в kit она не
  /// активна (`newSession(activate: false)`).
  Future<void> createSession() async {
    final intent = ++_focusIntent;
    _focusInFlight++;
    try {
      await _createSession(intent);
    } finally {
      _focusInFlight--;
    }
  }

  Future<void> _createSession(int intent) async {
    // Та же функция ожидания, что у старта (D3): сессия в первые
    // миллисекунды после запуска не должна открывать выбор папки, пока
    // проект восстанавливается.
    if (!_settings.projectRestoreFinished) await _settings.awaitProject();
    final project = _connection.sessionProject;
    if (isClosed) return;
    if (project == null) {
      _diagnostics.record(
        'Open a project to start a session: choose a folder.',
        source: 'session',
      );
      await _settings.browseForProject();
      return;
    }
    await _connection.startAgent(project, retry: createSession);
    if (isClosed) return;
    if (_connection.state.connectionStatus !=
        CodeLabConnectionStatus.connected) {
      // Причина сбоя уже на экране и в диагностике старта (D18).
      return;
    }
    final generation = _connection.generation;
    if (intent != _focusIntent) {
      _recordSuperseded('new_session');
    }

    _diagnostics.record('Creating ACP session.', source: 'session');

    final before = _workspace.current.activeSessionId;
    final AcpSession? session;
    final SessionId createdId;
    try {
      final handle = await _workspace.newSession(
        cwd: project,
        activate: intent == _focusIntent,
      );
      if (isClosed) return;
      createdId = handle.id;
      session = _application.sessionById(handle.id);
    } on Object catch (error) {
      if (isClosed) return;
      if (_connection.generation != generation) return;
      _connection.reportRemoteFailure();
      _diagnostics.recordFailure(
        'Failed to create ACP session',
        error,
        source: 'session',
      );
      return;
    }
    if (session == null) {
      return;
    }
    if (intent != _focusIntent || generation != _connection.generation) {
      // Сессия создана агентом, терять её нельзя: она в списке, но фокус
      // остаётся у последнего намерения (D17). Если kit успел её активировать,
      // возвращаем прежнюю активную.
      _recordSuperseded('new_session', createdId.value);
      if (_workspace.current.activeSessionId == createdId && before != null) {
        _workspace.activate(before);
      }
      batch(() => _showFirst(session!, activate: false));
      return;
    }

    batch(() {
      _showFirst(session!, activate: true);
      _activeSession.showCreated(session);
    });
    _diagnostics.record(
      'Created ACP session ${session.id.value}.',
      source: 'session',
    );
  }

  /// Переключает показываемую сессию и сразу перечитывает всё её состояние
  /// из живого снимка — иначе до её следующего `session/update` была бы
  /// видна лента прежней сессии.
  void selectSession(String sessionId) => _select(sessionId, byUser: true);

  /// [byUser] — действие пользователя: только оно снимает открытый вопрос D24
  /// (D17) и становится новым намерением фокуса. Завершение ранее начатой
  /// загрузки ([_loadAndSelect]) вопрос не снимает: иначе поздний ответ агента
  /// отменил бы его ложным `cancel`.
  void _select(String sessionId, {required bool byUser}) {
    if (byUser) _focusIntent++;
    final cwd = _loadTargetCwd(sessionId);
    if (cwd != null) {
      if (isFilesystemRoot(cwd)) {
        _askAboutRootSession(sessionId, cwd);
        return;
      }
      if (byUser) _dropRootQuestion('cancel');
      unawaited(_loadAndSelect(sessionId, cwd));
      return;
    }
    if (byUser) _dropRootQuestion('cancel');
    _workspace.activate(SessionId(sessionId));
    final session = _application.sessionById(SessionId(sessionId));
    batch(() {
      if (session == null) {
        final selected = state.sessions
            .where((item) => item.id == sessionId)
            .firstOrNull;
        emit(
          SessionsState(
            sessions: state.sessions,
            activeSessionId: sessionId,
            currentSessionLabel: selected?.title ?? _l10n.commonNewSession,
            currentSessionDetail: selected?.subtitle ?? sessionId,
            hasMoreSessions: _hasMore,
            pendingRootSession: _pendingRoot,
          ),
        );
        _activeSession.showMissing(sessionId);
        return;
      }
      final item = sessionListItemOf(session, l10n: _l10n);
      emit(_activated(item, session, sessions: _rows(), hasMore: _hasMore));
      _activeSession.show(session);
    });
  }

  /// Папка для `session/load` или `null`, если загружать нечего.
  ///
  /// Загружаются сессия `notLoaded` и `detached` (триггер D13 п. 3). Для
  /// `detached` у работающего агента без `loadSession` загрузки нет: сессия
  /// показывается для чтения, `session/load` не отправляется, диагностики нет
  /// (Q26).
  String? _loadTargetCwd(String sessionId) {
    final id = SessionId(sessionId);
    if (_availableCwd[sessionId] case final cwd?
        when _application.sessionById(id) == null) {
      return cwd;
    }
    if (!_detached.contains(sessionId)) {
      return null;
    }
    if (_agentCannotLoad()) {
      return null;
    }
    for (final summary in _workspace.current.sessions) {
      if (summary.id == id && summary.cwd.trim().isNotEmpty) {
        return summary.cwd;
      }
    }
    return null;
  }

  /// Агент работает и не умеет `session/load` (Q26).
  bool _agentCannotLoad() {
    final connection = _application.connectionState;
    return connection is ClientConnectionReady &&
        !connection.capabilities.loadSession;
  }

  /// Подтверждение D24: открыть сессию в корне диска.
  ///
  /// Почему здесь: решение «эта сессия опасна» принимает `SessionsCubit`, а
  /// не виджет (§10). Виджет показывает диалог по
  /// [SessionsState.pendingRootSession] и только возвращает ответ. Загрузка
  /// идёт с исходным `cwd` строки, текст диалога — с нормализованным.
  void confirmRootSession() {
    final pending = _pendingRoot;
    if (pending == null) {
      return;
    }
    final cwd = _loadTargetCwd(pending.sessionId);
    if (cwd == null) {
      // Строка исчезла между показом и ответом: грузить нечего, а `open`
      // пишется только при фактической загрузке.
      _dropRootQuestion('cancel');
      return;
    }
    _dropRootQuestion('open');
    unawaited(_loadAndSelect(pending.sessionId, cwd));
  }

  /// Отказ D24: фокус и статус строки не меняются, агенту ничего не шлётся.
  void cancelRootSession() => _dropRootQuestion('cancel');

  /// Ставит вопрос «Open anyway?» для [sessionId] (D24). Повторный выбор той
  /// же сессии при открытом вопросе игнорируется, выбор другой корневой
  /// сессии закрывает прежний вопрос как отказ.
  void _askAboutRootSession(String sessionId, String cwd) {
    if (_pendingRoot?.sessionId == sessionId) {
      return;
    }
    _dropRootQuestion('cancel', notify: false);
    _pendingRoot = (sessionId: sessionId, cwd: normalizedPath(cwd));
    emit(_withPendingRoot());
  }

  /// Снимает вопрос D24 с решением [decision] (`open` или `cancel`). Событие
  /// несёт только решение, без пути (AGENTS.md §16).
  void _dropRootQuestion(String decision, {bool notify = true}) {
    if (_pendingRoot == null) {
      return;
    }
    final sessionId = _pendingRoot!.sessionId;
    _pendingRoot = null;
    // Без пути (AGENTS.md §16): id сессии связывает решение с сессией.
    _eventLogger?.info(
      'session.root_open',
      context: {'decision': decision, 'session_id': sessionId},
    );
    if (notify) {
      emit(_withPendingRoot());
    }
  }

  SessionsState _withPendingRoot() => SessionsState(
    sessions: state.sessions,
    activeSessionId: state.activeSessionId,
    currentSessionLabel: state.currentSessionLabel,
    currentSessionDetail: state.currentSessionDetail,
    hasMoreSessions: state.hasMoreSessions,
    pendingRootSession: _pendingRoot,
  );

  /// Следующая страница сессий агента.
  Future<void> loadMoreSessions() => _workspace.loadMoreSessions();

  /// Удалённые в этом запуске сессии: поздний `session/update` удалённой
  /// сессии не возвращает строку и не делает её показываемой (AGENTS.md §9).
  ///
  /// Это не второй источник истины, а фильтр прямой подписки Cubit на
  /// `AcpClientApplication.sessionChanges`: события приходят мимо tombstone
  /// kit, который к тому же сбрасывается со сменой поколения. Набор не
  /// сбрасывается намеренно: id сессий (ULID) не переиспользуются, а жизнь
  /// Cubit ограничена запуском.
  final _deleted = <String>{};

  /// Признаки строки открытой сессии: из её `SessionView`, а если handle уже
  /// нет — из сводки списка (D21). Хост доступность сам не вычисляет и
  /// `ClientWorkspace.sessionOperations` не читает.
  SessionRowOrganization _organizationOf(SessionId id) {
    final view = _workspace.session(id)?.current;
    if (view != null) {
      return SessionRowOrganization.ofView(view);
    }
    for (final summary in _workspace.current.sessions) {
      if (summary.id == id) {
        return SessionRowOrganization.ofSummary(summary);
      }
    }
    return SessionRowOrganization.none;
  }

  /// Закрепляет или открепляет сессию [sessionId] на этом клиенте: по id, без
  /// загрузки и без смены активной (D14, D18). Состояние ведёт и персистит
  /// kit, строка обновится из `WorkspaceState`; сбой — в диагностику.
  Future<void> setSessionPinned(String sessionId, bool pinned) => _runAction(
    'pin',
    sessionId,
    () => _workspace.setSessionPinned(SessionId(sessionId), pinned),
  );

  /// Архивирует или возвращает из архива [sessionId] по id без загрузки
  /// (D4, D14): при подтверждённом `sessionActions` — состояние агента, иначе
  /// client-local; выбор делает kit.
  ///
  /// Архив активной сессии показывает стартовый экран. Активную снимает kit
  /// (`WorkspaceState.activeSessionId == null`, как при удалении), так что
  /// снимок восстановления её не вернёт; здесь только состояние окна
  /// (spec «Архивные сессии»). Показываемой снова архивная сессия не
  /// становится от позднего события (`_handleSessionChange`).
  Future<void> setSessionArchived(String sessionId, bool archived) async {
    final done = await _runAction(
      'archive',
      sessionId,
      () => _workspace.archiveSession(SessionId(sessionId), archived),
    );
    if (done && archived && state.activeSessionId == sessionId && !isClosed) {
      _showStartScreen();
    }
  }

  /// Переименовывает [sessionId] по id без загрузки и без записи в ленту (D1,
  /// D14). Заголовок в сайдбаре и шапке обновит `session_info_update` или
  /// следующий `session/list` — второго источника нет. Исход — для InfoBar
  /// диалога; текст исключения наружу не уходит (пути).
  Future<SessionActionOutcome> renameSession(String sessionId, String title) =>
      _runOutcome(
        'rename',
        sessionId,
        () => _workspace.renameSession(SessionId(sessionId), title),
      );

  /// Удаляет [sessionId] по id без загрузки (D2, D14). Успех убирает строку, а
  /// удаление активной сессии показывает стартовый экран. Занятая сессия —
  /// [SessionActionOutcome.busy]: строка остаётся.
  Future<SessionActionOutcome> deleteSession(String sessionId) async {
    final outcome = await _runOutcome(
      'delete',
      sessionId,
      () => _workspace.deleteSession(SessionId(sessionId)),
    );
    if (outcome != SessionActionOutcome.done || isClosed) {
      return outcome;
    }
    _deleted.add(sessionId);
    _openSessions = [
      for (final session in _openSessions)
        if (session.id.value != sessionId) session,
    ];
    if (state.activeSessionId == sessionId) {
      _showStartScreen();
    } else {
      emit(_withRows());
    }
    return outcome;
  }

  Future<bool> _runAction(
    String action,
    String sessionId,
    Future<void> Function() body,
  ) async =>
      await _runOutcome(action, sessionId, body) == SessionActionOutcome.done;

  /// Общий путь действий: исключение превращается в исход, а в журнал
  /// событий идёт только имя действия, id сессии и тип ошибки (без текста и
  /// путей, AGENTS.md §16). Подробную диагностику пишет kit.
  Future<SessionActionOutcome> _runOutcome(
    String action,
    String sessionId,
    Future<void> Function() body,
  ) async {
    try {
      await body();
      return SessionActionOutcome.done;
    } on SessionActionException catch (error) {
      _eventLogger?.warning(
        'session.action_failed',
        context: {
          'action': action,
          'session_id': sessionId,
          'busy': error.isBusy,
        },
      );
      return error.isBusy
          ? SessionActionOutcome.busy
          : SessionActionOutcome.failed;
    } on Object catch (error) {
      _eventLogger?.warning(
        'session.action_failed',
        context: {
          'action': action,
          'session_id': sessionId,
          'error_type': error.runtimeType.toString(),
        },
      );
      return SessionActionOutcome.failed;
    }
  }

  /// Стартовый экран проекта: активной сессии нет (архив или удаление
  /// активной). Ядро клиента «нет активной» после архива и удаления уже
  /// выставило само; здесь — только состояние окна (хост не источник истины).
  void _showStartScreen() {
    _focusIntent++;
    batch(() {
      emit(
        SessionsState(
          sessions: _rows(),
          activeSessionId: null,
          currentSessionLabel: _l10n.workbenchNoActiveSession,
          currentSessionDetail: '',
          hasMoreSessions: _hasMore,
          pendingRootSession: _pendingRoot,
        ),
      );
      _activeSession.showNone();
    });
  }

  SessionsState _withRows() => SessionsState(
    sessions: _rows(),
    activeSessionId: state.activeSessionId,
    currentSessionLabel: state.currentSessionLabel,
    currentSessionDetail: state.currentSessionDetail,
    hasMoreSessions: _hasMore,
    pendingRootSession: _pendingRoot,
  );

  @override
  Future<void> close() async {
    await _languageSubscription.cancel();
    await _sessionSubscription.cancel();
    await _workspaceSubscription.cancel();
    return super.close();
  }

  /// Смена языка: строки сайдбара и подпись текущей сессии пересобираются из
  /// сохранённых снимков; фокус, список и вопрос D24 не меняются. После
  /// `close` событие игнорируется (D5 п. 3).
  void _handleLanguage(AppLocalizations l10n) {
    if (isClosed) return;
    final rows = _rows();
    final active = state.activeSessionId;
    final label = switch (active) {
      null => (title: l10n.workbenchNoActiveSession, detail: ''),
      final id => _titleOf(id, rows, l10n),
    };
    emit(
      SessionsState(
        sessions: rows,
        activeSessionId: active,
        currentSessionLabel: label.title,
        currentSessionDetail: label.detail,
        hasMoreSessions: _hasMore,
        pendingRootSession: _pendingRoot,
      ),
    );
  }

  /// Название и подпись сессии [id] для шапки: тем же правилом, что при
  /// выборе ([_activated] и `_select`).
  ({String title, String detail}) _titleOf(
    String id,
    List<CodeLabSessionListItem> rows,
    AppLocalizations l10n,
  ) {
    final session = _openSessions.where((s) => s.id.value == id).firstOrNull;
    if (session != null) {
      final item = sessionListItemOf(session, l10n: l10n);
      return (title: item.title, detail: item.subtitle ?? session.id.value);
    }
    final row = rows.where((item) => item.id == id).firstOrNull;
    return (
      title: row?.title ?? l10n.commonNewSession,
      detail: row?.subtitle ?? id,
    );
  }

  /// Загружает сессию агента и показывает её.
  ///
  /// Триггер D13 п. 3: агента нет — он стартует в папке сессии (для корня
  /// диска — в выбранном проекте, Q27), затем `session/load` со своим `cwd`.
  /// Исчезнувшая папка: `session/load` не отправляется, причина в
  /// диагностике. Ошибку загрузки kit уже записал в журнал, выбранная сессия
  /// тогда не меняется. Устаревшее намерение (D17) фокус не меняет.
  Future<void> _loadAndSelect(String sessionId, String cwd) async {
    final intent = _focusIntent;
    _focusInFlight++;
    try {
      await _loadAndSelectNow(sessionId, cwd, intent);
    } finally {
      _focusInFlight--;
    }
  }

  Future<void> _loadAndSelectNow(
    String sessionId,
    String cwd,
    int intent,
  ) async {
    // Папка WebSocket-агента — путь на его стороне, локально её не проверить
    // (как в `ConnectionCubit._failIfProjectDirectoryMissing`).
    final remote =
        _connection.isRemote ||
        _connection.state.shownProfile is WebSocketProfile;
    final missing = remote
        ? null
        : await _settings.missingProjectDirectory(cwd);
    if (isClosed) return;
    if (missing != null) {
      // В журнал — английский текст независимо от языка интерфейса (D5 п. 6).
      _diagnostics.record(
        projectFolderMissingMessage(missing, AppLocalizationsEn()),
        severity: DiagnosticSeverity.error,
        source: 'project',
      );
      return;
    }
    final root = isFilesystemRoot(cwd)
        ? (_settings.projectDirectory ?? cwd)
        : cwd;
    await _connection.startAgent(
      root,
      retry: () => _loadAndSelect(sessionId, cwd),
    );
    if (isClosed) return;
    if (_connection.state.connectionStatus !=
        CodeLabConnectionStatus.connected) {
      return;
    }
    final generation = _connection.generation;
    if (_agentCannotLoad() && _detached.contains(sessionId)) {
      // Только последнее намерение показывает сессию для чтения (D17).
      if (intent == _focusIntent) {
        _select(sessionId, byUser: false);
      } else {
        _recordSuperseded('open_session', sessionId);
      }
      return;
    }
    if (_application.sessionById(SessionId(sessionId)) != null &&
        !_detached.contains(sessionId)) {
      // Старт агента уже перезагрузил открытую сессию (D16).
      if (intent == _focusIntent) _select(sessionId, byUser: false);
      return;
    }
    _diagnostics.record('Loading ACP session $sessionId.', source: 'session');
    try {
      await _workspace.loadSession(SessionId(sessionId), cwd: cwd);
    } on Object {
      if (_connection.generation == generation) {
        _connection.reportRemoteFailure();
      }
      return;
    }
    if (isClosed) return;
    if (intent != _focusIntent || generation != _connection.generation) {
      _recordSuperseded('open_session', sessionId);
      return;
    }
    _select(sessionId, byUser: false);
  }

  // D4. Совпадающие id двух серверов не означают, что это одна сессия.
  void retireWorkspace() {
    _focusIntent++;
    _openSessions = const [];
    _availableSummaries = const [];
    _availableCwd = const {};
    _deleted.clear();
    _detached = const {};
    _workspaceRows = '';
    _hasMore = false;
    _pendingRoot = null;
    emit(
      SessionsState(
        currentSessionLabel: _l10n.workbenchNoActiveSession,
        currentSessionDetail: '',
      ),
    );
  }

  void _handleWorkspaceState(WorkspaceState workspace) {
    final available = [
      for (final summary in workspace.sessions)
        if (summary.status == SessionStatusView.notLoaded) summary,
    ];
    final detached = {
      for (final summary in workspace.sessions)
        if (summary.status == SessionStatusView.detached) summary.id.value,
    };
    final rows = [
      for (final summary in available) '${summary.id.value}:${summary.title}',
      '|',
      ...detached,
      '|${workspace.hasMoreSessions}',
      '|',
      // Организация и признаки меню всех строк: закрепление, архив,
      // «непрочитано» и `can*` меняются без нового `AcpSession`, поэтому
      // `sessionChanges` их не принесёт (D4, D9, D21).
      for (final summary in workspace.sessions)
        '${summary.id.value}:${summary.isPinned}${summary.isArchived}'
            '${summary.isUnread}${summary.canRename}${summary.canArchive}'
            '${summary.status.isBusy}',
    ].join(',');
    if (rows == _workspaceRows) {
      return;
    }
    _workspaceRows = rows;
    _availableSummaries = available;
    _availableCwd = {
      for (final summary in available) summary.id.value: summary.cwd,
    };
    // Строка сессии исчезла (потеря соединения, смена проекта): спрашивать
    // не о чем, вопрос снимается как отказ; `open` пишется только при
    // фактической загрузке (D24).
    if (_pendingRoot case final pending?
        when !_availableCwd.containsKey(pending.sessionId)) {
      _dropRootQuestion('cancel', notify: false);
    }
    final active = state.activeSessionId;
    // Уведомление `detached` меняет `SessionView` показываемой сессии без
    // нового снимка `AcpSession`, поэтому `sessionChanges` его не принесёт.
    final activeDetachChanged =
        active != null &&
        _detached.contains(active) != detached.contains(active);
    _detached = detached;
    _hasMore = workspace.hasMoreSessions;
    batch(() {
      emit(
        SessionsState(
          sessions: _rows(),
          activeSessionId: active,
          currentSessionLabel: state.currentSessionLabel,
          currentSessionDetail: state.currentSessionDetail,
          hasMoreSessions: _hasMore,
          pendingRootSession: _pendingRoot,
        ),
      );
      final session = activeDetachChanged
          ? _application.sessionById(SessionId(active))
          : null;
      if (session != null) {
        _activeSession.show(session);
      }
    });
  }

  /// Открытые строки (с `detached` из kit), затем неоткрытые, без повторов.
  List<CodeLabSessionListItem> _rows() {
    final l10n = _l10n;
    final open = [
      for (final session in _openSessions)
        if (!_deleted.contains(session.id.value))
          sessionListItemOf(
            session,
            l10n: l10n,
            organization: _organizationOf(session.id),
          ),
    ];
    final openIds = {for (final row in open) row.id};
    return [
      for (final row in open)
        _detached.contains(row.id)
            ? CodeLabSessionListItem(
                id: row.id,
                title: row.title,
                status: CodeLabSessionStatus.detached,
                subtitle: row.subtitle,
                updatedLabel: row.updatedLabel,
                pinned: row.pinned,
                archived: row.archived,
                unread: row.unread,
                canRename: row.canRename,
                canArchive: row.canArchive,
                canDelete: row.canDelete,
              )
            : row,
      for (final summary in _availableSummaries)
        if (!openIds.contains(summary.id.value))
          sessionListItemOfSummary(summary, l10n: l10n),
    ];
  }

  /// Изменение любой сессии: строка сайдбара — всегда; показываемая
  /// сессия — только если изменилась она (или ни одна ещё не показана).
  void _handleSessionChange(AcpSession session) {
    // Пока идёт намерение фокуса, сессия без показываемой сама показываемой
    // не становится: выбор делает последнее намерение (D17), иначе сессия
    // устаревшего `session/new` забрала бы фокус.
    final id = session.id.value;
    if (_deleted.contains(id)) {
      // Поздний кадр удалённой сессии: строки и фокуса она не получает.
      return;
    }
    // Архивная сессия без показываемой сама показываемой не становится:
    // иначе фоновый ход архивной снова открыл бы её вместо стартового экрана.
    final isActive =
        (state.activeSessionId == null &&
            _focusInFlight == 0 &&
            !_organizationOf(session.id).archived) ||
        state.activeSessionId == id;
    batch(() {
      _showFirst(session, activate: isActive);
      if (isActive) {
        _activeSession.show(session);
      }
    });
  }

  /// Поднимает строку [session] в начало списка; с [activate] — ещё и
  /// делает её показываемой.
  void _showFirst(AcpSession session, {required bool activate}) {
    final item = sessionListItemOf(
      session,
      l10n: _l10n,
      organization: _organizationOf(session.id),
    );
    _openSessions = [
      session,
      ..._openSessions.where((other) => other.id != session.id),
    ];
    final sessions = _rows();
    emit(
      activate
          ? _activated(item, session, sessions: sessions, hasMore: _hasMore)
          : SessionsState(
              sessions: sessions,
              activeSessionId: state.activeSessionId,
              currentSessionLabel: state.currentSessionLabel,
              currentSessionDetail: state.currentSessionDetail,
              hasMoreSessions: _hasMore,
              pendingRootSession: _pendingRoot,
            ),
    );
  }

  SessionsState _activated(
    CodeLabSessionListItem item,
    AcpSession session, {
    required List<CodeLabSessionListItem> sessions,
    required bool hasMore,
  }) => SessionsState(
    sessions: sessions,
    activeSessionId: item.id,
    currentSessionLabel: item.title,
    currentSessionDetail: item.subtitle ?? session.id.value,
    hasMoreSessions: hasMore,
    pendingRootSession: _pendingRoot,
  );
}
