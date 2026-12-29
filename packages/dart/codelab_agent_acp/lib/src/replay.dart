import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' as acp;
import 'package:codelab_agent_core/codelab_agent_core.dart';

import 'background_extension.dart' show withBackgroundMeta;
import 'event_projection.dart';
import 'session_paths.dart';
import 'subagent_chain.dart';

/// История сессии для `session/load` (`agent-core-architecture` §13.5,
/// шаг 5).
///
/// Почему отдельно от живой проекции: живой ход передаёт вызов несколькими
/// кадрами (`pending` → `in_progress` → итог) и дельтами текста, а реплей —
/// одним кадром на блок и на вызов, сразу с итоговым статусом. Таблицы
/// разные, а помощники кадров вызова общие с §13.7.
///
/// Как использовать: мост сессии передаёт [replayUpdates] события
/// `AgentSession.replay()` и ставит кадры в очередь до хвоста (план, режим,
/// опции, команды, заголовок) и ответа `session/load`.
///
/// Клиенту с согласием `subagentToolCalls` мост передаёт события
/// `AgentSession.replayTree()`: обёртки `SubagentActivity` проигрываются
/// вызовами потомков с цепочкой `toolCallId` и `parentToolCallId` — тем же
/// алгоритмом `SubagentChains`, что у живой проекции (D47 Т2, Т6). Всё, что
/// в обёртке не вызов и не итог потомка, пропускается, как вживую.
///
/// `replay()` уже пропустил служебные user-записи (§8.2.5); `compaction`,
/// план, режим и заголовок посреди истории не отправляются — последние
/// значения идут хвостом (§13.5, шаг 6).
///
/// [paths] — исходящие пути сессии: `locations` и `Diff.path` в форме хоста с
/// буквой диска `cwd` запроса `session/load` (design.md change
/// `unify-host-paths`, D6, D14). `null` — пути как есть.
///
/// [backgrounds] — метки `_meta.codelab.background` (`{jobId, kind, state}`) по
/// `toolCallId` вызова `exec`, запустившего фоновую задачу, из записей `job`
/// журнала (design.md change `stream-background-job-output`, D14); мост
/// передаёт их только клиенту с согласованным `background`. Метку получает
/// только вызов верхнего уровня; пустая карта — кадры как раньше.
/// [terminalResults] — ограниченный хвост вывода завершённых терминальных
/// задач. Только для верхнего exec с согласованным background.
List<acp.SessionUpdate> replayUpdates(
  Iterable<AgentEvent> events, {
  SessionPaths? paths,
  Map<String, Map<String, Object?>> backgrounds = const {},
  Map<String, String> terminalResults = const {},
}) {
  final started = <String, ToolCallStarted>{};
  // Итог ребёнка приходит до `ToolCallFinished(agent)` (SUB-10, D24).
  final subagentDone = <String, SubagentFinished>{};
  final updates = <acp.SessionUpdate>[];
  final chains = SubagentChains();
  for (final raw in events) {
    // Вызов потомка: событие вложено в обёртку, id — цепочка (D47 Т2).
    String? prefix;
    var event = raw;
    if (raw is SubagentActivity) {
      prefix = chains.prefixOf(raw);
      event = raw.event;
      if (prefix == null ||
          (event is! ToolCallStarted &&
              event is! ToolCallFinished &&
              event is! SubagentFinished)) {
        continue;
      }
    }
    String idOf(String id) =>
        prefix == null ? id : SubagentChains.chainOf(prefix, id);
    switch (event) {
      case MessageEnded(message: UserMessage(:final content)):
        for (final block in content) {
          updates.add(
            acp.SessionUpdate.userMessageChunk(content: acpContent(block)),
          );
        }
      case MessageEnded(message: AssistantMessage(:final content)):
        for (final block in content) {
          switch (block) {
            case ThinkingContent(:final thinking) when thinking.isNotEmpty:
              updates.add(
                acp.SessionUpdate.agentThoughtChunk(
                  content: acp.ContentBlock.text(text: thinking),
                ),
              );
            case TextContent() || ImageContent():
              updates.add(
                acp.SessionUpdate.agentMessageChunk(content: acpContent(block)),
              );
            // Вызов уходит одним tool_call по его результату.
            case ThinkingContent() || ToolCall():
              break;
          }
        }
      case ToolCallStarted(:final toolCallId):
        started[idOf(toolCallId)] = event;
      case SubagentFinished(:final parentToolCallId):
        subagentDone[idOf(parentToolCallId)] = event;
      case ToolCallFinished(toolCallId: final rawId):
        final toolCallId = idOf(rawId);
        final call = started.remove(toolCallId);
        final done = subagentDone.remove(toolCallId);
        // Отклонённый проверкой вызов `agent`: записи `subagent` нет, а живой
        // кадр нёс резерв id. Id при реплее не выдумывается (он ни на что не
        // ссылается), `type` — из аргументов вызова (D28, Т15).
        final callMeta =
            call != null && call.tool == 'agent' && call.subagent == null
            ? {
                'codelab': {
                  'subagent': {
                    'type': switch (call.input['type']) {
                      final String type => type,
                      _ => 'general',
                    },
                  },
                },
              }
            : subagentCallMeta(call?.subagent);
        final finishMeta = finishedMeta(event, subagentResult: done);
        updates.add(
          acp.SessionUpdate.toolCall(
            toolCall: acp.ToolCall(
              toolCallId: acp.ToolCallId(toolCallId),
              title: call?.title ?? toolCallId,
              kind: acp.ToolKind.values.byName(
                (call?.kind ?? ToolKind.other).name,
              ),
              status: finishedStatus(event),
              rawInput: call?.input,
              locations: acpLocations(call?.locations ?? const [], paths),
              // D52 п. 1, как в живой проекции: у отменённого `agent` с итогом
              // ребёнка — `[]`, частичный текст ребёнка клиенту не уходит.
              content: event.outcome == ToolOutcome.cancelled && done != null
                  ? const []
                  : [
                      ...finishedContent(
                        event,
                        subagentResult: done,
                        paths: paths,
                      ),
                      if (prefix == null && call?.tool == 'exec')
                        if (terminalResults[toolCallId] case final result?)
                          acp.ToolCallContent.content(
                            content: acp.ContentBlock.text(text: result),
                          ),
                    ],
              meta: switch (_mergeMeta(callMeta, finishMeta)) {
                final merged when prefix != null => withParentToolCallId(
                  merged,
                  prefix,
                ),
                final merged => withBackgroundMeta(
                  merged,
                  backgrounds[toolCallId],
                ),
              },
            ),
          ),
        );
      default:
        break;
    }
  }
  return updates;
}

/// Сливает `_meta.codelab` первого кадра (`{id, type}`, D28) и итога
/// (`outcome`, `summary`, `failure`, D24): реплей отдаёт вызов одним
/// `tool_call`, поэтому `subagent` получает поля обоих.
Map<String, Object?>? _mergeMeta(
  Map<String, Object?>? call,
  Map<String, Object?>? finished,
) {
  if (call == null || finished == null) {
    return call ?? finished;
  }
  final callCodelab = call['codelab']! as Map<String, Object?>;
  final finishedCodelab = finished['codelab']! as Map<String, Object?>;
  final callSub = callCodelab['subagent'] as Map<String, Object?>?;
  final finishedSub = finishedCodelab['subagent'] as Map<String, Object?>?;
  return {
    'codelab': {
      ...callCodelab,
      ...finishedCodelab,
      if (callSub != null || finishedSub != null)
        'subagent': {...?callSub, ...?finishedSub},
    },
  };
}
