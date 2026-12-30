import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';

import '../domain/approval_policy.dart';
import '../domain/domain_models.dart';
import '../domain/state_machines.dart';
import 'acp_client_exceptions.dart';
import 'application_models.dart';
import 'client_request_host.dart';

/// Что [PermissionRequestHandler] берёт у ядра клиента сверх
/// [ClientRequestHost].
///
/// Почему: одобрение — часть хода, а ходы и сессии меняет не только этот
/// обработчик, но и `session/update`, отмена и `session/load`. Поэтому сессии
/// остаются у ядра, а обработчик читает и сохраняет их через интерфейс.
abstract interface class PermissionRequestHost implements ClientRequestHost {
  /// Снимок всех сессий: обход не ломается от [storeSession].
  List<AcpSession> get sessions;

  /// Сессия или `null`, если ядро её не знает.
  AcpSession? sessionById(SessionId sessionId);

  /// Сессия; неизвестная — `MissingAcpSessionException`.
  AcpSession requireSession(SessionId sessionId);

  /// Сохраняет сессию и публикует её подписчикам.
  void storeSession(AcpSession session);

  /// Возобновляет прерванный ход, если сессия ждёт его продолжения.
  AcpSession resumeTurnIfAwaited(AcpSession session);

  /// Отмена хода [turnId] началась и ещё не закончилась.
  ///
  /// Почему: пока `session/cancel` отправляется, ход ещё не `cancelling`, но
  /// решение по его запросу уже нельзя отправить — ACP требует `cancelled`
  /// (`05-Prompt Turn.md#cancellation`).
  bool isCancellingTurn(PromptTurnId turnId);

  /// Бросает `StateTransitionException`, если соединение сменилось.
  void requireCurrentGeneration(int expectedGeneration);

  /// Отправляет сообщение и сообщает о сбое исключением.
  ///
  /// Почему не [sendResponse]: тот молча отбрасывает устаревший ответ, а хост
  /// обязан узнать, что решение пользователя до агента не дошло.
  Future<void> sendMessage(JsonRpcMessage message);

  /// Пишет предупреждение, если вид вызова клиенту незнаком; возвращает, был
  /// ли он незнаком.
  bool logUnrecognizedToolKind({
    required Object? rawToolCall,
    required String method,
    required String sessionId,
    required String toolCallId,
  });

  /// Сырые данные сообщения для диагностики по базовой политике payload.
  Map<String, Object?> rawPayloadContext(String key, Object? raw);

  /// Как у [ClientRequestHost], но с корреляцией записи.
  @override
  void recordDiagnostic({
    required String message,
    required DiagnosticSeverity severity,
    String? source,
    Object? cause,
    Map<String, Object?> context,
    String? sessionId,
    String? requestId,
    String? toolCallId,
  });
}

/// Запросы агента `session/request_permission` и ответы на них.
///
/// Почему: правило «ровно один ответ, в то же соединение и на тот же вызов»
/// (`AGENTS.md` §10) терялось среди остального протокола внутри
/// `AcpClientApplication`.
///
/// Для чего: единственный владелец карты ждущих ответа запросов и набора
/// обработанных id. Решений не принимает: превращает запрос в
/// [ApprovalRequest] активного хода и ждёт [respond] от хоста; без хода, при
/// отмене и при внутренней ошибке отвечает `cancelled`, то есть отказом.
///
/// Как использовать: создаёт и держит `AcpClientApplication`. [handleRequest]
/// вызывается на входящий запрос, [respond] — на решение хоста, [answer] — при
/// отмене хода. При обрыве — [dropPending]; при замене или отключении
/// соединения — [dropPending] и сразу [forgetRequests], до первого `await`;
/// при закрытии ядра — [forgetRequests]. Класс внутренний, баррель пакета его
/// не экспортирует.
final class PermissionRequestHandler {
  PermissionRequestHandler({
    required PermissionRequestHost host,
    required bool resumeAfterReload,
  }) : _host = host,
       _resumeAfterReload = resumeAfterReload;

  final PermissionRequestHost _host;

  /// См. `AcpClientApplication.resumeAfterReload`: id одобрения тогда включает
  /// поколение соединения.
  final bool _resumeAfterReload;

  /// Запросы, на которые агенту ещё не отвечено: одобрение → id JSON-RPC.
  final _pending = <ApprovalRequestId, JsonRpcId>{};

  /// Все принятые запросы соединения: повтор того же id игнорируется.
  final _handled = <ApprovalRequestId>{};

  /// Решения, которые сейчас отправляются: второе по тому же запросу
  /// отклоняется, а отмена хода ждёт их исхода (D5, D6 change
  /// `serialize-client-sends-and-permission-answers`).
  final _answering = <ApprovalRequestId, Completer<void>>{};

  /// Обрабатывает входящий `session/request_permission`.
  ///
  /// Синхронный: одобрение должно встать в ход до следующего кадра агента.
  void handleRequest(JsonRpcRequest request) {
    // Обрыв уже снял ждущие одобрения, но ход закроется позже, в продолжении
    // `sendPrompt`: одобрение, созданное сейчас, осталось бы без возможности
    // ответить. Отвечать (в том числе `cancelled`) тоже некому; молчание
    // разрешением не является (approval-safety «Запрос разрешения после обрыва
    // соединения»).
    if (_host.isConnectionDead) {
      _host.logStaleEvent(
        'permission_request',
        _host.generation,
        method: request.method,
        requestId: request.id,
        reason: 'connection_lost',
      );
      return;
    }
    try {
      final permissionRequest =
          decodeAcpRequestParams(request) as RequestPermissionRequest;
      final approvalId = _approvalRequestId(request.id);
      if (_handled.contains(approvalId)) {
        return;
      }

      // До проверки активного хода: запрос, отвеченный `cancelled` из-за
      // отсутствия хода, тоже фиксируется (D4).
      final toolKindUnrecognized = _host.logUnrecognizedToolKind(
        rawToolCall: switch (request.params) {
          final Map<Object?, Object?> params => params['toolCall'],
          _ => null,
        },
        method: request.method,
        sessionId: permissionRequest.sessionId.value,
        toolCallId: permissionRequest.toolCall.toolCallId.value,
      );

      // После переподключения агент заново шлёт ожидающий запрос с новым id
      // (§13.5, шаг 8): он возобновляет прерванный ход (D5).
      final known = _host.sessionById(permissionRequest.sessionId);
      final session = known == null ? null : _host.resumeTurnIfAwaited(known);
      final activeTurn = session?.activeTurn;
      // Отменяемый ход отвечает на поздний запрос `cancelled`, как и
      // отсутствующий (05-Prompt Turn.md#cancellation).
      if (session == null ||
          activeTurn == null ||
          activeTurn.status == PromptTurnStatus.cancelling) {
        _sendCancelled(request.id);
        _handled.add(approvalId);
        return;
      }

      final toolCall = _toolCallRecordFromUpdate(
        permissionRequest.toolCall,
        known: activeTurn.toolCalls[permissionRequest.toolCall.toolCallId],
        toolKindUnrecognized: toolKindUnrecognized,
      );
      final approval = ApprovalRequest(
        id: approvalId,
        sessionId: permissionRequest.sessionId,
        turnId: activeTurn.id,
        toolCall: toolCall,
        options: permissionRequest.options,
        riskLevel: toolCall.riskLevel,
        // Ключ `subagent` в запросе — сведения о спрашивающем потомке, не о
        // вызове `agent` (D43 п. 1): в `toolCall.subagentMeta` не попадает.
        subagentRequester: subagentMetaOf(permissionRequest.toolCall.meta),
        critical:
            _isCritical(permissionRequest.meta) ||
            _isCritical(permissionRequest.toolCall.meta),
        requestedAt: DateTime.now(),
      );
      final next = SessionStateMachine.requestApproval(
        session,
        approval,
      ).stateOrThrow;

      _pending[approval.id] = request.id;
      _handled.add(approval.id);
      _host.storeSession(next);
    } on Object catch (error) {
      _sendCancelled(request.id);
      _host.recordDiagnostic(
        message: 'Failed to handle ACP permission request.',
        severity: DiagnosticSeverity.error,
        source: 'application.permission',
        cause: error,
        context: {
          'method': request.method,
          'requestId': request.id.toJsonValue(),
          ..._host.rawPayloadContext('params', request.params),
        },
      );
    }
  }

  /// Отправляет агенту решение хоста и применяет его к ходу.
  ///
  /// Состояние меняется только после удачной отправки: при сбое одобрение
  /// остаётся ждать, и хост может повторить. Запрос резервируется до первого
  /// `await`: иначе второе решение или отмена хода отправили бы второй ответ.
  ///
  /// Бросает `MissingAcpSessionException`, если сессии нет;
  /// `StateTransitionException`, если запрос уже не ждёт ответа (решён, решение
  /// отправляется или ход отменяется), варианта в нём нет или соединение
  /// сменилось; `AcpClientApplicationException`, если ответ не отправлен.
  Future<ApprovalRequest> respond(RespondToPermissionCommand command) async {
    final generation = _host.generation;
    final session = _host.requireSession(command.sessionId);
    final activeTurn = session.activeTurn;
    final approval = activeTurn?.approvals[command.approvalId];
    if (activeTurn == null ||
        approval == null ||
        approval.isResolved ||
        _answering.containsKey(approval.id) ||
        _host.isCancellingTurn(activeTurn.id)) {
      throw const StateTransitionException('permission request is not pending');
    }

    final response = switch (command) {
      SelectPermissionCommand(:final optionId, :final meta) => () {
        _requireOption(approval, optionId);
        return RequestPermissionResponse(
          outcome: RequestPermissionOutcome.selected(
            optionId: optionId,
            meta: meta,
          ),
        );
      }(),
      CancelPermissionCommand(:final meta) => RequestPermissionResponse(
        outcome: const RequestPermissionOutcome.cancelled(),
        meta: meta,
      ),
    };

    final reservation = _answering[approval.id] = Completer<void>();
    try {
      return await _send(command, approval, response, generation);
    } finally {
      // У нового соединения может быть запрос с тем же id одобрения.
      if (identical(_answering[approval.id], reservation)) {
        _answering.remove(approval.id);
      }
      reservation.complete();
    }
  }

  Future<ApprovalRequest> _send(
    RespondToPermissionCommand command,
    ApprovalRequest approval,
    RequestPermissionResponse response,
    int generation,
  ) async {
    try {
      await answer(command.approvalId, response);
    } on Object {
      // Замена соединения сама срывает отправку: для хоста это устаревшее
      // решение, а не сбой, который можно повторить (D8).
      _host.requireCurrentGeneration(generation);
      rethrow;
    }
    _host.requireCurrentGeneration(generation);

    final resolvedAt = DateTime.now();
    final session = _host.requireSession(command.sessionId);
    if (session.activeTurn?.id != approval.turnId) {
      // Агент закончил ход, пока ответ уходил; активным может быть следующий.
      final answered = switch (command) {
        SelectPermissionCommand(:final optionId) => approval.copyWith(
          status: ApprovalStatus.selected,
          selectedOptionId: optionId,
          resolvedAt: resolvedAt,
        ),
        CancelPermissionCommand() => approval.copyWith(
          status: ApprovalStatus.cancelled,
          resolvedAt: resolvedAt,
        ),
      };
      settleEndedTurn(answered);
      return answered;
    }

    final resolved = switch (command) {
      SelectPermissionCommand(:final optionId) =>
        SessionStateMachine.selectApproval(
          session,
          approvalId: command.approvalId,
          optionId: optionId,
          resolvedAt: resolvedAt,
        ).stateOrThrow,
      CancelPermissionCommand() => SessionStateMachine.cancelApproval(
        session,
        approvalId: command.approvalId,
        resolvedAt: resolvedAt,
      ).stateOrThrow,
    };

    _host.storeSession(resolved);
    return resolved.activeTurn!.approvals[command.approvalId]!;
  }

  /// Записывает ответ [answered], если его ход закончился, пока ответ уходил.
  ///
  /// Для отмены хода и [respond]: статус одобрения соответствует ответу,
  /// который получил агент. Активный ход не меняет.
  void settleEndedTurn(ApprovalRequest answered) {
    final session = _host.sessionById(answered.sessionId);
    if (session == null) return;
    final result = SessionStateMachine.settleEndedTurnApproval(
      session,
      answered,
    );
    if (result is AppliedStateTransition<AcpSession>) {
      _host.storeSession(result.state);
    }
  }

  /// Отправляет [response] на запрос [approvalId]; ход не меняет.
  ///
  /// Для отмены хода: `cancelTurn` сначала ждёт [decisionsSent], затем отвечает
  /// `cancelled` на каждый нерешённый запрос. Ошибки — как у [respond].
  Future<void> answer(
    ApprovalRequestId approvalId,
    RequestPermissionResponse response,
  ) async {
    final requestId = _pending[approvalId];
    if (requestId == null) {
      throw const StateTransitionException('permission request is not pending');
    }
    final generation = _host.generation;

    try {
      await _host.sendMessage(
        encodeAcpResponse(
          id: requestId,
          method: sessionRequestPermissionMethod,
          result: response,
        ),
      );
    } on Object catch (error) {
      _host.recordDiagnostic(
        message: 'Failed to send ACP response $sessionRequestPermissionMethod.',
        severity: DiagnosticSeverity.error,
        source: 'application.permission',
        cause: error,
        requestId: requestId.toJsonValue().toString(),
        context: {
          'method': sessionRequestPermissionMethod,
          'requestId': requestId.toJsonValue(),
          'approvalId': approvalId.value,
        },
      );
      throw AcpClientApplicationException(
        'Failed to send ACP response $sessionRequestPermissionMethod.',
        cause: error,
      );
    }

    // Соединение могло смениться, пока уходил ответ: карты уже очищены для
    // нового соединения, и устаревший id в них не возвращается.
    if (generation == _host.generation) {
      _pending.remove(approvalId);
      _handled.add(approvalId);
    }
  }

  /// Снимает ожидающие одобрения: запрос принадлежит оборванному соединению.
  ///
  /// Почему: ответ на `session/request_permission` возможен только в том
  /// соединении, которое его прислало (D22 change `require-project-folder`);
  /// без снятия сессия, не восстановленная в новом соединении, навсегда
  /// сохраняла бы одобрение, на которое некуда ответить, а позднее решение
  /// ушло бы в чужое соединение (AGENTS.md §9, §10).
  ///
  /// Для чего: источник истины сессии — одобрение становится `cancelled`
  /// (ход возвращается из `awaitingApproval`), поэтому проекции хостов,
  /// `respondToPermission` и `session/load` видят одно состояние. Следующий
  /// `session/load` пересоберёт ход по реплею агента. Журнал содержит только
  /// идентификаторы, без аргументов вызова.
  void dropPending(String reason) {
    final dropped = <(AcpSession, ApprovalRequest)>[];
    for (final session in _host.sessions) {
      var updated = session;
      for (final turn in session.turns) {
        for (final approval in turn.approvals.values) {
          if (approval.status != ApprovalStatus.pending) {
            continue;
          }
          final result = SessionStateMachine.cancelApproval(
            updated,
            approvalId: approval.id,
            resolvedAt: DateTime.now(),
          );
          if (result is AppliedStateTransition<AcpSession>) {
            updated = result.state;
            dropped.add((session, approval));
          }
        }
      }
      if (!identical(updated, session)) {
        _host.storeSession(updated);
      }
    }
    // После цикла: запись о снятии появляется, когда сняты уже все одобрения.
    for (final (session, approval) in dropped) {
      _host.recordDiagnostic(
        message: 'Pending permission request dropped: $reason',
        severity: DiagnosticSeverity.warning,
        source: 'application.permission',
        sessionId: session.id.value,
        toolCallId: approval.toolCall.id.value,
        context: {
          'sessionId': session.id.value,
          'approvalId': approval.id.value,
          'toolCallId': approval.toolCall.id.value,
        },
      );
    }
  }

  /// Ждёт исхода решений по запросам [approvals], которые уже отправляются.
  ///
  /// Ошибок не бросает: их получает вызвавший [respond].
  Future<void> decisionsSent(Iterable<ApprovalRequestId> approvals) =>
      Future.wait([for (final id in approvals) ?_answering[id]?.future]);

  /// Забывает все запросы соединения: у нового нумерация id начинается заново,
  /// и старый id проглотил бы его запрос.
  void forgetRequests() {
    _pending.clear();
    _handled.clear();
    _answering.clear();
  }

  void _sendCancelled(JsonRpcId requestId) {
    final response = _host
        .sendMessage(
          encodeAcpResponse(
            id: requestId,
            method: sessionRequestPermissionMethod,
            result: const RequestPermissionResponse(
              outcome: RequestPermissionOutcome.cancelled(),
            ),
          ),
        )
        .catchError((Object error) {
          _host.recordDiagnostic(
            message:
                'Failed to send cancelled ACP response $sessionRequestPermissionMethod.',
            severity: DiagnosticSeverity.error,
            source: 'application.permission',
            cause: error,
            requestId: requestId.toJsonValue().toString(),
            context: {
              'method': sessionRequestPermissionMethod,
              'requestId': requestId.toJsonValue(),
            },
          );
        });
    unawaited(response);
  }

  ApprovalRequestId _approvalRequestId(JsonRpcId requestId) {
    // После reconnect нумерация запросов агента начинается заново.
    // Старый ответ из UI не должен разрешить новый запрос с тем же RPC id.
    if (_resumeAfterReload) {
      final value = requestId.toJsonValue();
      final type = value is String ? 's' : 'n';
      return ApprovalRequestId('permission-${_host.generation}-$type-$value');
    }
    return ApprovalRequestId('permission-${requestId.toJsonValue()}');
  }

  /// Запись вызова для запроса одобрения; [known] — запись хода с тем же
  /// `toolCallId`. Риск считает общее правило `ApprovalPolicy` (review 6b,
  /// L-1): запрос без `kind` берёт вид известного вызова, а риск не ниже
  /// уже известного.
  ///
  /// [toolKindUnrecognized] (D9 change `tolerate-unknown-tool-kind`): вид в
  /// запросе был незнаком кодеку и сведён к `other`; метка берётся из [known]
  /// (без записи — `other`), а риск по-прежнему `max(риск записи, unknown)`
  /// из `kind: other` в DTO. Явный `other` агента признака не получает и
  /// перезаписывает вид.
  ToolCallRecord _toolCallRecordFromUpdate(
    ToolCallUpdate update, {
    ToolCallRecord? known,
    bool toolKindUnrecognized = false,
  }) {
    final riskLevel = ApprovalPolicy.classifyToolCallUpdateWithin(
      known,
      update,
    );
    return ToolCallRecord(
      id: update.toolCallId,
      title: update.title ?? update.toolCallId.value,
      kind: toolKindUnrecognized && known != null
          ? known.kind
          : update.kind ?? known?.kind ?? ToolKind.other,
      status: update.status ?? ToolCallStatus.pending,
      riskLevel: riskLevel,
      content: update.content ?? const [],
      locations: update.locations ?? const [],
      rawInput: update.rawInput,
      rawOutput: update.rawOutput,
      // Итог вызова `agent` переносится из известной записи, а ключ запроса —
      // нет: он описывает спрашивающего потомка (D43 п. 1).
      subagentMeta: known?.subagentMeta,
      parentToolCallId: known?.parentToolCallId,
    );
  }

  void _requireOption(ApprovalRequest approval, PermissionOptionId optionId) {
    final hasOption = approval.options.any((option) {
      return option.optionId == optionId;
    });
    if (!hasOption) {
      throw const StateTransitionException(
        'permission option is not available for this request',
      );
    }
  }
}

/// `_meta.codelab.critical: true` запроса одобрения: так Dart-агент помечает
/// опасные команды (`AcpPermissionGate`). Только булево `true` — признак;
/// чужие значения игнорируются (forward compatibility `_meta`).
bool _isCritical(Map<String, Object?>? meta) {
  final codelab = meta?['codelab'];
  return codelab is Map && codelab['critical'] == true;
}
