import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

import 'subagent_views.dart';

part 'transcript_item.freezed.dart';

/// Элемент транскрипта сессии для отображения.
///
/// Почему: UI и CLI показывают один и тот же транскрипт, а сырые
/// `session/update` и read-модель ядра клиента — протокольные данные, не
/// представление (`AGENTS.md` §7). Проекция в элементы — логика kit
/// (spec acp-client-kit «Инкрементальная проекция транскрипта»).
///
/// Для чего: `SessionView.transcript`. Порядок — порядок ходов сессии; в
/// ходе — промпт, затем элементы по порядку обновлений агента, затем
/// одобрения вызовов, о которых агент не объявлял, и итоговое уведомление.
///
/// Как использовать: хост отображает элементы через `switch`; [id]
/// стабилен, пока элемент живёт (растущий текст сохраняет id), и подходит
/// как ключ виджета.
@freezed
sealed class TranscriptItem with _$TranscriptItem {
  const TranscriptItem._();

  /// Текст промпта пользователя.
  const factory TranscriptItem.user({
    required String id,
    required String text,
  }) = UserItem;

  /// Сплошной отрезок `agent_message_chunk` подряд.
  const factory TranscriptItem.agentText({
    required String id,
    required String text,
  }) = AgentTextItem;

  /// Сплошной отрезок `agent_thought_chunk` подряд.
  const factory TranscriptItem.thought({
    required String id,
    required String text,
  }) = ThoughtItem;

  /// Вызов инструмента; [details] — `null`, если ядро не знает записи вызова.
  const factory TranscriptItem.toolCall({
    required String id,
    required ToolCallId toolCallId,
    required String title,
    ToolCallView? details,
    ApprovalStateView? approval,

    /// Одобрения потомков, спросивших под этой строкой `agent` корня:
    /// ожидающие и решённые в порядке прихода (D43 п. 2). Панель решения у
    /// запроса потомка одна — блок под строкой корня; при дереве вызовов
    /// (итерация 5) то же одобрение лежит и в [approval] вложенной строки
    /// (там — только ожидание и исход, D47 Т9). Без дерева поле — единственное
    /// место его одобрения. У прочих строк пусто.
    @Default(<ApprovalStateView>[]) List<ApprovalStateView> childApprovals,

    /// Вложенные элементы дерева вызовов потомков в порядке прихода `tool_call`:
    /// [ToolCallItem] потомков и [TaskOpsItem] их операций со списком (слияние
    /// только у соседей одного родителя, D48 п. 3). Дерево строится по
    /// `parentToolCallId` кадров (D21); вызов с неизвестным родителем остаётся
    /// на верхнем уровне. Пусто у вызовов без потомков и у клиентов без
    /// согласия на дерево (агент кадров потомков не шлёт).
    @Default(<TranscriptItem>[]) List<TranscriptItem> children,

    /// «Хвост» вызова `agent` (D25): три последних вызова поддерева по порядку
    /// прихода `tool_call` и число остальных. Хост показывает его у
    /// работающего вызова вместо строки прогресса; пуст без вызовов потомков.
    @Default(SubagentTailView()) SubagentTailView tail,

    /// Число вызовов поддерева, включая вложенные `agent` и операции со
    /// списком (D47 Т9) — для счётчика `N tool calls`; совпадает с
    /// `summary.toolCalls` итога (D24), поэтому счётчик не прыгает на финале.
    @Default(0) int subtreeCalls,
  }) = ToolCallItem;

  /// Операция со списком задач: тихая строка вместо вызова `think`
  /// (design.md change `add-subagents-and-tasks`, D27).
  ///
  /// Поля — id пунктов (`_meta.codelab.task.id`): [added] — добавленные,
  /// [completed] — ставшие `completed`, [removed] — удалённые, [updated] —
  /// прочие изменённые. Подряд идущие операции сливаются в один элемент
  /// (поля объединяются); [id] — id первого. Текст — [TaskOpsItemText.text].
  const factory TranscriptItem.taskOps({
    required String id,
    @Default(<String>[]) List<String> added,
    @Default(<String>[]) List<String> completed,
    @Default(<String>[]) List<String> removed,
    @Default(<String>[]) List<String> updated,
  }) = TaskOpsItem;

  /// Итог хода, который не виден из обновлений агента.
  ///
  /// [failure] заполнен только у [NoticeKind.error]: по нему хост строит
  /// заголовок заметки, а [text] остаётся нейтральной строкой для CLI
  /// (design D3 change `add-connection-and-error-states`). [reason] — причина
  /// заметок `emptyTurn`, `turnStopped`, `detached`, `reconnected` (D6 change
  /// `add-desktop-localization`); у остальных `null`.
  const factory TranscriptItem.notice({
    required String id,
    required NoticeKind kind,
    required String text,
    PromptFailure? failure,
    NoticeReason? reason,
  }) = NoticeItem;
}

/// «Хвост» вызова `agent` (D25, D47 Т9).
///
/// Почему: пока потомок работает, человеку нужно видеть, что он делает сейчас,
/// не раскрывая дерево; строка прогресса агента несёт токены, которых хвост
/// не показывает (Q15), а разбирать её клиент не вправе.
///
/// Для чего: [calls] — три последних вызова поддерева по порядку прихода их
/// `tool_call` (включая вложенные `agent` и операции со списком задач:
/// «вызовами поддерева считаются все вызовы потомков», acp-client-kit «Итог и
/// хвост субагента», D48 п. 3), [moreCount] — число остальных вызовов
/// поддерева (`+N more tool calls`). Пустой, пока вызовов потомков нет.
///
/// [operations] — подмножество [calls], которое является операциями со
/// списком задач: `toolCallId → тихая строка` ([TaskOpsItem] одной операции,
/// без слияния с соседними). Хост рисует такой элемент хвоста тихой строкой
/// (`item.text`), а не обычным вызовом `think`.
///
/// Как использовать: читать из [ToolCallItem.tail]; элементы хвоста — плоские
/// строки без вложенных [ToolCallItem.children].
final class SubagentTailView {
  const SubagentTailView({
    this.calls = const [],
    this.moreCount = 0,
    this.operations = const {},
  });

  final List<ToolCallItem> calls;
  final int moreCount;
  final Map<ToolCallId, TaskOpsItem> operations;

  @override
  bool operator ==(Object other) =>
      other is SubagentTailView &&
      other.moreCount == moreCount &&
      other.calls.length == calls.length &&
      other.operations.length == operations.length &&
      [
        for (var i = 0; i < calls.length; i++) calls[i] == other.calls[i],
      ].every((same) => same) &&
      operations.entries.every((e) => other.operations[e.key] == e.value);

  @override
  int get hashCode => Object.hash(
    moreCount,
    Object.hashAll(calls),
    Object.hashAllUnordered([
      for (final e in operations.entries) Object.hash(e.key, e.value),
    ]),
  );

  @override
  String toString() => 'SubagentTailView($calls, +$moreCount)';
}

/// Текст тихой строки операций со списком задач (D27).
///
/// Почему: текст один для app, REPL и TUI, поэтому строится в kit, а не в
/// хостах. Для чего: «Task #3 added to the plan», «Tasks #1–#4 added to the
/// plan» (подряд идущие id — диапазоном, иначе списком `#1, #3`), «Task #2
/// done», «Task #2 removed», «Task #2 updated»; части идут в этом порядке и
/// объединяются через `; `.
extension TaskOpsItemText on TaskOpsItem {
  String get text => [
    if (added.isNotEmpty) '${_tasks(added)} added to the plan',
    if (completed.isNotEmpty) '${_tasks(completed)} done',
    if (removed.isNotEmpty) '${_tasks(removed)} removed',
    if (updated.isNotEmpty) '${_tasks(updated)} updated',
  ].join('; ');
}

String _tasks(List<String> ids) =>
    '${ids.length == 1 ? 'Task' : 'Tasks'} ${_idList(ids)}';

String _idList(List<String> ids) {
  final numbers = [for (final id in ids) int.tryParse(id)];
  final consecutive =
      ids.length > 1 &&
      !numbers.contains(null) &&
      [
        for (var i = 1; i < numbers.length; i++) numbers[i]! - numbers[i - 1]!,
      ].every((step) => step == 1);
  return consecutive
      ? '#${ids.first}–#${ids.last}'
      : ids.map((id) => '#$id').join(', ');
}

/// Состояние вызова инструмента в элементе транскрипта.
@freezed
abstract class ToolCallView with _$ToolCallView {
  const factory ToolCallView({
    required ToolKind kind,
    required ToolCallStatusView status,

    /// Команда из `rawInput.command`, если агент её прислал.
    String? command,

    /// `rawInput` вызова как пришёл от агента; источник детали строки
    /// инструмента (`ToolRowFormatter`, `dart-agent-and-clients` §12.1.6).
    /// Клиенты не показывают его как есть.
    Map<String, Object?>? rawInput,

    /// Пути из `locations` вызова в порядке прихода.
    @Default(<String>[]) List<String> paths,

    /// Тексты элементов `content` с текстовым блоком в порядке прихода:
    /// вывод вызова, причина отказа или ошибки.
    @Default(<String>[]) List<String> textOutput,

    /// Признак вызова `agent` из `_meta.codelab.subagent` первого кадра
    /// (D28); `null` — обычный вызов (сторонний агент).
    SubagentCallView? subagentCall,

    /// Итог субагента из финального обновления (D24); `null` без итога.
    SubagentSummaryView? subagentSummary,

    /// Причина отказа субагента из `_meta.codelab.subagent.failure`
    /// (`parseSubagentFailure`); `null` без неё.
    String? subagentFailure,

    /// Спрашивающий потомок вызова, объявленного только запросом разрешения
    /// (D15, D43 п. 1); не меняет [subagentCall]. Остаётся после решения.
    SubagentRequester? subagent,

    /// `_meta.codelab.parentToolCallId` кадров вызова (D21, D47 Т9); `null` —
    /// вызов корня.
    String? parentToolCallId,

    /// Вывод терминалов, встроенных в вызов блоками `terminal` текущего
    /// `content`, в порядке блоков и без повторов (change
    /// `show-terminal-output-in-tool-call`, D2). Пуст, если `content` заменён
    /// без блока терминала. Не влияет на [textOutput].
    @Default(<TerminalOutputView>[]) List<TerminalOutputView> terminals,

    /// Вывод фоновой задачи на машине агента (модель B): кадры вызова несут
    /// `_meta.codelab.background` с `kind: "local"`, а расширение `background`
    /// согласовано (change `stream-background-job-output`, D17). `null` —
    /// вывода нет: метки нет, `kind` другой (терминал клиента показывает
    /// [terminals]) или расширение не согласовано.
    BackgroundJobOutputView? backgroundOutput,

    /// Можно ли остановить фоновую задачу вызова через
    /// `ClientWorkspace.stopBackgroundJob` (D13, D17): `background`
    /// согласован, вызов несёт метку с `jobId`, а задача клиенту не известна
    /// как завершённая. Только блок `terminal` без метки остановки не
    /// даёт — убийство терминала в обход агента запрещено.
    @Default(false) bool canStopBackground,

    /// Агент потерял терминал этой задачи. Это не ошибка запуска exec.
    @Default(false) bool backgroundLost,
  }) = _ToolCallView;
}

/// Вывод встроенного терминала для строки вызова.
///
/// Почему: join «блок `terminal` вызова + снимок ядра клиента» должен быть один
/// на app и CLI, а решение «вывод недоступен» не должно приниматься в виджете
/// (D2, `codelab_ui` AGENTS.md §2).
///
/// Для чего: `ToolCallView.terminals`. [TerminalOutputView.available] — снимок
/// есть и привязан к этому вызову (D4), текст уже очищен `terminalDisplayText`
/// (D8). [TerminalOutputView.unavailable] — снимка нет, он вытеснен или не
/// привязан к вызову (реплей `session/load`).
///
/// Как использовать: хост отображает через `switch`; освобождение терминала
/// (`released`) в представление не выносится — для показа важен только статус
/// процесса (D2).
@freezed
sealed class TerminalOutputView with _$TerminalOutputView {
  const factory TerminalOutputView.available({
    required String terminalId,
    required String text,
    required bool truncated,
    required TerminalStatusView status,
  }) = TerminalOutputViewAvailable;

  const factory TerminalOutputView.unavailable({required String terminalId}) =
      TerminalOutputViewUnavailable;
}

/// Вывод фоновой задачи модели B для строки вызова.
///
/// Почему: процесс задачи у агента, терминала клиента у него нет, поэтому
/// форма `TerminalOutputView` без `terminalId` (подставлять `jobId` в поле с
/// семантикой ACP нельзя, `AGENTS.md` §7). Отдельное публичное поле вывода в
/// `SessionView` не вводится: UI получает его только через `ToolCallView`
/// (design.md change `stream-background-job-output`, D17, D21).
///
/// Для чего: [BackgroundJobOutputView.available] — очищенный хвост вывода
/// (правила `terminalDisplayText`, до 65 536 символов), `truncated` (начало
/// отброшено пределом или пропуском вывода) и статус процесса;
/// [BackgroundJobOutputView.unavailable] — вывода нет и не будет (задача из
/// журнала `session/load` со `state`, отличным от `running`, либо вытеснена
/// пределом завершённых задач).
///
/// Как использовать: хост отображает через `switch` той же карточкой, что и
/// `TerminalOutputView`; текст не маскируется (решение Q13).
@freezed
sealed class BackgroundJobOutputView with _$BackgroundJobOutputView {
  const factory BackgroundJobOutputView.available({
    required String text,
    required bool truncated,
    required TerminalStatusView status,
  }) = BackgroundJobOutputViewAvailable;

  const factory BackgroundJobOutputView.unavailable() =
      BackgroundJobOutputViewUnavailable;
}

/// Состояние процесса терминала для отображения (D7).
///
/// Без «освобождён» и «убит клиентом»: статус выхода сообщает ОС
/// (acp-terminal-client «Принудительное завершение terminal-процесса»); при
/// гибели по сигналу [exited] несёт [signal], а не код.
@freezed
sealed class TerminalStatusView with _$TerminalStatusView {
  const factory TerminalStatusView.running() = TerminalStatusViewRunning;

  const factory TerminalStatusView.exited({int? exitCode, String? signal}) =
      TerminalStatusViewExited;
}

/// Статус вызова для отображения.
///
/// [cancelled] — вызов не закончился: в ACP такого статуса нет. Два источника:
/// `session/cancel` клиента (ядро хранит `failed` с флагом
/// `cancelledByClient`, fix-prompt-cancel-tool-calls/design.md, D3) и признак
/// агента `_meta.codelab.outcome: "cancelled"` у `failed`-кадра, в том числе
/// при реплее `session/load` (add-subagents-and-tasks, D41 п. 1).
enum ToolCallStatusView { queued, running, succeeded, failed, cancelled }

/// Одобрение вызова инструмента, встроенное в его элемент.
@freezed
sealed class ApprovalStateView with _$ApprovalStateView {
  const ApprovalStateView._();

  /// Ждёт ответа пользователя. [focused] — самое раннее ожидающее одобрение
  /// хода: только оно отвечает на клавиши одобрения
  /// (embed-approval-in-thread/design.md, Decision 6). [critical] — агент
  /// пометил запрос `_meta.codelab.critical: true`; headless-политика
  /// `allow-all` такой запрос отклоняет (design.md change `add-codelab-cli`,
  /// D9, D14).
  const factory ApprovalStateView.pending({
    required ApprovalRequestId approvalId,
    required SessionId sessionId,
    required ApprovalRiskLevel risk,
    String? command,
    Map<String, Object?>? rawInput,
    required List<PermissionOption> options,
    required bool focused,
    @Default(false) bool critical,

    /// Спрашивающий потомок (`_meta.codelab.subagent` запроса, D15); `null` —
    /// запрос корня или стороннего агента.
    SubagentRequester? subagent,

    /// Заголовок вызова запроса (`toolCall.title`, с префиксом D8). Нужен, когда
    /// строки вызова в ленте нет: у запроса потомка вызов лежит под строкой
    /// `agent` корня (D43 п. 2), и без заголовка человек не видит, какой
    /// инструмент разрешает.
    String? toolTitle,
  }) = PendingApprovalView;

  /// Решено; [label] — имя выбранного варианта, `Cancelled` или `Resolved`,
  /// [outcome] — исход, по которому клиент выбирает отметку (галочка только у
  /// разрешённого вызова).
  const factory ApprovalStateView.resolved({
    required String label,
    required ApprovalOutcomeView outcome,

    /// Подпись от агента: название выбранного варианта или id варианта, если
    /// его нет среди options; `null` — [label] запасная подпись ядра
    /// (`Cancelled` при отмене, `Resolved`, когда вариант не выбран).
    ///
    /// Почему: хост не отличал английские запасные строки ядра от названия
    /// варианта агента и не мог перевести первые (D6 change
    /// `add-desktop-localization`: ядро даёт тип, текст строит хост).
    ///
    /// Как использовать: хост показывает значение как есть, а при `null`
    /// строит подпись на языке интерфейса по [outcome]; [label] остаётся для
    /// CLI.
    String? agentLabel,

    /// Спрашивавший потомок: по нему хост подписывает строку исхода под
    /// строкой корня (`review: Allow`, D43 п. 2); `null` — запрос корня.
    SubagentRequester? subagent,
  }) = ResolvedApprovalView;
}

/// Исход решённого одобрения для отображения.
///
/// Почему: одной метки мало — клиент рисовал зелёную галочку и у отменённого,
/// и у отклонённого запроса, потому что не знал, чем он закончился.
///
/// Для чего: проекция [TranscriptProjector] выводит исход из статуса запроса
/// и вида выбранного варианта ACP (`allow_*` / `reject_*`), а клиент по нему
/// выбирает иконку и тон.
///
/// Как использовать: читать из [ResolvedApprovalView.outcome]; [unknown] —
/// вариант без известного вида (агент прислал неизвестный `optionId` или
/// ответ без варианта), клиент показывает его нейтрально.
enum ApprovalOutcomeView { allowed, rejected, cancelled, unknown }

/// Вид уведомления в транскрипте.
enum NoticeKind {
  /// Ход сорвался; текст — `Failed to send prompt: <причина>`.
  error,

  /// Ход завершился без вывода агента; текст — `Completed with stopReason …`.
  emptyTurn,

  /// Ход остановлен агентом по причине, которую пользователь иначе не
  /// увидит: `max_tokens`, `max_turn_requests`, `refusal` (design D27,
  /// решение Q33). Добавляется всегда, даже если агент что-то вывел; id
  /// `<turnId>/stopped`. Ходу с такой заметкой `emptyTurn` не добавляется.
  turnStopped,

  /// Связь сессии с агентом потеряна после переподключения: агент не умеет
  /// загружать сессии или `session/load` не удался (design D5 change
  /// `add-session-list-and-reload`). Добавляет рабочее пространство, а не
  /// проекция хода.
  detached,

  /// Сессию не удалось восстановить после перезапуска хоста, и вместо неё
  /// создана новая (design D6).
  reconnected,
}

/// Типизированная причина заметки (D6 change `add-desktop-localization`).
///
/// Почему: `NoticeItem.text` английский, а хост с другим языком не должен
/// разбирать строку ядра. Ядро остаётся без локали и `intl`.
///
/// Для чего: поле `NoticeItem.reason` у видов `emptyTurn`, `turnStopped`,
/// `detached`, `reconnected` (у `error` — `failure`, у остальных `null`).
/// Проекция с нуля и инкрементальная дают равные причины.
///
/// Как использовать: хост разбирает `switch` по наследникам и строит текст
/// сам; `text` остаётся для CLI и не меняется (spec acp-client-kit
/// «Типизированная причина заметки транскрипта»).
sealed class NoticeReason {
  const NoticeReason();
}

/// Причина `emptyTurn`: `stopReason` хода, `null` — исход неизвестен
/// (например, реплей `session/load`).
final class EmptyTurnReason extends NoticeReason {
  const EmptyTurnReason(this.stopReason);

  final StopReason? stopReason;

  @override
  bool operator ==(Object other) =>
      other is EmptyTurnReason && other.stopReason == stopReason;

  @override
  int get hashCode => Object.hash(EmptyTurnReason, stopReason);
}

/// Причина `turnStopped`: `stopReason` и [budgetLimit] — имя лимита из
/// известного набора (`steps`, `tokens`, `cost`, `duration`, `deadline`);
/// `null` для незнакомого или отсутствующего, как и в тексте.
final class TurnStoppedReason extends NoticeReason {
  const TurnStoppedReason(this.stopReason, {this.budgetLimit});

  final StopReason stopReason;
  final String? budgetLimit;

  @override
  bool operator ==(Object other) =>
      other is TurnStoppedReason &&
      other.stopReason == stopReason &&
      other.budgetLimit == budgetLimit;

  @override
  int get hashCode => Object.hash(TurnStoppedReason, stopReason, budgetLimit);
}

/// Почему сессию не удалось привязать к новому соединению.
enum SessionRestoreCause { agentCannotRestore, restoreFailed }

/// Причина `detached` и `reconnected`; [sessionId] — у `restoreFailed`:
/// сессия, которую не удалось восстановить.
final class SessionRestoreReason extends NoticeReason {
  const SessionRestoreReason(this.cause, {this.sessionId});

  final SessionRestoreCause cause;
  final SessionId? sessionId;

  @override
  bool operator ==(Object other) =>
      other is SessionRestoreReason &&
      other.cause == cause &&
      other.sessionId == sessionId;

  @override
  int get hashCode => Object.hash(SessionRestoreReason, cause, sessionId);
}
