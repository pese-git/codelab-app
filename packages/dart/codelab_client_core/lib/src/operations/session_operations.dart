import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';

import '../backend/agent_backend.dart';
import '../connection/connection_profile.dart';
import '../workspace/client_workspace_exception.dart';

/// Набор операций над сессиями, доступных на текущем соединении.
///
/// Почему: агенты разной природы (встроенный, локальный процесс, удалённый
/// сервер) умеют разное; UI должен показывать ровно то, что умеет конкретный
/// бэкенд, и не знать, чей это бэкенд (design.md change
/// `add-session-management-actions`, D12).
///
/// Для чего: результат [SessionOperationsProvider.capabilities]; значение
/// неизменяемое и привязано к [generation] соединения, на котором вычислено.
///
/// Как использовать: читать заново при каждом решении «показать пункт»,
/// не хранить — набор пересчитывается на каждом поколении соединения.
final class SessionOperationCapabilities {
  const SessionOperationCapabilities({
    required this.generation,
    this.list = false,
    this.load = false,
    this.rename = false,
    this.delete = false,
    this.archiveOnAgent = false,
  });

  /// Поколение соединения, на котором вычислен набор.
  final int generation;

  /// `session/list` доступен (`sessionCapabilities.list`).
  final bool list;

  /// `session/load` доступен (`loadSession`).
  final bool load;

  /// `_codelab/session/rename` согласован (`sessionActions`, D3).
  final bool rename;

  /// `_codelab/session/delete` согласован (`sessionActions`, D3).
  final bool delete;

  /// Архив — состояние сессии на агенте (`sessionActions`); иначе он
  /// деградирует к client-local `archivedLocal` (D4).
  final bool archiveOnAgent;

  /// Архивирование доступно всегда: на агенте или client-local.
  ///
  /// Это факт возможности, а НЕ источник доступности пункта меню: показ
  /// «Archive» в строке решает `SessionSummaryView.canArchive` (Ready-гейтинг,
  /// вариант «б», D21), а не этот геттер.
  bool get archive => true;

  /// Организация (закрепление, непрочитано) — клиентская возможность и
  /// от агента не зависит (D4, D18).
  ///
  /// Как и [archive], не источник доступности меню: pin/непрочитано всегда
  /// client-local, а показ пунктов решает строка (`SessionSummaryView`),
  /// не этот геттер (вариант «б», D21).
  bool get organization => true;
}

/// Куда ушло архивирование ([SessionOperationsProvider.archive]).
enum SessionArchiveTarget {
  /// Запрос `_codelab/session/archive` отправлен агенту и принят.
  agent,

  /// Расширение не согласовано: запрос НЕ отправлен, вызывающий ставит
  /// client-local `archivedLocal` (D4).
  clientLocal,
}

/// Итог [SessionOperationsProvider.archive].
final class SessionArchiveResult {
  const SessionArchiveResult({required this.target, required this.generation});

  final SessionArchiveTarget target;

  /// Поколение соединения на момент отправки (для [SessionArchiveTarget.agent])
  /// или принятия решения о деградации.
  final int generation;
}

/// Операция недоступна на текущем соединении: агент не подтвердил
/// `sessionActions`.
///
/// Почему: вызов без согласования — ошибка вызывающего, а не протокола;
/// кадр не отправляется (spec acp-protocol-client «Агент не подтвердил
/// расширение»).
///
/// Для чего: хост различает «агент не умеет» и сбои транспорта/агента;
/// подкласс [ClientWorkspaceException], поэтому общий `catch` хоста его
/// ловит.
class SessionOperationUnsupportedException extends ClientWorkspaceException {
  const SessionOperationUnsupportedException(this.operation)
    : super('The agent does not support session operation "$operation".');

  /// `rename`, `delete`, `archive`.
  final String operation;
}

/// Универсальный интерфейс агент-сторонних операций над сессией.
///
/// Почему: журнал сессии принадлежит агенту, а агент работает в трёх режимах
/// — встроенный (журнал на машине клиента), stdio-процесс, удалённый
/// WebSocket (журнал на чужом хосте). Клиент во всех трёх говорит одним
/// языком — ACP поверх резолвнутого транспорта — и НЕ трогает файловую
/// систему (D12, D13).
///
/// Для чего: единая точка расширения. UI и kit зависят только от этого
/// интерфейса и [capabilities]; добавить операцию волны 2 или иной бэкенд
/// (например REST, D15) — значит расширить интерфейс, а не потребителей.
/// Все операции — по `sessionId` БЕЗ загрузки сессии (D14). Провайдер не
/// хранит состояния сессий: список и `SessionView` ведёт рабочее
/// пространство, провайдер исполняет операцию и возвращает результат или
/// ошибку.
///
/// Как использовать: `ClientWorkspace.sessionOperations`; операции kit
/// (`renameSession`, `archiveSession`, `deleteSession`) идут через него.
abstract interface class SessionOperationsProvider {
  /// Профиль, по которому провайдер разрешён; `null` — хост ведёт ядро сам.
  ConnectionProfile? get profile;

  /// Набор операций текущего соединения; считается при каждом обращении.
  SessionOperationCapabilities get capabilities;

  /// Страница `session/list`.
  Future<SessionListPage> list({String? cwd, String? cursor});

  /// `session/load` — открытие транскрипта; для действий над сессией не
  /// нужен (D14).
  Future<AcpSession> load(SessionId id, {required String cwd});

  /// `_codelab/session/rename`; без согласования —
  /// [SessionOperationUnsupportedException].
  Future<SessionActionReply> rename(
    SessionId id, {
    required String cwd,
    required String title,
  });

  /// Архив: при согласованном `sessionActions` — `_codelab/session/archive`,
  /// иначе ничего не отправляется и возвращается
  /// [SessionArchiveTarget.clientLocal] (D4).
  Future<SessionArchiveResult> archive(
    SessionId id, {
    required String cwd,
    required bool archived,
  });

  /// `_codelab/session/delete`; без согласования —
  /// [SessionOperationUnsupportedException]. Занятая сессия —
  /// `SessionActionException.isBusy`.
  Future<SessionActionReply> delete(SessionId id, {required String cwd});
}

/// Выбирает провайдера по профилю подключения.
///
/// Почему: «резолв по профилю» (D12) — тот же путь, что у транспорта; сейчас
/// профиль решает лишь привязку, а реализация одна (ACP).
///
/// Для чего: хост или тест подставляет другую реализацию без правки kit.
///
/// Как использовать: `ClientWorkspace(sessionOperations: …)`; по умолчанию
/// [AcpSessionOperationsResolver].
abstract interface class SessionOperationsResolver {
  SessionOperationsProvider resolve(
    ConnectionProfile? profile,
    AgentBackend backend,
  );
}

/// Резолвер по умолчанию: ACP-провайдер для любого профиля.
final class AcpSessionOperationsResolver implements SessionOperationsResolver {
  const AcpSessionOperationsResolver();

  @override
  SessionOperationsProvider resolve(
    ConnectionProfile? profile,
    AgentBackend backend,
  ) => AcpSessionOperationsProvider(backend, profile: profile);
}

/// Провайдер поверх соединения [AgentBackend] (ACP).
///
/// Почему: один путь для embedded, stdio и ws — различается только транспорт
/// под соединением (D12).
///
/// Для чего: тонкий фасад без состояния; согласованные расширения и поколение
/// читает из `AgentBackend.connectionState` при каждом обращении.
///
/// Как использовать: через [AcpSessionOperationsResolver]; создаётся дёшево.
final class AcpSessionOperationsProvider implements SessionOperationsProvider {
  const AcpSessionOperationsProvider(this._backend, {this.profile});

  final AgentBackend _backend;

  @override
  final ConnectionProfile? profile;

  @override
  SessionOperationCapabilities get capabilities {
    final state = _backend.connectionState;
    if (state is! ClientConnectionReady) {
      return SessionOperationCapabilities(generation: _backend.generation);
    }
    final agent = state.capabilities;
    final actions = state.codelabExtensions.sessionActions;
    return SessionOperationCapabilities(
      generation: _backend.generation,
      list: agent.sessionCapabilities.list != null,
      load: agent.loadSession,
      rename: actions,
      delete: actions,
      archiveOnAgent: actions,
    );
  }

  @override
  Future<SessionListPage> list({String? cwd, String? cursor}) =>
      _backend.listSessions(cwd: cwd, cursor: cursor);

  @override
  Future<AcpSession> load(SessionId id, {required String cwd}) =>
      _backend.loadSession(LoadSessionCommand(sessionId: id, cwd: cwd));

  /// Без `Ready` возможности неизвестны «сейчас»: это не «агент не умеет», и
  /// деградировать к client-local архиву нельзя (действие пропало бы после
  /// возврата к агенту с расширением).
  void _requireReady(String operation) {
    if (_backend.connectionState is! ClientConnectionReady) {
      throw ClientWorkspaceException(
        'Connect an agent before the session operation "$operation".',
      );
    }
  }

  @override
  Future<SessionActionReply> rename(
    SessionId id, {
    required String cwd,
    required String title,
  }) async {
    _requireReady('rename');
    if (!capabilities.rename) {
      throw const SessionOperationUnsupportedException('rename');
    }
    return _backend.requestRenameSession(sessionId: id, cwd: cwd, title: title);
  }

  @override
  Future<SessionArchiveResult> archive(
    SessionId id, {
    required String cwd,
    required bool archived,
  }) async {
    _requireReady('archive');
    final caps = capabilities;
    if (!caps.archiveOnAgent) {
      return SessionArchiveResult(
        target: SessionArchiveTarget.clientLocal,
        generation: caps.generation,
      );
    }
    final reply = await _backend.requestArchiveSession(
      sessionId: id,
      cwd: cwd,
      archived: archived,
    );
    return SessionArchiveResult(
      target: SessionArchiveTarget.agent,
      generation: reply.generation,
    );
  }

  @override
  Future<SessionActionReply> delete(SessionId id, {required String cwd}) async {
    _requireReady('delete');
    if (!capabilities.delete) {
      throw const SessionOperationUnsupportedException('delete');
    }
    return _backend.requestDeleteSession(sessionId: id, cwd: cwd);
  }
}
