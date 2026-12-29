# 10. Сборка ядра и профили хостов

> Часть [архитектуры ядра агента CodeLab](../agent-core-architecture.md). Status: Accepted. Общие соглашения, термины и порядок чтения — в оглавлении.

← [9. Сжатие контекста](09-compaction.md) · [Оглавление ядра](../agent-core-architecture.md) · [11. Промпты](11-prompts.md) →

## 10.1. Назначение

Одна функция сборки `buildAgentCore` владеет всеми решениями «что подключать»: какие
инструменты видит модель, какие секции попадают в системный промпт, какой env-цепочкой идут
файлы и команды, кто спрашивает одобрение. Хосты (`apps/codelab_agent`, `codelab_embedded`,
тесты) различаются только **профилем** и набором переданных **сервисов**. Так возможности не
расходятся между `codelab-agent serve`, встроенным агентом codelab-app и codelab_cli.


## 10.2. Контракт: capability и профиль

Capability — крупная возможность хоста, которая влияет на поверхность модели. Их пятнадцать:
восемь MVP (семь базовых и `outputSpill` — §17.4, десятая, этап 3) и семь после MVP —
`network` (§17.1), `skills` (§17.2), `languageServers` (§17.8, одиннадцатая), `backgroundJobs` (§17.9, двенадцатая), `memory`
(§17.11.4, тринадцатая), `userQuestions` (§17.11.7, четырнадцатая) и `userHooks` (§17.14.2,
пятнадцатая):

| Capability | Что включает | Что видит модель, если включено |
|---|---|---|
| `shellExec` | инструмент `exec` | схема `exec`, секция промпта `tools/exec` |
| `fileListing` | инструменты `ls`, `search` (нужен `DirectoryListing`) | схемы `ls`, `search`, секция `tools/listing` |
| `mcp` | MCP-клиент, инструменты `mcp__<server>__<tool>` | схемы MCP-инструментов, секция `mcp` со списком серверов |
| `compaction` | автоматическое и ручное сжатие (§9), команда `/compact` | ничего (команда видна пользователю); после MVP при `compaction.engine: structured` или включённом `session_history` — схема `context_expand` (§17.13.4) |
| `sessionPersistence` | журнал на постоянном носителе, `session/load`, `session/list` | ничего |
| `interactiveApproval` | `PermissionGate`: вопрос человеку | ничего; при выключении «спросить» = отказ (PERM-5) |
| `projectContext` | чтение `AGENTS.md` проекта хостом и вставка в промпт | секция `project-context` |
| `network` (после MVP) | инструменты `web_fetch`, `web_search` (§17.1) | схемы `web_fetch`, `web_search`, секция `tools/web` |
| `skills` (после MVP) | каталог skills, инструмент `skill`, команды `/skill:<name>` и шаблоны (§17.2) | схема `skill`, секции `skills/catalog` и `skills/operative` (если каталог модели не пуст) |
| `outputSpill` (этап 3) | вынос огромного результата `exec`, `web_fetch`, MCP в файл сессии вместо усечения (§17.4) | ничего нового: ни схем, ни секций; только фрагменты результата с маркером и путём |
| `languageServers` (после MVP) | инструмент `lsp` поверх языковых серверов из конфигурации `lsp.servers` (§17.8) | схема `lsp`, секция `tools/lsp` |
| `backgroundJobs` (change `add-background-jobs`) | фоновые команды: параметр `run_in_background` у `exec`, инструменты `job_output`, `job_kill` (§17.9); включённая capability — необходимое, но не достаточное условие: фоновый режим получает сессия, у которой выполнены условия §10.8 | у сессии с фоновым режимом: параметр в схеме `exec`, схемы `job_output`, `job_kill`, абзац `tools/exec_background` в секции `tools/exec`, подсказка в тексте таймаута `exec` (§6.4) |
| `memory` (после MVP) | инструмент `memory`, вставка заметок, команда `/memory` (§17.11.4) | схема `memory`, секция `tools/memory`, записи `memory_recall` |
| `userQuestions` (после MVP) | инструмент `ask` через `QuestionGate` (§17.11.7) | схема `ask` |
| `userHooks` (после MVP) | запуск команд хуков `hooks.before_tool` и `hooks.after_tool` на машине агента (§17.14.2) | ничего; только тексты отказа и заметки хуков в результатах |

Базовые инструменты `read`, `write`, `edit` и инструменты списка задач `task_create`,
`task_update`, `task_list`, `task_get` (§17.16.3; до change `add-subagents-and-tasks` — `update_plan`)
есть всегда: они работают поверх любого `ExecutionEnv`, включая `MemoryExecutionEnv`.

```dart
enum HostCapability { shellExec, fileListing, mcp, compaction, sessionPersistence, interactiveApproval, projectContext,
    network, skills, outputSpill, languageServers, backgroundJobs,
    memory, userQuestions, userHooks }  // outputSpill (§17.4) — этап 3; после MVP: network (§17.1), skills (§17.2), languageServers (§17.8), backgroundJobs (§17.9), memory, userQuestions (§17.11), userHooks (§17.14.2)

sealed class CapabilityState { const CapabilityState(); }
final class CapabilityOn extends CapabilityState { const CapabilityOn(); }
final class CapabilityOff extends CapabilityState { final String reason; const CapabilityOff(this.reason); }
final class CapabilityTransport extends CapabilityState {
  final Set<String> transports;   // например {'local'}, {'acp-terminal', 'local'}, {'stdio', 'http'}
  final String reason;            // почему именно такой набор
  const CapabilityTransport(this.transports, this.reason);
}

final class HostProfile {
  final String name;
  final Map<HostCapability, CapabilityState> states;   // запись для каждой capability (HOST-1)
  final ModeId defaultMode;                            // §10.5
  final OutputTrustPolicy outputTrust;                 // §10.6
  const HostProfile._(this.name, this.states, this.defaultMode, this.outputTrust);
  factory HostProfile.of(String name);                 // встроенные профили §10.4; ArgumentError для неизвестного
  HostProfile narrowed(Map<HostCapability, CapabilityState> overrides);   // только сужение (HOST-2)
}
```

**Сужение.** `narrowed` принимает только переходы `on → transport ⊂ … → off` и
`transport(A) → transport(B)` при `B ⊆ A`. Попытка включить выключенное или добавить транспорт —
`HostWiringException("capability mcp: нельзя расширить {http} до {http, stdio} в профиле mobile")`.
Сужение применяют хост (флаги запуска, `profile.<name>` в конфиге §15) и сама сборка (нет
сервиса — capability выключается).

## 10.3. Контракт: buildAgentCore

```dart
final class AgentCoreServices {                    // всё внешнее, что передаёт хост
  final ExecutionEnv baseEnv;                      // Local (в mobile — корень в документах приложения) | AcpClient | PersistentWebEnv | Memory (тесты)
  final http.Client http;
  final SessionStore sessions;
  final PermissionGate? gate;                      // null → interactiveApproval off
  final SecretResolver? secrets;                   // этап 8.9 (§17.5.2; change add-agent-secret-store, D3, D4): null → ключ провайдера не читается («the host has no secret resolver»), MCP-сервер со ссылкой — mcp.server.failed «no secret store»
  final McpConnector? mcp;                         // null → mcp off; McpClientConnector из codelab_agent_mcp (этап 8, ниже)
  final ProjectContextLoader? projectContext;      // читает AGENTS.md через env хоста
  final NetworkAddressResolver? resolver;          // после MVP (§17.1.2): null → проверка SSRF только по литералам
  final SpillStore? spills;                        // этап 3 (§17.4.2): null → outputSpill off
  final UsageLedgerStore? usageLedger;             // change add-usage-ledger, D3 (§12.6.1): null → журнал usage только в памяти, /usage — «rebuilt in memory»
  final ConfigSource? config;                      // этап 8.10 (§17.5.2; change add-config-writer-and-reload, D7, D8): null → живая перезагрузка и /config недоступны; задан → нужен modelsFor
  final ModelCatalog? models;                      // каталог моделей начального снимка (§2.12.2); хост с ConfigSource берёт его из modelsFor(config).catalog (D8)
  final AgentConfigPaths? agentConfigPaths;        // этап 8.10 (D8; OQ2): {paths, expansions, caseInsensitive} — пути PERM-11 (§7.6.1), HOME/CODELAB_HOME для exec, регистр ФС
  final SessionLeaseStore? leases;                 // после MVP (§17.6.8): null → lease только внутри процесса
  final ProcessProbe? processProbe;                // change add-background-jobs, итерация 2 (§17.9.9, D13.1, D13.8, D13.9): host, pid (int?, null на Windows; ownerPid записей job), isAlive, startTime, terminateTree — восстановление фоновых задач; ядро ждёт isAlive/startTime не дольше 5 с; null → сирота не опознаётся и не трогается; lease (§17.6.8) добавит только bootId
  final LanguageServerToolFactory? languageServers;  // после MVP (§17.8.2): null → languageServers off
  final OAuthLoginService? login;                  // после MVP (§17.10.6): null → authMethods пуст
  final LlmDiagnostics? llmDiagnostics;            // после MVP (§17.10.10): снимки зависаний; передаётся в CoreLlmServices.diagnostics (§2.10)
  final MemoryStore? memory;                       // после MVP (§17.11.4): null → memory off
  final QuestionGate? questions;                   // после MVP (§17.11.7): null → userQuestions off
  final ImagePreparer? images;                     // после MVP (§17.11.2.1): null → картинки не уменьшаются, лимиты как в MVP; desktop/CLI — IsolateImagePreparer из codelab_agent_images/io.dart, web — PureDartImagePreparer
  final ByteProcessLauncher? hookLauncher;         // после MVP (§17.14.2.2): null → userHooks off
  final List<CodelabPlugin> plugins;               // после MVP (§17.14.3.2): собранные в бинарь, по умолчанию const []
  final RemoteAgentConnector? remoteAgents;        // после MVP (§17.15.2): A2aRemoteAgentConnector; null → типов a2a:* в agent нет
  final Logger logger; final Clock clock; final IdGenerator ids;
  final String platform;                           // для system/base (§11.5): ядро не читает dart:io; хост — Platform.operatingSystem
  final Random random;                             // PKG-6: случайность (джиттер повторов) даёт хост; в тестах Random(42)
}

/// Хранилище секретов по имени (ключи API провайдеров, MCP, поиска; `exec.secrets`).
abstract interface class SecretStore {
  Future<String?> read(String name);
  Future<void> write(String name, String value);
  Future<void> delete(String name);
  Future<List<String>> names();
}
```

**Порты MCP (этап 8).** Ядро не создаёт MCP-клиента: клиент живёт в пакете над ядром
(`codelab_agent_mcp`, §1.2), а ядру нужна одна точка, которая по списку серверов сессии отдаёт её
инструменты. Поэтому в `AgentCoreServices.mcp` лежит `McpConnector`, а не фабрика транспортов;
фабрика транспортов (`stdio` — `StdioMcpTransportFactory` из `codelab_agent_io`, `http` —
`StreamableHttpTransportFactory` на `services.http`) уходит внутрь `McpClientConnector`. Порты
(`lib/src/mcp/` ядра, без протокола MCP и JSON-RPC):

```dart
abstract interface class McpConnector {            // AgentCoreServices.mcp
  Set<String> get transports;                      // 'stdio', 'http' — для проверки HOST-3
  Future<McpSessionTools> connect(McpConnectRequest request);   // sessionId, cwd, servers, reservedNames, logger, cancel; с 8.10 — expandSecrets (McpSecretExpander: раскрытие ${secret:…} перед каждой попыткой, ошибка — McpSecretsException(reason); §17.5.4, D11)
}
abstract interface class McpSessionTools {         // объект MCP-части одной сессии
  List<AgentTool> get tools;                       // в порядке регистрации (§6.4)
  List<McpServerSummary> get servers;              // для секции mcp (§11.5); с 8.10 — все серверы сессии с состоянием (§17.5.2, D11)
  McpToolsUpdate? takeUpdate();                    // ожидающее tools/list_changed; ядро забирает на границе шага
  Future<void> replaceServers(List<McpServerConfig> servers);   // повторный session/load (§13.5) и перезагрузка конфига (8.10, D10): полный список после слияния и фильтра ядра
  Future<void> reconnect(String name);             // 8.10 (D11): /mcp reload <id>
  Future<void> setEnabled(String name, bool enabled);   // 8.10 (D11): /mcp enable|disable, только эта сессия, в памяти
  Future<void> close();
}
abstract interface class McpTransport {            // транспорт уровня сообщений: одно сообщение — один JSON-текст
  String get kind;                                 // 'stdio' | 'http'
  Stream<String> get incoming;
  Future<void> send(String message, {Map<String, String> headers = const {}});
  Stream<McpRequestAbort> get abortedRequests;     // сбои отдельных запросов при живом транспорте (HTTP): id, reason, retryable
  Future<void> abandon(Object requestId);          // HTTP: закрыть поток ответа; stdio: ничего; в abortedRequests не эмитит
  Future<McpTransportClosed> get done;             // транспорт закрыт: причина и exitCode (stdio)
  Future<void> close();                            // идемпотентно
}
abstract interface class McpTransportFactory {     // реализует хост; stdio — в codelab_agent_io
  Set<String> get transports;
  Future<McpTransport> open(McpServerConfig server,
      {required String cwd, required CancelToken cancel, required Logger logger});   // logger сессии с session_id
}
```

Единственное исключение `open` и `send` — `McpTransportException` с текстом нашего кода (`spawn
failed: …`, `cancelled`, `invalid url` — схема URL не `http`/`https`, `HTTP redirect (<status>) is not
followed`, `connection failed: <runtimeType>`, `HTTP session expired`; в логе последние три — с префиксом `disconnected:`). Ошибка в потоках `incoming` или `abortedRequests` переводит клиент
сервера в «не подключён» (`mcp.server.failed` с причиной `disconnected: transport error`).
Локальные сбои HTTP-транспорта без JSON-RPC-тела (`HTTP <status>`, `response body too large`,
`invalid JSON in the response`, `unexpected response (HTTP <status>)`) не выдаются за JSON-RPC-ошибку:
транспорт сообщает их типизированным сбоем запроса (id, причина, признак повторяемости; обрыв
потока — повторяемый), точная форма — design.md change `add-agent-mcp-client`, D10.
`open` получает логгер сессии (`BoundLogger` с `session_id`): через него транспорт пишет
`mcp.server.stderr` и `mcp.server.closed` (§12.3).

`replaceServers(servers)` получает полный желаемый список после слияния и фильтра ядра (серверы
конфига, затем серверы клиента): серверы конфига не трогаются, совпавшие по `sameConnection`
остаются, исчезнувшие закрываются, новые подключаются и занимают имена инструментов последними
(коллизия отключает новый сервер), отключённый коллизией или не подключившийся сервер пробуется
заново; сбой сервера — `mcp.server.failed`, а не исключение. С 8.10 (change
`add-config-writer-and-reload`, D10, D11) сервер прежний, только если совпали `sameConnection` и
`McpServerConfig.enabled` (признак в `sameConnection` не входит): `true → false` закрывает сервер,
`false → true` подключает новый; выключенный `setEnabled(name, false)` неизменённый сервер не
будится — ручной выбор держится, пока элемент сервера не изменился; у сервера с ручным выбором изменением считается и правка сроков (R6-2). Супервизия
(переподключение, состояния `McpServerSummary`, `Clock` и `Random` от хоста) — §17.5.7.

Решения — `openspec/changes/archive/2026-10-29-add-agent-mcp-client/design.md` (D3, D6).

**Секреты (этап 8.9, change `add-agent-secret-store`, D3, D5, D13).** В `AgentCoreServices`
лежит не `SecretStore`, а `SecretResolver` (§17.5.2): функцию модели хост строит раньше ядра
(`createRoutedStreamFunction` вызывается до `buildAgentCore`), и резолвер нужен ей уже тогда, а
переменные переопределения `CODELAB_SECRET_<…>` требуют окружения процесса, которого у ядра нет.
Поэтому резолвер создаёт хост (`openHostSecrets` из `codelab_agent_io`, D15) и передаёт один и тот
же объект в функцию модели и в `AgentCoreServices.secrets`; поля `debugSecrets` нет — режим отладки
задаётся параметром `debug` резолвера (D3, D11). Хост без резолвера ключ провайдера не получает
вовсе — ни из хранилища, ни прямым чтением окружения: `api_key_env` и `api_key_secret` дают ошибку
хода `API key variable <VAR> cannot be read: the host has no secret resolver` (для секрета —
`API key secret <name> cannot be read: …`), иначе чтение выпало бы из `secrets.lookup` и будущей
регистрации в `Redactor` после 1.0 (D4). Поэтому каждый хост, которому нужен ключ, передаёт резолвер:
настольные — через `openHostSecrets` (D15). `SecretStore` остаётся портом хранилища под
резолвером; все хранилища реализуют расширение `DescribedSecretStore` (`backend` —
`SecretBackendInfo`: id бэкенда, запись, причина, по которой `auto` не выбрал хранилище ОС).

Реализации в 1.0 (D5, D14): `env` (только чтение, `CODELAB_SECRET_<…>`) и `file` (открытый
`$CODELAB_HOME/secrets.yaml`, `0600`, только по явному `secrets.backend: file`, не на Windows) в
`codelab_agent_io` и `MemorySecretStore` ядра для тестов. Связка ключей ОС (Keychain, Secret
Service, Credential Manager) — после 1.0, черновик `add-agent-os-secret-backends` (D13). Ядро
читает секреты только через `SecretResolver` (кэш процесса, переопределение из окружения,
single-flight). Регистрация каждого прочитанного значения в `Redactor` (§12.4) добавляется в ту же
точку резолвера change редакции после 1.0 (P-10; решение пользователя 2026-11-04 R8-1, design.md
change `add-config-literal-secrets-and-migrate`, D1); до него значения ключа и заголовков провайдера, в том
числе литеральный `api_key` из файла конфига (§17.5.4), вычищаются из текстов ошибок через
`ProviderConfig.secrets` (D10).

**Снимок на корень запуска и конфигурация сессии другой папки (change `add-agent-configuration`, D9;
8.10 — design.md change `add-config-writer-and-reload`, D8; порт `ProjectConfigLoader` — design.md
change `require-project-folder`, D21).** `buildAgentCore` принимает один `CoreConfig` на процесс.
Загрузчик читает проектные слои 3–4 для корня запуска хоста и возвращает два снимка: полный в
`CoreConfig` и снимок без проектных слоёв в `CoreConfig.withoutProject`; `CoreConfig.projectRoot` —
канонический корень запуска. Сессия в корне (канонический `cwd` равен `projectRoot`: равенство, не
вложенность) получает применённый снимок и функцию модели процесса. Для сессии другой папки есть два
пути:
- **с портом** `AgentCoreServices.projectConfig` (`ProjectConfigLoader.loadForProject(canonicalCwd)`)
  `AgentRuntimeImpl` на каждый `createSession` и `loadSession`, без кэша, строит *тройку сессии* —
  полный `CoreConfig` её папки, каталог и функцию модели (`modelsFor(CoreConfig сессии)`) — и держит
  её до закрытия сессии; `withoutProject` такой сессии не используется. Порядок: `loadForProject` →
  подстановка частей, отложенных до перезапуска, из применённого снимка (абзац «Отложенные правки в
  сессиях другой папки» ниже) → `validateSnapshot` → `modelsFor`. Если у хоста нет `ConfigSource`,
  подстановки нет: перезагрузки нет, ничего не отложено, и сессия получает загрузку как есть (без
  `ConfigSource` у рантайма нет `values` применённого снимка — сравнение с пустой картой дало бы
  ложный отказ и ложный `restart_pending`). Ошибка загрузки, подстановки, проверки
  снимка или `modelsFor` — `ProjectConfigException`, сессия не создаётся (fail closed, §2 приоритет 1
  корневого `AGENTS.md`; журнал новой сессии создаётся только после успешной конфигурации). Порт
  требует `modelsFor` (`HostWiringException`);
- **без порта** прежнее поведение: ключи сессии (`defaultModel`, `effort`, `permissions`, `budget`,
  `compaction`, `mcpServers`, `redact`, `skills` — change `add-agent-skills`, Q44) берутся из `withoutProject`, пишется
  `config.session.outside_root` один раз на `cwd`. Так выглядят сторонние хосты, сценарный
  открыватель, `serve --llm-script` и `serve --ws` без `--local-exec` (Q18). Ключи сборки (провайдеры и каталог,
  capability, сужение профиля, журналы) берутся из полного снимка процесса.

`CoreConfig` строится на сессию, а `HostSettings` — на процесс: секреты и их бэкенд, журналы,
логирование, профиль, `trusted_projects`, HTTP-клиент и резолвер секретов существуют в одном
экземпляре, и ключи процесса из слоёв папки сессии игнорируются (`config.session.process_keys_ignored`).
Так MCP-серверы и разрешения `allow` из `config.local.yaml` проекта `/A` не применяются к сессии в
`/B`, а провайдер «This project only» проекта `/B` работает в сессиях `/B` без перезапуска. Ключ
проектного провайдера привязан к адресу (D23, `15-configuration.md` §15.3).

Ключ процесса приписывается папке, только если его задали её проектные слои: значение в `values`
загрузки папки отличается от `withoutProjectValues` той же загрузки. С `values` применённого
снимка ключ не сравнивается, поэтому правка глобального файла после старта не даёт ложного
`process_keys_ignored`; у загрузки без проектных слоёв таких ключей нет (design.md change
`defer-restart-keys-in-folder-sessions`, D8).

**Отложенные правки в сессиях другой папки** (design.md change `defer-restart-keys-in-folder-sessions`,
D1–D5, D9). `loadForProject` заново читает глобальные слои, поэтому без подстановки сессия другой
папки получала бы сразу то, что перезагрузка корня откладывает до перезапуска (R0-1, R0-4, R6-1,
§17.5.6). Подстановку делает внутренняя чистая функция ядра (`lib/src/config/`) теми же
`planConfigReload` и `CoreConfig.withDeferred`, что и перезагрузка, — второй таблицы R0 нет:
1. **База** — снимок без проекта применённого снимка, захваченного в начале открытия
   (`withoutProject ?? config` и `withoutProjectValues ?? values`). Перезагрузка, завершившаяся во
   время `loadForProject`, базу этого открытия не меняет.
2. **План** — `planConfigReload(база, снимок без проекта загрузки папки)`: сравниваются только
   глобальные слои, поэтому различия проектов (провайдер проекта, Q11) не откладываются. Нет
   `withoutProjectValues` при наличии `withoutProject` — пустая карта для плана (fail closed).
3. **Перекрытие** — по паре снимков самой загрузки папки, без второго чтения файлов: часть
   перекрыта проектным слоем, если её лист (элемент) в полном снимке папки отличается от снимка без
   проекта. Совпадение считается «не перекрыто», и часть берётся из базы (fail closed). Если у папки
   нет проектных слоёв (`withoutProject == null`), перекрытия нет. Если у загрузки папки есть
   `withoutProject`, но нет `withoutProjectValues`, пара неизвестна и ничто не считается
   перекрытым (fail closed, D1, D9).
   - **провайдер** (R0-4) перекрыт, только если каждый изменённый относительно базы лист группы
     (`kind`, `base_url`, `headers`, `auth_header`, `api_key`, `api_key_env`, `api_key_secret`)
     отличается в полном снимке папки; иначе группа — из базы целиком, модели — из папки, нового
     провайдера в снимке сессии нет. Проект, задавший только `api_key_secret` при изменённом
     глобальном `base_url`, не перекрывает группу: ключ проекта на новый адрес не уходит (D3).
     Кандидаты — не только отложенные планом, но и провайдеры полного снимка папки, ключ которых
     даёт только проектный слой (`providerWithKey(folder.values, id)`, D23 (a)): план по
     глобальным `values` такой провайдер не видит. Если в группе базы ключа нет, запросы идут на
     прежний адрес без ключа, ключ `providers.<id>` — в `restart_pending`. Проект, повторивший
     `kind` нового глобального провайдера, его не перекрывает (листы равны), и провайдер
     исключается (D1);
   - **сервер** `mcp.servers[<name>]` (R0-1, R0-4, R6-1) перекрыт, если элемент полного снимка папки
     отличается от элемента снимка без проекта; иначе — элемент базы или отсутствие;
   - **`agent.default_model`**, отложенная вместе с новым провайдером, перекрыта по тому же
     правилу; иначе — модель базы, неявная модель считается заново. Если модель базы вне каталога
     прежних провайдеров (резервная модель снимка без проекта корня пришла из его проектного слоя),
     `CoreConfig.withDeferred` считает модель неявной по итоговым провайдерам (D5);
   - **раздел `permissions`** (R0-1): у папки без проектных слоёв — раздел базы; при проектных слоях
     сессия не открывается — `ProjectConfigException` с проблемой по ключу `permissions`, источником
     `config reload` и текстом `the global permissions changed after the agent started; restart the
     agent to open sessions in this folder` (вариант (a1), D4). По листам раздел не подставляется:
     правила доверия (`applyProjectTrust`) считаются относительно итога нижних слоёв, и по `values`
     нельзя восстановить запреты проекта относительно прежнего глобального раздела.
4. **Подстановка** — `CoreConfig.withDeferred(база, полный снимок папки, отфильтрованные части)`;
   итог проходит `validateSnapshot` и `modelsFor`, проблема — отказ `ProjectConfigException`
   (`config.session.project_invalid`). Непустая подстановка пишет `config.session.restart_pending`
   (§12, таблица событий `config`). Итог функции — sealed `FolderSessionConfig`:
   `FolderSessionAccepted(config, restartKeys)` или `FolderSessionRefused(problem)`. Снимок сессии
   без вложенного `withoutProject` (`CoreConfig.withoutNestedProject`, `@internal`): сессия папки
   его не читает, `forSessionCwd` нужен только корню, а после подстановки вложенный снимок мог
   расходиться с основным и давать ложный отказ `validateSnapshot` (D2).

Новое поле `DeferredConfigParts` ОБЯЗАНО получить правило перекрытия в этой функции; тест функции
перечисляет поля и падает на поле без правила (D5). Функция синхронна и из бареля не экспортируется:
публичный API ядра не меняется (D2). `pendingRestartKeys` открытие сессии не меняет (§17.5.6, D7).

```dart
final class CoreConfig {                           // результат загрузки конфига (§15), уже провалидирован
  final ModelCatalog models;                       // — ModelCatalog, §2.12.2; в коде каталог приходит полем AgentCoreServices.models, у CoreConfig этого поля нет (сверено в 8.10, D8)
  final ModelId defaultModel; final PermissionsConfig permissions;
  final TurnBudget budget; final CompactionOverrides compaction;
  final ToolsConfig tools;                         // в том числе switches: List<ToolSwitch> (§6.3.8)
  final PromptOverrides prompts; final List<McpServerConfig> mcpServers;
  final HooksConfig hooks; final PluginsConfig plugins;   // после MVP (§17.14)
  // с change add-agent-configuration (8.5): providers: List<CatalogProvider>,
  // providerProblems: Map<String, String> (id провайдера → причина недоступности ключа),
  // redact: RedactSettings, projectRoot: String?, withoutProject: CoreConfig? (см. выше)
}
final class CorePlan {                             // что включено и почему
  final HostProfile profile;                       // уже суженный
  final List<String> toolNames;                    // в порядке регистрации
  final List<String> promptSections;               // в порядке сборки
  final Map<HostCapability, String> offReasons;
  final Map<String, String> disabledTools;         // имя → source (§6.3.8)
  final List<PluginStatus> plugins; final List<PluginCommand> pluginCommands;   // после MVP (§17.14.3)
}
final class BuiltAgentCore {
  final CorePlan plan; final ExecutionEnv env; final ToolRegistry tools;
  final PermissionPolicyFactory permissions; final AgentRuntime runtime;
}
BuiltAgentCore buildAgentCore({
  required HostProfile profile,
  required AgentCoreServices services,
  required CoreConfig config,
  required StreamFunction streamFunction,          // функция модели начального снимка: хост строит её до сборки (createConfiguredStreamFunction), тесты и conformance — ScriptedStreamFunction (§14.9); так в коде с этапа 1 (сверено в 8.10, D8)
  ConfiguredModels Function(CoreConfig config)? modelsFor,   // 8.10 (§17.5.2, D8): функция модели и каталог по снимку
  bool configCommand = true,                        // 8.10 (D12, R0-3): false → /config не объявляется и не исполняется (serve --ws)
});                                                // HostWiringException | ConfigException при ошибке
typedef ConfiguredModels = ({StreamFunction stream, ModelCatalog catalog});
```

**Перезагрузка конфига (этап 8.10; design.md change `add-config-writer-and-reload`, D8).** Если
хост передал `services.config`, он обязан передать и `modelsFor`; иначе `buildAgentCore` бросает
`HostWiringException`. `streamFunction` остаётся функцией модели начального снимка, начальный
каталог — `AgentCoreServices.models`; `modelsFor` при сборке не вызывается, только на снимках,
применённых перезагрузкой. Хост с источником берёт начальные функцию и каталог из одного вызова того
же замыкания (`final models = modelsFor(config)`, затем `streamFunction: models.stream`,
`services.models: models.catalog`) — одна дорога для старта и перезагрузки (D8, «`modelsFor` и
`streamFunction` при сборке»). Без источника `modelsFor` не нужен. `modelsFor` — замыкание хоста над `createConfiguredStreamFunction(config,
llm, secrets:)` и `StaticModelCatalog(config.providers)`: `http.Client` и сервисы LLM принадлежат
хосту (PKG-6), а `--llm-script` подставляет сценарий, поэтому ядро функцию модели не пересобирает
само, а вызывает `modelsFor` на каждом применённом снимке. Подписку на `ConfigSource.changes`
создаёт `buildAgentCore`, владеет ею рантайм, отменяет `dispose()`. `AgentRuntime` получает
`reloadConfig()`, `checkConfig()` и `configStatus()` (§17.5.2, §17.5.6). Хост без источника
(`--llm-script`, `scriptedEmbeddedAgentOpener`, мобильный и web) перезагрузки и команды `/config`
не имеет (D13); `serve --ws` перезагрузку имеет, а `/config` — нет (`configCommand: false`, R0-3).

**Пути конфигурации агента (этап 8.10, OQ2; D8).** Хост передаёт политике разрешений полем
`agentConfigPaths` значение `AgentConfigPaths`: значения `HOME` и `CODELAB_HOME` для раскрытия в
`exec`, признак ФС без учёта регистра и канонические абсолютные пути (ссылки раскрыты по самому
глубокому существующему предку): файлы, которые наблюдает `ConfigWatcher`
(`$CODELAB_HOME/config.yaml`, файл `--config`/`CODELAB_CONFIG`, `<корень запуска>/.codelab/config*.yaml`,
`$CODELAB_HOME/secrets.yaml`), и каталоги `$CODELAB_HOME/agents`, `prompts`. Строит их одна функция
`agentConfigPathsFor` (`codelab_agent_io`), поэтому наблюдаемые и защищаемые файлы совпадают. Поле
лежит в сервисах, а не в `HostProfile`: это данные запуска процесса, а не возможность платформы.
Правки этих путей критические по PERM-11 (§7.6.1).

## 10.4. Профили

> Для `agent-serve` выбор возможностей зависит от транспорта и флага
> `--local-exec`, который требует хотя бы один `--workspace-root <dir>` (§15.6).

| Capability | `agent-serve` | `embedded-app-desktop` | `embedded-cli` | `mobile` | `web` |
|---|---|---|---|---|---|
| `shellExec` | transport `acp-terminal` (клиент объявил `terminal`) или `local` (хост передал `localEnv` без `shellThroughClient`) | transport `local`; при `execThroughClient` — `terminal/*` клиента (ниже) | transport `local`; при `execThroughClient` — `terminal/*` клиента (ниже) | off: «на платформе нет shell» | off: «на платформе нет shell» |
| `fileListing` | transport `local` при stdio или `--local-exec`. По WebSocket без флага — off («в ACP нет листинга каталога») | transport `local` | transport `local` | transport `local`: `LocalExecutionEnv` с корнем в каталоге документов приложения | transport `memory` (`PersistentWebEnv`) |
| `mcp` | transport `stdio`, `http` при stdio или `--local-exec`. По WebSocket без флага — off | transport `stdio`, `http` | transport `stdio`, `http` | transport `http`: «нет процессов» | transport `http`: «нет процессов» |
| `compaction` | on | on | on | on | on |
| `sessionPersistence` | transport `jsonl-file`; после MVP lease `file` (§17.6.8) | transport `jsonl-file`; lease `file` | transport `jsonl-file`; lease `file` | transport `app-documents`; lease `process`: один процесс приложения, достаточно реестра процесса | transport `indexeddb`; lease не поддерживается (`LeaseUnsupported`): вторую вкладку ловит только сравнение ревизии |
| `interactiveApproval` | transport `acp` | transport `acp` | transport `acp` (`AcpPermissionGate`); в `codelab -p` без TTY вопрос тоже уходит по ACP, CLI отвечает по политике `--approve` (по умолчанию `reject`) | transport `acp` | transport `acp` |
| `projectContext` | on | on | on | off: «нет каталога проекта» | off: «нет каталога проекта» |
| `network` (после MVP, §17.1.5) | on | on | on | on | off: «браузер не даёт читать чужие домены (CORS) и не отдаёт управление редиректами» |
| `skills` (после MVP, §17.2) | on | on | on | off: «нет локальных каталогов skills» | off: «нет локальных каталогов skills» |
| `outputSpill` (этап 3, §17.4.6) | transport `local` | transport `local` | transport `local` | off: «нет shell — главного источника огромного вывода; результаты усекаются» | off: «нет локальной файловой системы агента; результаты усекаются» |
| `languageServers` (после MVP, §17.8.9) | transport `local` для stdio-клиента (та же машина, как `fileListing`); off для WebSocket-клиента: «корень сессии может быть не на файловой системе агента» | transport `local` | transport `local` | off: «нет процессов» | off: «нет процессов» |
| `backgroundJobs` (§17.9.12; change `add-background-jobs`, D12) | итерации 1–2 change: transport `local` — для фона нужен `LocalExecutionEnv` хоста; с итерации 3: transport `acp-terminal` (только если клиент объявил `clientCapabilities.terminal: true`) или `local` | transport `local`; при `execThroughClient` — `terminal/*` клиента (ниже) | transport `local`; при `execThroughClient` — `terminal/*` клиента (ниже) | off: «на платформе нет shell» | off: «на платформе нет shell» |
| `memory` (после MVP, §17.11.4) | transport `local-file` | transport `local-file` | transport `local-file` | transport `app-documents` | off: «нет постоянного хранилища заметок до этапа 10» |
| `userQuestions` (после MVP, §17.11.7) | transport `acp` при `_meta.codelab.ask` клиента | transport `acp` (встроенный `QuestionGate`) | transport `acp` (встроенный `QuestionGate`); off в `codelab -p` и `autopilot`: «нет человека» | transport `acp` | transport `acp` |
| `userHooks` (после MVP, §17.14.2) | transport `local` | transport `local` | transport `local` | off: «нет процессов» | off: «нет процессов» |

Как работает `fileListing` в `agent-serve`. С `--local-exec` на обоих транспортах
`LocalExecutionEnv` хоста обслуживает и файлы, и листинг в пределах `cwd` сессии.
Хост передаёт `localEnv` без `localListing`. На машине агента также работают MCP-серверы
конфигурации и клиента (§13.15). Команда `/config` по WebSocket остаётся выключенной.

Без флага файлы читаются и пишутся через ACP `fs/*`, чтобы
агент видел несохранённые буферы редактора клиента. Листинга каталога в ACP нет. При stdio
клиент запускает агента дочерним процессом, значит, они на одной машине, и `ls`/`search`
работают через локальную файловую систему, ограниченную тем же `BoundedEnv` с корнем `cwd`
сессии. Для WebSocket машины могут быть разными — инструменты выключаются с причиной, модель
пользуется `exec` (`ls`, `grep` через `terminal/*`), если он включён. Тем же условием после MVP
ограничена `languageServers`: языковой сервер читает неоткрытые файлы с диска по `rootUri` (§17.8.9).

**Команды встроенного агента через терминал клиента** (change `show-embedded-exec-output`, D2,
D3, D8, D12, D13). Профили `embedded-*` не меняются: `shellExec` и `backgroundJobs` остаются
transport `local`, и хост передаёт серверу `AcpServerConfig.localEnv`. Composition root desktop и
CLI открывает агента с `EmbeddedAgentConfig.execThroughClient: true`, мост передаёт его в
`AcpServerConfig.shellThroughClient`, и сервер при открытии сессии выбирает исполнение команд по
четырём правилам §13.1: при обязательной песочнице записи, на хосте Windows и с клиентом без
`terminal` — локально, иначе `exec` и фоновый `spawn` идут через `terminal/*` клиента, а файлы,
листинг и пути остаются у хоста. Решение принимает сервер по capability соединения, а не профиль:
профиль ядра соединения не видит. Процесс команды у клиента запускает раннер хоста из моста
(`hostProcessLauncher`, ENV-6, ENV-5), а не раннер приложения. Сценарный открыватель тестов и
`test-scenario --agent embedded` по умолчанию флаг не задают.

**Профиль `a2a-serve`** (после MVP, §17.15.4) — бинарь `codelab-agent serve --a2a`, ACP-клиента
нет: `shellExec`, `backgroundJobs`, `fileListing`, `languageServers`, `outputSpill`, `userHooks` —
transport `local`; `mcp` — `stdio`, `http` (только серверы конфига); `compaction`, `projectContext`,
`network`, `skills` — on; `sessionPersistence` — `jsonl-file`, lease `file`; `memory` —
`local-file`; `interactiveApproval` — transport `a2a` (`A2aPermissionGate`; задача без расширения
одобрений — вопрос = отказ, PERM-5); `userQuestions` — off: «в A2A нет вопроса с вариантами». Новых
capability профиль не вводит.

`sessions.lease.enabled: false` (§15.4) переводит lease `file` в `process` — для файловых систем
без атомарного `rename`; сравнение ревизии остаётся (§17.6.8).

## 10.5. Режим одобрения по умолчанию

Режимы сессии и их отображение на `PermissionMode` (§7) описаны в §13.6. Профиль задаёт режим
новой сессии по умолчанию; конфиг (`permissions.mode`) **заменяет** его и может как ослабить, так
и ужесточить (проектный слой — только сузить, §15.3); флаг запуска — изменить в любую сторону.
`autopilot` в конфиге запрещён (CFG-4): он включается только флагом запуска.

| Профиль | Режим по умолчанию | `PermissionMode` | Обоснование |
|---|---|---|---|
| `agent-serve` | `standard` | `write` | чтение без вопросов, правки и команды — с вопросом; как у Python-агента |
| `embedded-app-desktop` | `standard` | `write` | тот же UI одобрения, что и для внешнего агента |
| `embedded-cli` (REPL) | `standard` | `write` | вопрос `y / a / n` в терминале |
| `embedded-cli` (`-p`) | `standard` | `write` | агент спрашивает через `AcpPermissionGate`, CLI отвечает по `--approve` (по умолчанию `reject`, P-09); `--permission-mode bypass` или `autopilot` — явный выбор пользователя; критические команды отклоняются в любом случае (§7.7) |
| `mobile` | `standard` | `write` | shell нет; запись в память приложения всё равно спрашивается |
| `a2a-serve` (после MVP) | `standard` (`a2a.server.permission_mode`) | `write` | вопрос — `TASK_STATE_INPUT_REQUIRED` с расширением одобрений, без него — отказ; критические шаблоны и PERM-11 — всегда отказ; `autopilot` недоступен (§17.15.4) |
| `web` | `standard` | `write` | то же |

`autopilot` доступен только флагом `codelab -p --permission-mode autopilot` и `codelab-agent serve
--permission-mode autopilot`: в этом режиме критические шаблоны отклоняются без вопроса (PERM-9). Через
ACP (`session/set_mode`, `session/set_config_option`) `autopilot` недоступен.

## 10.6. Политика доверия вывода по профилю

`outputTrust` инструмента (§6.2) для `read`, `search` и `exec` уточняется профилем. MCP и
web-инструменты всегда `untrusted`, профиль это не меняет (TOOL-10).

| Источник | `agent-serve`, `a2a-serve`, `embedded-*` | `mobile`, `web` |
|---|---|---|
| `read` файла внутри `cwd` | `trusted` | `trusted` |
| `read` файла из каталогов `tools.untrusted_paths` (по умолчанию `node_modules`, `.dart_tool`, `vendor`) | `untrusted` | — |
| `search` | как `read` по пути каждого совпадения; если хоть одно совпадение `untrusted` — весь результат `untrusted` | `trusted` |
| `exec` с сетевой командой (список ниже) | `untrusted` | — |
| прочий `exec` | `trusted` | — |
| `task_create`, `task_update`, `task_list`, `task_get` (§17.16.3; до change `add-subagents-and-tasks` — `update_plan`) | `trusted` | `trusted` |
| `lsp` `diagnostics`, `symbols`, `rename` (после MVP, §17.8.7) | как `read`: `untrusted` для путей из `tools.untrusted_paths` | — |
| `lsp` `definition`, `references` (после MVP) | как `search`: хоть одна позиция вне `cwd` или в `tools.untrusted_paths` — весь результат `untrusted` | — |
| `lsp` `hover` (после MVP) | всегда `untrusted`: документация может прийти из чужого пакета | — |

**Сетевые команды `exec`** — единственный список; на него ссылается §6.3.6. Команда сетевая, если
любой её сегмент (части между `&&`, `||`, `;`, `|`, без ведущих присваиваний `VAR=x`) начинается с
одного из префиксов: `curl`, `wget`, `http`, `nc`, `ssh`, `scp`, `git clone`, `git fetch`,
`git pull`, `npm install`, `pnpm install`, `yarn install`, `pip install`, `dart pub get`,
`dart pub upgrade`. Префикс сравнивается по словам: `httpie` и `ncdu` не совпадают с `http` и `nc`.

```dart
abstract interface class OutputTrustPolicy {
  ContentTrust classify(AgentTool tool, Map<String, Object?> args, ToolExecutionResult result);
}
```

## 10.7. Алгоритм: buildAgentCore

```text
buildAgentCore(profile, services, config, streamFunction):
1. сужение по сервисам:
     services.gate == null        → interactiveApproval := off("PermissionGate не передан")
     services.mcp == null         → mcp := off("сервис MCP не передан")
     services.projectContext == null → projectContext := off("загрузчик контекста проекта не передан")
     baseEnv не реализует DirectoryListing → fileListing := off("env без листинга каталога")
     после MVP: tools.web.enabled = false → network := off("выключено конфигом") (§17.1.5);
       skills.enabled capability не сужает: это ключ сессии, false даёт сессии пустой снимок навыков
         (§17.2.8; Q44, Q45 change `add-agent-skills`); skills сужает только profile.<name>.skills;
       services.spills == null → outputSpill := off("хранилище выноса не передано");
       tools.spill.enabled = false → outputSpill := off("выключено конфигом") (§17.4.6);
       services.languageServers == null → languageServers := off("фабрика языковых серверов не передана");
       lsp.enabled = false → languageServers := off("выключено конфигом");
       нет ни одного включённого lsp.servers.<id> → languageServers := off("нет настроенных языковых серверов") (§17.8.9);
       backgroundJobs конфигом сужает только profile.<name>.background_jobs: off (причина — в offReasons);
         shellExec, jobs.enabled и BackgroundShell env сессии capability НЕ сужают — это решение
         сессии (шаг 4; change add-background-jobs, D12)
       services.memory == null или memory.enabled = false → memory := off (§17.11.4);
       services.questions == null или tools.ask.enabled = false → userQuestions := off (§17.11.7);
       services.hookLauncher == null → userHooks := off("запуск процессов не передан") (§17.14.2)
     shellExec включён, а baseEnv.exec — заглушка (MemoryExecutionEnv) → HostWiringException
2. проверка сервисов (HOST-3): для каждой включённой capability — таблица §10.8;
     нет сервиса → HostWiringException("capability <c> требует сервис <s>")
3. проверка конфига: defaultModel есть в каталоге; у модели есть contextWindow; MCP-серверы
     конфига используют только разрешённые транспорты (stdio в mobile → ConfigException)
3a. после MVP: плагины (§17.14.3.3)
4. env-цепочка (§4.3): env := BoundedEnv(EnvVarsEnv(services.baseEnv, allowlist, secrets), root: cwd)
     root задаётся при создании сессии; buildAgentCore создаёт фабрику env на сессию;
     readOnlyRoots := SpillService.dir сессии, если outputSpill включена (этап 3, §17.4.4),
     и после MVP корни skills (§17.2.3); readOnlyFs := локальная ФС агента (SpillStore.readFs); при включённой
     outputSpill фабрика создаёт SpillService на сессию и кладёт его в ToolServices.spill;
     фоновый режим сессии (change add-background-jobs, D3, D12) — один раз при открытии сессии:
       backgroundJobs включена и shellExec включена, jobs.enabled конфигурации сессии = true,
       базовый env сессии до BoundedEnv (SessionHostPorts.env ?? services.baseEnv) is BackgroundShell
         (обёртки реализуют порт только вместе с внутренним env, §4.2),
       сессия не дочерняя (JOB-10) → JobManager на сессию в ToolServices.jobs (§17.9.2.2);
       иначе ToolServices.jobs = null; корневая сессия при включённой capability пишет лог
       job.session_off{session_id, reason: config_disabled | env_unsupported}; дочерняя — не пишет
5. реестр инструментов:
     a. базовые: read, write, edit, task_create, task_update, task_list, task_get — над TaskList сессии
        в ToolServices.tasks (§17.16.2; до change add-subagents-and-tasks — update_plan)
     b. shellExec → exec;  fileListing → ls, search
     c. mcp → McpConnector: инструменты серверов подключаются на сессию (session/new, §13) и кладутся
        в реестр сессии поверх базового (§6.4)
     d. после MVP: network и tools.web.enabled → web_fetch, web_search (после ls/search, до MCP, §17.1.2);
        skills → skill (на сессию, если SkillCatalog.modelVisible не пуст, §17.2.3);
        subagents.enabled → agent (на сессию, enum типов из определений агентов, §17.3.2; при
          services.remoteAgents — и типы a2a:<имя> из a2a.agents, §17.15.3);
        subagents.background → ещё agent_status, agent_cancel (§17.3.8);
        subagents.follow_ups → ещё agent_send, agent_resume, agent_observe (§17.3.8.1; run_in_background в их схемах — только при subagents.background);
        languageServers → lsp (на сессию: LanguageServerToolFactory.openSession, после web_fetch и
          web_search, до MCP; хук сессии afterToolCall ставится после хуков хоста, §17.8.2, §5.2);
        фоновый режим сессии (шаг 4) → параметр run_in_background у exec, job_output, job_kill
          (на сессию, вместе с exec, §17.9.2.3); без него схема exec побайтово прежняя;
        после lsp и до MCP (§17.11): memory → memory; userQuestions → ask; inspect_image (задана
          роль vision, модель принимает картинки, env реализует BinaryFiles); tools.checkpoint.enabled →
          checkpoint; sessionPersistence и tools.history.enabled → session_history;
          tools.load: essential → discover_tools;
        compaction.engine: structured или session_history → context_expand (§17.13.4);
        плагины → инструменты active-плагинов после lsp, до MCP (§17.14.3.3)
     e. дубликат имени → HostWiringException (HOST-5); MCP-коллизия при подключении → сервер
        отключается с причиной, сессия продолжает работу
     f. выключенные инструменты (§6.3.8): удалить из реестра инструменты с toolEnabled == false;
        выключение agent удаляет agent_status, agent_cancel, agent_send, agent_resume, agent_observe; выключение exec — job_output, job_kill;
        on для отсутствующего встроенного → ConfigException; plan.disabledTools := имя → source
     g. после MVP: ToolLoadPlan сессии (tools.load, tools.mounted; §17.11.9) — какие схемы видимы
6. разрешения: PermissionPolicyFactory(mode: config.permissions.mode ?? profile.defaultMode (конфиг заменяет режим профиля, §10.5), gate,
     rules: PolicyRules(toolPolicies: config.permissions.tools, denyPatterns: config.permissions.deny)); политика ставится первым beforeToolCall-хуком (PERM-1);
     вторым — после MVP SessionHooks.before при включённой userHooks (§17.14.2.3);
     хуки хоста из SessionSpec.extraBeforeToolCall (например, ACP markInProgress, §13.7) — последними;
       у загруженной сессии — из SessionHostPorts.extraBeforeToolCall по тому же правилу;
       те же хуки — последними и у потомков субагентов, с цепочкой toolCallId (§17.3.3; D48 п. 1 change add-subagents-and-tasks)
     afterToolCall: хуки хоста из SessionSpec.extraAfterToolCall — первыми, затем (после MVP) SessionHooks.after (§17.14.2.3), затем хук сессии языковых серверов (§17.8.5)
7. промпт: секции в фиксированном порядке (§11.5), только для включённых capability (HOST-4)
8. LLM: stream := streamFunction — обязательный параметр: функцию начального снимка хост строит до
       сборки (createConfiguredStreamFunction(ProviderConfig из config.models,
       CoreLlmServices(services.http, services.clock, services.random, services.logger,
         diagnostics: services.llmDiagnostics; §2.10))), тесты — ScriptedStreamFunction;
     services.config != null и modelsFor == null → HostWiringException; modelsFor при сборке не
       вызывается — только на снимках, применённых перезагрузкой (D8 change add-config-writer-and-reload);
     ModelCatalog стартует из кэша и конфига без сети, refresh() запускается в фоне (§2.12.2)
9. runtime := AgentRuntime(env factory, tools, permissions, prompts, stream, sessions,
                           compaction: включено ли, budget, logger, clock, ids)
     после MVP: AgentLoopConfig сессии получает imageRefs := ImageRefRegistry сессии при
       images.dedup: true (§17.11.2.2), иначе null
10. plan := CorePlan(profile, toolNames, promptSections, offReasons); лог host.plan с plan
11. вернуть BuiltAgentCore(plan, …)
```

## 10.8. Требования capability к сервисам

| Capability | Обязательные сервисы и свойства |
|---|---|
| `shellExec` | `baseEnv` с настоящим `Shell.exec` (`LocalExecutionEnv` или `AcpClientExecutionEnv` при `terminal: true`) |
| `fileListing` | `baseEnv is DirectoryListing` |
| `mcp` | `McpConnector`, у которого `transports` содержит каждый транспорт из набора capability (HOST-3) |
| `compaction` | `StreamFunction` (всегда есть); модель резюме из каталога |
| `sessionPersistence` | `SessionStore`, не являющийся `MemorySessionStore`, если transport не `memory`; после MVP для lease `file` — `SessionLeaseStore` (`FileSessionLeaseStore`) и `ProcessProbe` из `codelab_agent_io` (§17.6.8), без них lease — `process` |
| `interactiveApproval` | `PermissionGate` |
| `projectContext` | `ProjectContextLoader` |
| `network` | `http.Client` (есть всегда); `NetworkAddressResolver` необязателен (§17.1.5) |
| `skills` | `SkillCatalog` в `SessionSpec`, загруженный хостом (§17.2.1); пустой каталог — нет схемы и секций (SKL-5) |
| `outputSpill` | `SpillStore` с `readFs` (локальная ФС агента, §17.4.2) |
| `languageServers` | `LanguageServerToolFactory` (`codelab_agent_lsp`) поверх `ByteProcessLauncher` (`LocalProcessLauncher` из `codelab_agent_io`, §17.8.2); `shellExec` не требуется |
| `backgroundJobs` | Сервиса сборка не требует (HOST-3 не применяется): фоновый режим получает **сессия**, если её базовый env до `BoundedEnv` реализует `BackgroundShell` (§4.2, §17.9.2.1), `shellExec` включена, `jobs.enabled: true` и сессия не дочерняя; иначе — без фонового режима и с логом `job.session_off` (ниже). Журнал вывода в каталоге выноса в change `add-background-jobs` не ведётся (D1). `ProcessProbe` необязателен: без него восстановление после сбоя пишет `interrupted` с исходом `unknown` и сироту не трогает (итерация 2, D13.1) |
| `memory` | `MemoryStore` (`FileMemoryStore` из `codelab_agent_io`, §17.11.4) |
| `userQuestions` | `QuestionGate` (`AcpQuestionGate` ACP-адаптера или шлюз встроенного хоста, §17.11.7) |
| `userHooks` | `ByteProcessLauncher` (`hookLauncher`; `LocalProcessLauncher` из `codelab_agent_io`) |

**Фоновый режим сессии** (change `add-background-jobs`, D3, D12, D19). Почему решение принимает
сессия, а не сборка: env у `agent-serve` свой на каждое соединение (`SessionHostPorts.env`), а
`jobs.enabled` проектного слоя относится к папке сессии. Решение принимается один раз при открытии
сессии и до её закрытия не меняется. Режимы агента отличаются только env под сессией:

| Режим | Базовый env сессии | `BackgroundShell` | Итерация change |
|---|---|---|---|
| `embedded-cli`, `embedded-app-desktop` | `LocalExecutionEnv` | да | 1 |
| Хост с локальным исполнением по stdio или WebSocket | `localEnv(cwd)` хоста (`LocalExecutionEnv`) | да | 1 (для бинаря — `--local-exec --workspace-root <dir>`, §15.6) |
| `serve`, клиент объявил `clientCapabilities.terminal: true` | env клиента ACP с `BackgroundShell` | да | 3 |
| `serve`, `terminal` не объявлен (поле нет или `false`) | env клиента ACP без `BackgroundShell` | нет | — |
| `serve` до итерации 3 | env клиента ACP | нет | — |

Условие `clientCapabilities.terminal` проверяет ACP-сервер при `session/new` и `session/load`
(открытие из журнала), выбирая вариант env клиента (§13; D15): ACP запрещает агенту вызывать
`terminal/*`, если клиент `terminal` не объявил (`docs/protocols/acp/protocol/10-Terminal.md`,
«Checking Support»). Ядро о capability клиента не знает: оно видит только `is BackgroundShell`.

Диагностика выключения (HOST-4: модель причину не видит, у неё просто нет параметра и инструментов):

* `profile.<name>.background_jobs: off` — `CorePlan.offReasons` и лог `host.plan` (HOST-1), как у
  любой capability;
* capability включена, а корневая сессия фонового режима не получила — лог `job.session_off`
  (info) с `session_id` и `reason` из закрытого списка: `config_disabled` (`jobs.enabled: false`),
  `env_unsupported` (базовый env без `BackgroundShell`; так до итерации 3 у `serve`). Дочерние сессии лог не пишут: у них фонового режима нет по правилу JOB-10;
* итерация 3: клиент не объявил `terminal` — ACP-сервер пишет `acp.session.background_off` (info)
  с `session_id` и `reason: "client_terminal_not_declared"`; тогда же ядро пишет `job.session_off`
  с `env_unsupported`. Пути, команды и capabilities клиента целиком в лог не попадают.

У `serve --stdio` базовый env сессии —
`ListingOverlayEnv(env клиента ACP, localListing(cwd))` (`AcpAgentServer`, ветка без `localEnv`).
По правилу обёрток (§4.2; design.md D3, ENV-4) обёртка реализует `BackgroundShell`, только если
его реализует env клиента, поэтому проверка `baseEnv is BackgroundShell` смотрит на одну обёртку
и не знает об её устройстве: до итерации 3 и у клиента без `terminal` — `false`, с итерации 3 при
`terminal: true` — `true`. Локальный env листинга на решение не влияет.

## 10.9. Правило «выключено — невидимо»

Выключенная capability не оставляет на поверхности модели ни одного токена (HOST-4):

* схемы инструментов строятся из реестра, а в реестр попадают только инструменты включённых capability;
* секции промпта подключаются по тому же плану; в базовом промпте нет фраз вроде «если у тебя есть `exec`» — текст про `exec` живёт только в секции `tools/exec`;
* примеры в описаниях базовых инструментов не упоминают выключаемые инструменты;
* slash-команды выключенных capability (`/compact` без `compaction`) не попадают в `available_commands_update`;
* выключенный инструмент (T-26) невидим так же: нет схемы, секции и строки в `Available tools` (TOOL-12);
* после MVP: без `memory` нет схемы `memory`, секции `tools/memory` и вставки заметок; без `userQuestions` нет схемы `ask`; `userHooks` поверхности модели не добавляет и при выключении ничего не убирает (§17.11, §17.14.2).

Причины выключения видит человек, а не модель: `CorePlan.offReasons` уходит в лог `host.plan` и
в вывод `codelab-agent doctor`.

```mermaid
flowchart TD
    P["профиль хоста"] --> N["сужение флагами и конфигом"]
    N --> S["сужение по переданным сервисам"]
    S --> V{"у каждой включённой capability есть сервис?"}
    V -->|нет| E["HostWiringException с именем сервиса"]
    V -->|да| T["реестр инструментов по плану"]
    T --> C{"коллизия имён?"}
    C -->|да| E2["HostWiringException"]
    C -->|нет| R["PermissionPolicy первым хуком"]
    R --> PR["промпт из секций включённых capability"]
    PR --> RT["AgentRuntime и CorePlan"]
```

## 10.10. Инварианты

1. **HOST-1.** Каждая capability в профиле имеет явное состояние; `off` и `transport` — непустую причину.
2. **HOST-2.** Профиль и сужение при запуске могут только сужать возможности платформы; расширение — `HostWiringException` при создании профиля.
3. **HOST-3.** Включённая capability без своего сервиса — `HostWiringException` при сборке, а не сбой во время хода.
4. **HOST-4.** Выключенная capability не выводит на поверхности модели ни одного токена: ни схемы инструмента, ни секции промпта, ни slash-команды.
5. **HOST-5.** Коллизия имён встроенных инструментов — ошибка сборки; коллизия MCP-инструмента — отключение этого MCP-сервера с причиной.
6. **HOST-6.** Хосты не собирают ядро вручную: единственный путь — `buildAgentCore`.
7. **HOST-7.** Режим одобрения новой сессии по умолчанию задаёт профиль; `permissions.mode` из конфига заменяет его в любую сторону (проектный слой только сужает, §15.3); `autopilot` включается только флагом запуска.

## 10.11. Обоснование решения

* **Семь capability, а не флаги на каждый инструмент.** Capability описывают свойства платформы
  и транспорта, а не вкусы пользователя; их мало, и каждая проверяется тестом матрицы.
* **Сужение, а не включение.** Профиль — потолок платформы. Флаг или конфиг, который «включает»
  shell на iOS, — ошибка конфигурации, и лучше узнать о ней при старте.
* **Причина у каждого `off`.** Без причины выключенный инструмент выглядит как «модель
  разучилась»; с причиной это одна строка в `codelab-agent doctor`.
* **Листинг по stdio — локально.** Это единственный способ дать модели `ls`/`search` при работе
  через ACP без расширения протокола; условие «stdio — та же машина» проверяемо и честно.

## 10.12. Как проверить

* Тест матрицы: для каждого профиля список схем инструментов, секций промпта и slash-команд совпадает с golden-файлом `test/host/profiles/<profile>.golden.json` (HOST-1, HOST-4).
* Тест паритета профилей: один сценарий на scripted LLM («прочитай файл, измени, покажи план») даёт одинаковую последовательность `AgentEvent` в `agent-serve` (на fake ACP-клиенте), `embedded-app-desktop` и `embedded-cli` — различаются только env и gate.
  Паритет — свойство ядра, а не хоста, поэтому тест живёт в тестах ядра: [`packages/dart/codelab_agent_core/test/host/profile_event_parity_test.dart`](../../../../packages/dart/codelab_agent_core/test/host/profile_event_parity_test.dart). Ядро собирается напрямую `buildAgentCore` с одинаковыми env и gate на всех трёх прогонах; сервер ACP и транспорт в сравнение не входят. Расхождение хостов на уровне ACP (бинарь `codelab-agent` и `codelab_embedded`) ловит прогон корпуса фикстур `codelab test-scenario --agent embedded` рядом с прогоном против бинаря (`openspec/changes/archive/2026-11-02-add-embedded-agent-mode/design.md`, D1 (в)).
* Тест «включено без сервиса» → исключение с именем сервиса (HOST-3); тест расширения `mcp` в `mobile` до `stdio` → исключение (HOST-2).
* Тест коллизии: два встроенных инструмента с одним именем → ошибка сборки; MCP-сервер с инструментом-дубликатом → сервер отключён, сессия создана (HOST-5).
* Тест-сторож: в `apps/codelab_agent` и `codelab_embedded` нет `ToolRegistry(`, `Agent(` и `AgentRuntime(` вне `buildAgentCore` (HOST-6).
* Тест режима по умолчанию: `codelab -p` без TTY и без флагов → агент спрашивает через `AcpPermissionGate`, CLI отвечает по `--approve reject` (по умолчанию): вызов `write` отклонён с причиной (`rejected`, в stderr `codelab: rejected … (policy reject)`), ход продолжается; с `--approve allow-all` или `--permission-mode bypass` — исполнен (HOST-7, P-09, §7.7).
* Тест `outputTrust`: `exec curl …` в `agent-serve` даёт результат в ограде, `exec dart test` — без неё.
* `host_profile_test.dart` и golden-матрицы профилей (change `add-background-jobs`, D12): `embedded-app-desktop` над `LocalExecutionEnv` — у сессии `run_in_background`, `job_output`, `job_kill`, `offReasons` без `backgroundJobs`; сессия над env без `BackgroundShell` — схема `exec` побайтово прежняя, лог `job.session_off` с `reason: env_unsupported`; `jobs.enabled: false` — `config_disabled`; `profile.embedded-cli.background_jobs: off` — причина в `offReasons`, без `config.key.not_applied`; дочерняя сессия лог не пишет.

---

← [9. Сжатие контекста](09-compaction.md) · [Оглавление ядра](../agent-core-architecture.md) · [11. Промпты](11-prompts.md) →
