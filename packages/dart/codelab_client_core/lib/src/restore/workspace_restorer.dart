import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';

import '../diagnostics/diagnostics.dart';
import '../transcript/transcript_item.dart';
import '../workspace/client_workspace.dart';
import '../workspace/workspace_state.dart';
import 'workspace_snapshot.dart';

/// Что рабочее пространство даёт [WorkspaceRestorer]; в публичный API kit не
/// входит.
///
/// Почему: восстановлению нужны операции, которых у хоста нет — добавить
/// сессии снимка в список и создать сессию с уведомлением; отдельный
/// интерфейс держит алгоритм вне `client_workspace.dart`.
abstract interface class RestoreHost {
  WorkspaceState get current;

  AgentCapabilities get capabilities;

  /// Добавляет [sessions] в список строками `notLoaded`, если их там нет.
  void rememberSessions(List<SessionRef> sessions);

  Future<SessionHandle> loadSession(SessionId id, {required String cwd});

  void activate(SessionId id);

  /// Создаёт сессию в [cwd], делает её активной и добавляет в её транскрипт
  /// уведомление `reconnected` с текстом [notice] и типизированной причиной
  /// [reason] (D6 change `add-desktop-localization`: хост строит текст на
  /// своём языке по причине, а не по [notice]).
  Future<SessionHandle> newSessionWithNotice(
    String cwd,
    String notice, {
    required SessionRestoreReason reason,
  });

  void report(WorkspaceDiagnostic diagnostic);

  /// Текст сбоя для диагностики восстановления по базовой политике payload
  /// ядра: `metadataOnly` — только метаданные, `full` — замаскированный текст
  /// (design.md change `redesign-protocol-pane`, D3). Сбой `session/load` или
  /// `session/new` несёт текст агента — payload, в журнал он не идёт.
  String diagnosticFailureText(Object error);
}

/// Восстановление рабочего пространства после перезапуска хоста и запись
/// снимка.
///
/// Почему: после перезапуска открытые сессии потеряны, хотя агент их
/// хранит; снимок позволяет вернуться к активной сессии с её транскриптом
/// (строка Must D-03 матрицы паритета; design D6 change
/// `add-session-list-and-reload`).
///
/// Для чего: шаг 1 — [readProject] при старте хоста; шаги 2–4 —
/// [restoreAfterConnect] при первом успешном подключении в запуске; запись
/// снимка — [observe] на каждое изменение `WorkspaceState`.
///
/// Как использовать: создаёт и вызывает `DefaultClientWorkspace`, если хост
/// передал `WorkspaceSnapshotStore`. Пока [readProject] не завершён, снимок не
/// пишется: иначе пустое рабочее пространство стёрло бы снимок прошлого
/// запуска до восстановления.
final class WorkspaceRestorer {
  WorkspaceRestorer(this._store, this._host);

  final WorkspaceSnapshotStore _store;
  final RestoreHost _host;

  /// Снимок прошлого запуска, ещё не восстановленный; `null` — восстанавливать
  /// нечего.
  WorkspaceSnapshot? _restoring;

  /// Сессии снимка, которые в этом запуске ещё не открыты: они остаются в
  /// снимке, пока пользователь их не откроет (ленивая загрузка, D6 шаг 2).
  final _pending = <SessionId, SessionRef>{};

  /// Сессии, удалённые в этом запуске (`forget`): в снимок они не попадают ни
  /// строкой, ни активной (D22 change `add-session-management-actions`).
  /// Идентификаторы сессий не переиспользуются, поэтому набор не чистится.
  final _forgotten = <SessionId>{};

  /// Проект, которому принадлежат [_restoring] и [_pending]; `null` — снимок
  /// без проекта или восстанавливать уже нечего.
  String? _snapshotProject;

  var _started = false;

  /// Хост уже выбрал способ старта — [readProject] или [skip]; второй вызов
  /// любого из них пуст (spec acp-client-kit «Старт без восстановления
  /// рабочего пространства», D9 change `add-app-general-page`).
  var _startChosen = false;

  /// Старт без восстановления выполнен: снимок не читается и не
  /// восстанавливается.
  var _skipped = false;

  /// D4. Запущенную запись доводим до конца. Позднее чтение и откат при
  /// отказе загрузки больше не могут обратиться к другому назначению.
  var _retired = false;

  Future<void> retire() {
    _retired = true;
    return flush();
  }

  /// Первое подключение запуска уже прошло: снимок, дочитанный после него,
  /// не восстанавливается (иначе reconnect отправил бы `session/load` без
  /// действия пользователя).
  var _connectedOnce = false;

  /// [observe] пришёл, пока снимок читался: после чтения состояние нужно
  /// сверить со снимком. Без изменений сверки нет — иначе неудачное чтение
  /// или первый запуск сразу записали бы пустой снимок.
  var _changedWhileReading = false;

  /// Чтение снимка — идущее или завершённое; задано — значит, читать повторно
  /// нельзя. [flush] ждёт его, чтобы закрытие рабочего пространства не
  /// пропустило запись, начатую сразу после чтения.
  Future<String?>? _reading;
  WorkspaceSnapshot? _written;
  WorkspaceSnapshot? _wanted;
  Future<void>? _writing;

  /// Забывает удалённую сессию [id]: после этого она отсутствует в любой
  /// последующей записи снимка — ни в `openSessions`, ни в `activeSessionId`.
  ///
  /// Почему: `deleteSession` рестореру ничего не сообщал, а [_pending] чистился
  /// только при сбое восстановления, смене проекта и [skip] — не открытая в
  /// этом запуске, но удалённая сессия возвращалась после перезапуска строкой
  /// `notLoaded` (D22; персистентный близнец очистки `SessionOrganizationStore`).
  ///
  /// Как использовать: рабочее пространство зовёт после успешного удаления
  /// агентом. Работает и пока [restoreAfterConnect] ждёт `session/load`.
  void forget(SessionId id) {
    _forgotten.add(id);
    _pending.remove(id);
    final snapshot = _restoring;
    if (snapshot != null) {
      _restoring = WorkspaceSnapshot(
        projectDirectory: snapshot.projectDirectory,
        activeSessionId: snapshot.activeSessionId == id
            ? null
            : snapshot.activeSessionId,
        openSessions: [
          for (final session in snapshot.openSessions)
            if (session.id != id) session,
        ],
      );
    }
    _observeCurrent();
  }

  /// Старт без восстановления (D9): снимок прошлого запуска не читается, и
  /// первое подключение ничего по нему не восстанавливает, но запись снимка
  /// разрешена с этого момента.
  ///
  /// Почему запись разрешена: иначе при выключенной настройке «открывать
  /// последний проект» снимок не писался бы, и её включение вернуло бы проект
  /// двухдневной давности. Первая запись заменяет старый снимок текущим.
  ///
  /// Вызов после [readProject] (или повторный) — пустая операция.
  void skip() {
    if (_startChosen) {
      return;
    }
    _startChosen = true;
    _skipped = true;
    _started = true;
    _restoring = null;
    _snapshotProject = null;
    _pending.clear();
  }

  /// Шаг 1: читает снимок и возвращает его проект; битый снимок или
  /// неизвестная версия — диагностика, снимок удаляется.
  ///
  /// После [skip] ничего не читает и возвращает `null`: снимок прошлого
  /// запуска отменён.
  ///
  /// Повторный и одновременный вызовы возвращают результат первого без
  /// повторного чтения (spec acp-client-kit «Старт без восстановления
  /// рабочего пространства»: повторный вызов — пустая операция).
  ///
  /// Если первое подключение запуска прошло, пока снимок читался, сессии
  /// снимка не восстанавливаются ни сейчас, ни при reconnect: проект
  /// возвращается (хост получает его, как требует spec «Восстановление после
  /// перезапуска»), а `session/load` без действия пользователя не уходит.
  ///
  /// Запись снимка разрешается только после чтения (spec acp-client-kit
  /// «Восстановление после перезапуска»: до чтения снимка kit не пишет
  /// снимок). Почему не раньше: изменение состояния во время чтения
  /// (`selectProject`, смена соединения) затёрло бы снимок прошлого запуска,
  /// а дочитанный снимок откатил бы учёт записанного — и запись того же
  /// состояния после восстановления пропускалась бы дедупликацией, оставляя
  /// на диске снимок без сессий. Изменения, пришедшие во время чтения, не
  /// теряются: если они были, после чтения текущее состояние сверяется со
  /// снимком, и другой проект отменяет восстановление, как при выборе до
  /// подключения.
  Future<String?> readProject() {
    if (_skipped) {
      return Future<String?>.value();
    }
    return _reading ??= _readThenStart();
  }

  Future<String?> _readThenStart() async {
    try {
      return await _readProject();
    } finally {
      _started = true;
      if (_changedWhileReading) {
        _changedWhileReading = false;
        _observeCurrent();
      }
    }
  }

  Future<String?> _readProject() async {
    // [skip] во время чтения — пустая операция: способ старта уже выбран.
    _startChosen = true;
    final String? json;
    try {
      json = await _store.read();
    } on Object catch (error) {
      _warn(
        'Failed to read workspace snapshot: ${_host.diagnosticFailureText(error)}',
      );
      return null;
    }
    if (_retired || json == null) {
      return null;
    }
    final WorkspaceSnapshot snapshot;
    try {
      snapshot = WorkspaceSnapshot.decode(json);
    } on FormatException {
      _warn('Workspace snapshot is invalid; starting fresh.');
      await _store.clear();
      return null;
    }
    _written = snapshot;
    if (_connectedOnce) {
      return snapshot.projectDirectory;
    }
    _restoring = snapshot;
    _snapshotProject = snapshot.projectDirectory;
    for (final session in snapshot.openSessions) {
      _pending[session.id] = session;
    }
    return snapshot.projectDirectory;
  }

  /// Шаги 2–4 при первом успешном подключении: сессии снимка — в список,
  /// активная загружается; агент без `loadSession` или ошибка загрузки —
  /// новая сессия с уведомлением. Промпты и ответы на одобрения не
  /// отправляются. Повторный вызов — no-op.
  ///
  /// Исключение (design D10, HIGH-1 change `require-project-folder`): активная
  /// сессия, чей `cwd` не равен проекту снимка (точное равенство строк),
  /// не загружается. Почему: иначе снимок `{project: /work/app, s1: "/"}`
  /// давал бы `session/load(s1, cwd: "/")` без действия пользователя, и
  /// агент получал бы весь диск (Q1 (b)). Ни `session/load`, ни
  /// `session/new` с уведомлением, ни активации: сессия остаётся строкой
  /// `notLoaded` и открывается только явным выбором хоста (в desktop — с
  /// подтверждением D24). Правило не зависит от `loadSession` агента: без
  /// него новая сессия тоже не создаётся.
  Future<void> restoreAfterConnect() async {
    _connectedOnce = true;
    final snapshot = _restoring;
    _restoring = null;
    if (_retired || snapshot == null) {
      return;
    }
    final project = snapshot.projectDirectory ?? _host.current.projectDirectory;
    final active = snapshot.activeSessionId;
    final canLoad = _host.capabilities.loadSession;
    if (canLoad) {
      _host.rememberSessions(snapshot.openSessions);
    } else {
      // Без `loadSession` сессии снимка не открыть ни сейчас, ни по выбору.
      _pending.clear();
    }
    if (active == null || project == null) {
      _observeCurrent();
      return;
    }
    final cwd =
        snapshot.openSessions.where((s) => s.id == active).firstOrNull?.cwd ??
        project;
    if (cwd != project) {
      // D10: при несовпадении выбирается отказ, а не загрузка.
      _observeCurrent();
      return;
    }
    try {
      if (!canLoad) {
        await _host.newSessionWithNotice(
          project,
          'The agent cannot restore sessions; a new session was started.',
          reason: const SessionRestoreReason(
            SessionRestoreCause.agentCannotRestore,
          ),
        );
      } else {
        try {
          await _host.loadSession(active, cwd: cwd);
          // Сессию могли удалить, пока шёл `session/load` (D22): не
          // активируем удалённую.
          if (!_retired && !_forgotten.contains(active)) {
            _host.activate(active);
          }
        } on Object {
          if (_retired) return;
          _pending.remove(active);
          // Удалённая во время загрузки сессия — не сбой восстановления:
          // `loadSession` отвечает ошибкой на поздний ответ (§9, D22), а
          // подменять её новой сессией с уведомлением не нужно.
          if (_forgotten.contains(active)) {
            _observeCurrent();
            return;
          }
          await _host.newSessionWithNotice(
            project,
            'Session ${active.value} could not be restored; '
            'a new session was started.',
            reason: SessionRestoreReason(
              SessionRestoreCause.restoreFailed,
              sessionId: active,
            ),
          );
        }
      }
    } on Object catch (error) {
      _warn(
        'Failed to restore the workspace: ${_host.diagnosticFailureText(error)}',
      );
    }
    _observeCurrent();
  }

  /// Записывает снимок для [state], если он изменился. Проект, отличный от
  /// проекта снимка, отменяет ещё не выполненное восстановление и убирает
  /// неоткрытые сессии снимка из следующей записи.
  void observe(WorkspaceState state) {
    if (_retired) return;
    if (!_started) {
      // Пока снимок читается, изменение только отмечается: запись — после
      // чтения ([readProject]).
      if (_reading != null) {
        _changedWhileReading = true;
      }
      return;
    }
    // Пользователь перешёл в другой проект: сессии снимка принадлежат
    // прошлому, и восстанавливать их в новом проекте нельзя — иначе первое
    // подключение загрузило бы чужие сессии, а при неудаче создало бы
    // `session/new` в папке прошлого проекта.
    final project = state.projectDirectory;
    if (_snapshotProject != null &&
        project != null &&
        project != _snapshotProject) {
      _restoring = null;
      _pending.clear();
      _snapshotProject = null;
    }
    final opened = [
      for (final session in state.sessions)
        if (session.status != SessionStatusView.notLoaded &&
            !_forgotten.contains(session.id))
          SessionRef(id: session.id, cwd: session.cwd),
    ];
    final openedIds = {for (final session in opened) session.id};
    final next = WorkspaceSnapshot(
      projectDirectory: state.projectDirectory ?? _restoring?.projectDirectory,
      activeSessionId: _liveActive(
        state.activeSessionId ?? _restoring?.activeSessionId,
      ),
      openSessions: [
        ...opened,
        for (final session in _pending.values)
          if (!openedIds.contains(session.id)) session,
      ],
    );
    if (next == (_wanted ?? _written)) {
      return;
    }
    _wanted = next;
    _writing ??= _drain();
  }

  SessionId? _liveActive(SessionId? id) =>
      id != null && _forgotten.contains(id) ? null : id;

  /// Сколько [flush] ждёт идущее чтение снимка. Почему есть предел:
  /// хранилище может зависнуть (заблокированный файл, сетевой диск), и
  /// закрытие рабочего пространства не должно зависать вместе с ним (AGENTS.md
  /// §12); значение совпадает с ожиданием проекта в desktop
  /// (`SettingsCubit.projectRestoreTimeout`). Запись изменений, пришедших во
  /// время такого чтения, теряется — закрытие важнее.
  static const readWaitLimit = Duration(seconds: 2);

  /// Дожидается записи снимка, начатой или запрошенной до вызова, а если
  /// снимок ещё читается — и записи, которую начнёт конец чтения (не дольше
  /// [readWaitLimit] на чтение).
  Future<void> flush() async {
    try {
      await _reading?.timeout(readWaitLimit);
    } on Object {
      // Сбой чтения уже обработан в [readProject], а таймаут означает
      // зависшее хранилище: здесь важна только запись.
    }
    await _writing;
  }

  void _observeCurrent() => observe(_host.current);

  /// Записи не накладываются: изменения во время записи склеиваются в одну
  /// следующую запись с последним снимком, а синхронная серия изменений — в
  /// одну запись (старт в следующей микрозадаче). Таймера нет: в тестах UI
  /// он оставался бы висеть, а последняя запись не ждёт паузы.
  Future<void> _drain() async {
    try {
      await Future<void>.value();
      while (true) {
        final next = _wanted;
        if (next == null) {
          break;
        }
        _wanted = null;
        if (next == _written) {
          continue;
        }
        try {
          await _store.write(next.encode());
        } on Object catch (error) {
          _warn(
            'Failed to save workspace snapshot: ${_host.diagnosticFailureText(error)}',
          );
        }
        _written = next;
      }
    } finally {
      _writing = null;
    }
  }

  void _warn(String message) => _host.report(
    WorkspaceDiagnostic(
      severity: DiagnosticSeverity.warning,
      source: 'restore',
      message: message,
    ),
  );
}
