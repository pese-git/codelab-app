import '../agents/agent_definition.dart';
import '../skills/skill_catalog.dart';
import '../cancel/cancel_token.dart';
import '../commands/slash_command.dart';
import '../env/execution_env.dart';
import '../jobs/session_background_jobs.dart';
import '../llm/messages.dart';
import '../llm/model_catalog.dart';
import '../llm/model_ref.dart';
import '../llm/usage.dart';
import '../loop/agent_events.dart';
import '../loop/loop_config.dart';
import '../loop/turn_budget.dart';
import '../mcp/mcp_server_config.dart';
import '../permissions/gate.dart';
import '../permissions/modes.dart';
import '../session/records.dart' show JobRecord;
import '../tools/tasks/task_list.dart';
import '../usage/usage_ledger_report.dart';
import '../util/logger.dart';

/// Публичный API сессии (`agent-core-architecture` §5.6).
///
/// Почему интерфейс: хосты и ACP-адаптер работают только через него, а
/// цикл, инструменты и журнал остаются внутренними (PKG-5).
///
/// Как использовать: сессию создаёт или открывает `AgentRuntime`; ходы
/// запускает [prompt], события читаются из [events]. С этапа 3 сессия пишет
/// журнал, [replay] отдаёт его события для `session/load`, а [close]
/// дожидается записи (design.md change `add-agent-core-sessions-and-
/// compaction`, D4). Следующие этапы добавляют члены, не меняя этих.
abstract interface class AgentSession {
  SessionId get id;

  /// Широковещательный поток; поздний подписчик получает события текущего
  /// хода с его начала.
  Stream<AgentEvent> get events;

  ModeId get mode;

  /// Модель, которой идёт следующий шаг: ACP-адаптер показывает её в опции
  /// `model` (§13.6; design.md change `add-dart-agent-acp-server`, D3).
  ModelRef get model;

  /// Каталог моделей этой сессии (design.md change `require-project-folder`,
  /// D21).
  ///
  /// Почему на сессии, а не на рантайме: у сессии папки, отличной от корня
  /// запуска, свой каталог (провайдер «This project only» проекта `B` есть в
  /// сессиях `B` и не виден сессиям `A`). ACP-адаптер берёт из него варианты
  /// опции `model` и проверку `session/set_config_option`; у сессии в корне
  /// это каталог применённого снимка, и он меняется перезагрузкой (после неё
  /// сессия получает `ModelOptionsChanged`).
  ModelCatalog get models;

  /// Уровень рассуждения сессии; хранится и у модели без рассуждения, но в
  /// запрос уходит только у модели с `supportsReasoning` (§2.12.3).
  ReasoningEffort get effort;

  /// Модель каталога; пишет `model_change` и действует со следующего шага,
  /// идущий запрос не прерывается. Модели нет в каталоге — [ArgumentError].
  ///
  /// Смены конфигурации ([setModel], [setEffort], [setAgent], [setMode])
  /// выполняются строго по очереди вызовов на сессию: итог параллельных
  /// вызовов равен последовательному (последний вызов побеждает), а сбой
  /// одного не блокирует остальные. Результат — [ConfigChangeResult].
  Future<ConfigChangeResult> setModel(ModelId id);

  /// Пишет `config_change {optionId: "effort"}`; действует со следующего
  /// шага.
  Future<void> setEffort(ReasoningEffort effort);

  /// Команды сессии: сначала встроенные в порядке §13.4 — `compact`, `mode`,
  /// `model`, `status`, `usage`, `config`, `mcp`, `help` (design.md changes
  /// `add-config-writer-and-reload`, D12, и `add-agent-builtin-slash-commands`,
  /// D2), затем команды шаблонов проекта и пользователя в байтовом порядке имён
  /// (design.md change `add-agent-project-files`, D7, D9).
  ///
  /// `compact` объявлена при включённой capability `compaction`; `config` —
  /// если ядру передан `ConfigSource` и `buildAgentCore` вызван с
  /// `configCommand: true`; `mcp` — при включённой capability `mcp`; `mode`,
  /// `model`, `status` и `help` — всегда. Список строится при открытии сессии и
  /// не меняется до её закрытия. ACP-адаптер публикует его как
  /// `available_commands_update`; инструменты модели в него не входят (R-07).
  List<SlashCommand> get commands;

  /// Определения агентов со `scope` `session` и `both` в байтовом порядке имён
  /// (design.md change `add-agent-project-files`, D10, D11; R-15).
  ///
  /// Список строится при открытии сессии и не меняется до её закрытия. ACP-
  /// адаптер строит из него опцию `agent` (D12); пуст — опции нет. Без порта
  /// файлов проекта список пуст.
  List<AgentDefinition> get agents;

  /// Снимок навыков сессии (design.md change `add-agent-skills`, D10, D16):
  /// строится при открытии и загрузке сессии и не меняется до её закрытия, в
  /// том числе при перезагрузке конфигурации (SKL-4). Секция промпта,
  /// инструмент `skill`, команды `skill:*` и приложение после сжатия читают
  /// только его. [SkillCatalog.empty] — навыков нет.
  SkillCatalog get skills;

  /// Имя текущего агента; [defaultAgentName] (`default`) — профиль не выбран.
  String get agent;

  /// Выбирает агента [name] или возвращает `default` (D11).
  ///
  /// Имя вне [agents] и не `default` — [ArgumentError] до любых изменений
  /// (ACP-адаптер отвечает `-32602` сам, до вызова). Повторный выбор текущего
  /// агента только дописывает режим, который раньше не записался. Закрытая
  /// сессия — [StateError].
  ///
  /// Что меняется (всё со следующего шага, идущий вызов инструмента и
  /// остальные вызовы его пакета не прерываются и проверяются прежним набором инструментов и режимом
  /// политики; в отличие от [setMode], который действует со следующего вызова):
  /// - системный промпт получает последней секцию `agent_profile`;
  /// - модель — из определения (`model_change`, как у [setModel]), иначе
  ///   возвращается база;
  /// - режим — из определения, но только если он не мягче режима конфигурации
  ///   сессии; иначе режим не меняется и пишется `agent.mode.not_applied`. При
  ///   смене режима эмитится [ModeChanged] (для `current_mode_update`);
  /// - схемы инструментов — только из списка `tools` определения, вызов вне
  ///   списка отклоняется без запроса разрешения (CFG-7).
  ///
  /// База — режим и модель на момент перехода из `default`; возврат к
  /// `default` и переход между агентами считаются от неё. Журнал получает
  /// `config_change {optionId: agent}` раньше своих `model_change` и
  /// `mode_change`. `extraDeniedTiers`, `permissions.deny`, критические
  /// шаблоны и PERM-11 выбор агента не меняет.
  ///
  /// Сбой журнала уходит вызывающему (design.md change
  /// `apply-agent-mode-atomically`, D3). Не записался `config_change` —
  /// ничего не изменилось, вызов можно повторить. Не записался
  /// `model_change` или `mode_change` — выбор уже действует целиком, вместе
  /// с режимом, а [ModeChanged] опубликован; незаписанный режим допишет
  /// следующий вызов. Не удалось и это — агент остаётся прежним; какой агент
  /// действует, показывает [agent] (design.md change
  /// `persist-mode-after-journal-failure`, D2, D3).
  Future<ConfigChangeResult> setAgent(String name);

  /// Запускает ход; второй вызов во время хода или встроенной команды —
  /// [StateError] (LOOP-10). Закрытая сессия — тоже [StateError], в том числе
  /// если её закрыли, пока вызов ждал фоновую работу: событий хода тогда нет.
  ///
  /// До начала хода вызов ждёт фоновое сжатие, смену MCP-серверов и начатые
  /// раньше [setMode], [setModel], [setEffort] и [setAgent]: они действуют с
  /// первого шага, а их ошибки ходу не мешают (design.md change
  /// `apply-agent-mode-atomically`, D1). Встроенная команда этих смен не ждёт.
  /// Отмена [cancel] прерывает и фоновое сжатие, которого ждёт вызов: ход
  /// модели заканчивается `cancelled` без запроса к ней. Остальные ожидания
  /// отмена не сокращает.
  ///
  /// Возвращается после `TurnEnded` и записи журнала.
  ///
  /// Контракт доставки: к возврату все события хода (включая `TurnEnded`)
  /// доставлены подписчикам [events], не ставящим подписку на паузу, — так
  /// мост ACP строит ответ на `session/prompt` по `TurnEnded` (ACP-3).
  ///
  /// Встроенные команды (`compact`, `mode`, `model`, `status`, `usage`, `config`,
  /// `mcp`, `help`; первый текстовый блок, слово до первого пробельного символа)
  /// при отмене до начала исполнения не запускаются и не меняют состояние.
  /// В остальных случаях команды исполняются здесь же, без модели и без записи промпта в журнал (CFG-18):
  /// события `TurnStarted`, одно сообщение агента, `TurnEnded(completed)`;
  /// отмена — `TurnEnded(cancelled)` без текста, сбой — `AgentError` и
  /// `TurnEnded(failed)`. Слово `/x` без команды и без шаблона — ответ
  /// `Unknown command` без модели (D3, D4 change
  /// `add-agent-builtin-slash-commands`). Команда занимает слот хода, но ходом
  /// модели не является (D12).
  Future<TurnResult> prompt(List<ContentBlock> content, {CancelToken? cancel});

  /// Отменяет идущий ход или встроенную команду. [prompt], который ещё ждёт
  /// фоновую работу или смену опций, этим не отменяется: хода пока нет, и
  /// отменить его может только переданный ему токен.
  Future<void> cancel();

  /// Действует со следующего вызова инструмента; пишет `mode_change` и
  /// эмитит [ModeChanged].
  ///
  /// Сбой журнала уходит вызывающему, но режим уже действует и [ModeChanged]
  /// опубликован; повторный вызов допишет запись (design.md change
  /// `persist-mode-after-journal-failure`, D2).
  Future<ConfigChangeResult> setMode(ModeId mode);

  /// Заменяет MCP-серверы клиента (`origin: session`) на [servers] — повторный
  /// `session/load` открытой сессии с другим набором (design.md change
  /// `add-agent-mcp-client`, D11).
  ///
  /// Совпавшие по `name` и параметрам серверы остаются подключёнными,
  /// исчезнувшие закрываются, новые подключаются; серверы конфига
  /// (`CoreConfig.mcpServers`) не затрагиваются. Список проходит те же
  /// слияние и фильтр, что при `createSession` (D6): пустое и повторное имя,
  /// выключенная capability и чужой транспорт дают `mcp.server.skipped`.
  ///
  /// Без хода набор меняется до завершения возвращённого `Future`. Во время
  /// хода вызов возвращается сразу, а набор меняется после `TurnEnded`
  /// (последний вызов за ход побеждает): набор инструментов посреди хода не
  /// меняется (D6). Следующий [prompt] дожидается применения. Сбой
  /// подключения не бросается: он пишется в лог, как при `createSession`.
  /// Вызов на закрытой сессии — [StateError].
  Future<void> setMcpServers(List<McpServerConfig> servers);

  /// Фоновые задачи сессии для хоста: список, срез вывода, сигнал вывода и
  /// остановка пользователем (design.md change `stream-background-job-output`,
  /// D15). `null` — фонового режима нет (`jobs.enabled: false`, нет
  /// `BackgroundShell` и т. п.).
  SessionBackgroundJobs? get backgroundJobs;

  /// Последние записи `job` журнала по `jobId` — по всем веткам, в порядке
  /// последней записи (design.md change `stream-background-job-output`, D14).
  ///
  /// Почему отдельно от [backgroundJobs]: метка `_meta.codelab.background` с
  /// `state` в реплее `session/load` берётся из журнала, а в памяти менеджера
  /// нет задач, завершённых до перезапуска агента. Для чего: хост (адаптер
  /// ACP) сопоставляет записи с вызовами по `JobRecord.toolCallId`. Читает
  /// снимок журнала синхронно; записи не меняются.
  List<JobRecord> get jobRecords;

  /// Список задач дерева сессии (`agent-core/17-16-task-list.md` §17.16).
  ///
  /// Для чтения: пункты меняют только инструменты `task_*`, а открытие сессии
  /// и смена ветки восстанавливают список из журнала.
  TaskList get tasks;

  /// Отчёт журнала usage сессии: ходы, шаги, модели, субагенты и суммаризатор
  /// плюс состояние файла `usage.json` и модели без цены (design.md change
  /// `add-usage-ledger`, D2, D3).
  ///
  /// Свежий файл (`version == 1`, `source` совпадает с журналом) не
  /// переписывается; иначе свёртка пересчитывается и пишется через порт
  /// `UsageLedgerStore`. [rebuild] — пересчёт всегда. На сессию идёт не
  /// больше одной операции с записью: параллельные вызовы делят результат, а
  /// `rebuild` во время обычной даёт одну новую операцию после неё; `close()`
  /// ждёт начатую запись. Сбой записи — статус `notSaved`, не исключение.
  Future<UsageLedgerReport> usageLedger({bool rebuild = false});

  /// Свёртка в памяти без чтения и записи файла: засев суммы сессии на
  /// `session/load` (D8).
  Future<UsageLedgerReport> usageLedgerInMemory();

  /// События журнала активной ветки для `session/load` (§8.3, D4).
  Iterable<AgentEvent> replay();

  /// События [replay] и `SubagentActivity` потомков из их журналов (design.md
  /// change `add-subagents-and-tasks`, D47 Т6; `agent-core/05-agent-loop.md`
  /// §5.6).
  ///
  /// Почему отдельный метод: [replay] синхронный и прежний (D1), а журналы
  /// потомков читаются асинхронно через `SessionStore.openChildReadOnly` —
  /// без записи и без lease. Для чего: реплей клиенту с согласием
  /// `subagentToolCalls`; события потомка идут сразу после
  /// `ToolCallFinished` вызова `agent` с адресом, как вживую. Снимок корня
  /// берётся синхронно в момент вызова. Журнал, который не открылся, — лог
  /// `subagent.replay_failed` и реплей без потомков этого вызова, не ошибка.
  Future<List<AgentEvent>> replayTree();

  /// Сессия закрыта (`close()` начат): её нельзя использовать.
  ///
  /// Почему: между возвратом `loadSession` и регистрацией сессии у хоста
  /// `deleteSession` (в том числе из другого соединения) успевает закрыть
  /// «простаивающую» сессию; хост проверяет флаг перед регистрацией и отвечает
  /// «не найдена», а не отдаёт мёртвую сессию (DEL-2; design.md change
  /// `add-session-management-actions`, D5). Флаг ставится синхронно в начале
  /// `close()` и обратно не сбрасывается.
  bool get isClosed;

  /// Отменяет идущий ход, дожидается очереди записи журнала и закрывает
  /// поток событий; журнал остаётся в хранилище.
  Future<void> close();
}

/// The fields of `TurnEnded`.
final class TurnResult {
  const TurnResult({
    required this.reason,
    required this.usage,
    this.budgetExceeded,
    this.held,
    this.subagentUsage,
  });

  final TurnEndReason reason;
  final Usage usage;
  final BudgetLimit? budgetExceeded;
  final String? held;

  /// Usage детей хода, уже включённый в [usage]; `null` — детей не было.
  final Usage? subagentUsage;
}

/// Ports of one session; each falls back to `AgentCoreServices`.
///
/// [extraBeforeToolCall] и [extraAfterToolCall] — хуки хоста загруженной
/// сессии с тем же правилом сборки, что у `SessionSpec` (§10.7): у
/// `loadSession` нет спецификации, а ACP-адаптеру нужен там свой
/// `markInProgress` (design.md change `add-dart-agent-acp-server`, D4).
final class SessionHostPorts {
  const SessionHostPorts({
    this.env,
    this.gate,
    this.logger,
    this.extraBeforeToolCall = const [],
    this.extraAfterToolCall = const [],
    this.execOnHost = false,
  });

  final ExecutionEnv? env;
  final PermissionGate? gate;
  final Logger? logger;

  /// Последними в `beforeToolCall`, после проверки разрешений.
  final List<BeforeToolCallHook> extraBeforeToolCall;

  /// Первыми в `afterToolCall`.
  final List<AfterToolCallHook> extraAfterToolCall;

  /// [env] исполняет команды на машине агента (design.md change
  /// `add-agent-skills`, D5, D17).
  ///
  /// Почему явный признак: окружение клиента ACP команды запускает у клиента
  /// и отклоняет `cwd` в каталоге навыка агента, а обёртки env скрывают тип
  /// объекта. Хост ставит `true` только для локального окружения (встроенный
  /// агент, `localEnv`); при `env == null` сессия и так исполняет на
  /// `baseEnv` хоста, признак не нужен.
  final bool execOnHost;
}

final class SessionSpec {
  SessionSpec({
    required this.cwd,
    this.mode,
    this.model,
    this.ports = const SessionHostPorts(),
    List<BeforeToolCallHook> extraBeforeToolCall = const [],
    List<AfterToolCallHook> extraAfterToolCall = const [],
    List<McpServerConfig> mcpServers = const [],
  }) : extraBeforeToolCall = List.unmodifiable(extraBeforeToolCall),
       extraAfterToolCall = List.unmodifiable(extraAfterToolCall),
       mcpServers = List.unmodifiable(mcpServers);

  /// The absolute root of the session.
  final String cwd;

  /// `null` — the configuration, then the profile (§10.5).
  final ModeId? mode;

  /// `null` — the default model of the configuration.
  final ModelRef? model;
  final SessionHostPorts ports;

  /// Host hooks; they go last in `beforeToolCall` (§10.7, step 6).
  final List<BeforeToolCallHook> extraBeforeToolCall;

  /// Host hooks; they go first in `afterToolCall`.
  final List<AfterToolCallHook> extraAfterToolCall;

  /// MCP-серверы клиента (`origin: session`), в порядке запроса; сервер с тем
  /// же `name`, что в `CoreConfig.mcpServers`, заменяет серверы конфига
  /// (§13.4, шаг 2; design.md change `add-agent-mcp-client`, D6).
  final List<McpServerConfig> mcpServers;
}

/// Итог смены конфигурации сессии: что именно изменил вызов.
///
/// Почему: смены идут по очереди вызовов, а события [ModeChanged] приходят
/// потоком; без номера адаптер не может сказать, какому запросу клиента
/// принадлежит эхо, и вынужден держать одно общее поле на сессию (гонка при
/// параллельных запросах). Результат вызова и событие несут один [changeId].
///
/// Для чего: ACP-адаптер шлёт `current_mode_update` только если режим
/// изменился именно этим вызовом, и дожидается своего эха.
///
/// Как использовать: `final r = await session.setAgent(name);` — если
/// `r.mode != null`, событие `ModeChanged(changeId: r.changeId)` уже
/// опубликовано (оно публикуется до завершения вызова). Адаптер подписывается
/// на `events` заранее и ищет эхо по `changeId`; вызов без изменений режима
/// (`mode == null`) эха не даёт.
final class ConfigChangeResult {
  const ConfigChangeResult({required this.changeId, this.mode, this.model});

  /// Номер вызова на сессии (возрастает с 1); совпадает с
  /// [ModeChanged.changeId] события, которое вызвал этот вызов.
  final int changeId;

  /// Новый режим, если вызов его изменил (и эмитил [ModeChanged]); иначе
  /// `null`. У `setMode` — всегда запрошенный режим.
  final ModeId? mode;

  /// Новая модель, если вызов записал `model_change`; иначе `null`.
  final ModelRef? model;
}
