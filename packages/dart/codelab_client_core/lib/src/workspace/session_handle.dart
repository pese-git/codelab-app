import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';

import '../queue/prompt_queue.dart';
import 'client_workspace_exception.dart';
import 'workspace_state.dart';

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
