import 'dart:io';
import 'dart:math';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:codelab_agent_io/testing.dart';
import 'package:codelab_agent_mcp/codelab_agent_mcp.dart';
import 'package:http/testing.dart';

import '../assemble.dart';
import '../embedded_agent.dart';
import '../embedded_agent_config.dart';

/// Открыватель встроенного агента со сценарием модели — блоком `llm` формата
/// фикстур (`agent-core-architecture` §14; design.md change
/// `add-embedded-agent-mode`, D8).
///
/// Почему: тестам app, CLI и драйверу `codelab test-scenario` нужен
/// детерминированный агент без сети и ключа. Разбор сценария и слой
/// провайдеров сценария — тот же код `codelab_agent_io` (`LlmScript`,
/// `withScriptedProviders`), что у `codelab-agent serve --llm-script`, поэтому
/// бинарь и встроенный агент читают файл сценария одинаково.
///
/// Для чего: единственный открыватель, который принимает профиль `agent-serve`
/// (файлы и команды через клиента, как у бинаря по stdio) и режим разрешений
/// [permissionMode] (`setup.mode` фикстуры). Конфигурация строится загрузчиком
/// со `scripted: true`: файлы `$CODELAB_HOME` и проекта не читаются, окружение —
/// только `CODELAB_HOME`, секретов нет, сеть закрыта.
///
/// Как использовать: `scriptedEmbeddedAgentOpener(llm: …, codelabHome: tmp,
/// logger: …)` и `await opener(cwd: …, hostProfile: …)`. [hostProfile], если
/// задан, заменяет профиль вызова. [sessionsDir] включает журнал JSONL, иначе
/// сессии в памяти (`sessionPersistence` сужается). Невалидный сценарий —
/// `LlmScriptException`. [models] (`provider/model`) — каталог моделей сессии
/// вместо единственной модели блока `llm`: так тесты проверяют выбор модели
/// (опция `model`), как флаги `--model` у `codelab-agent --llm-script`.
/// [clock] и [ids] — швы детерминизма (PKG-6); по умолчанию системные.
///
/// Путь хоста (design.md change `unify-host-paths`, D7): как у
/// `localEmbeddedAgentOpener`, `localHostPaths` берётся один раз и тот же
/// экземпляр передаётся серверу ACP, базовому окружению и фабрике `localEnv`.
/// [onAssembled] — шов теста: получает конфигурацию и службы, переданные
/// сборке агента (проверка «один стиль»); рабочий код его не задаёт.
///
/// Проба процессов (design.md change `add-background-jobs`, D17.1, D13.1
/// «Проводка»): по умолчанию [localProcessProbe] выключен, и в службах хоста
/// `processProbe == null`. Открыватель общий для фикстур и журналов сессий, а
/// pid из фикстур нельзя проверять на настоящей машине — прогоны остаются
/// детерминированными. Сквозному тесту восстановления после сбоя (настоящие
/// процессы, сирота прошлого запуска) нужна живая проверка, поэтому он
/// передаёт `localProcessProbe: true` — тогда в службы кладётся
/// `LocalProcessProbe()`.
///
/// [execThroughClient] (change `show-embedded-exec-output`, D3): по умолчанию
/// `false`, фикстуры корпуса с `embedded-cli` не меняются; `true` включает
/// команды через `terminal/*` клиента.
EmbeddedAgentOpener scriptedEmbeddedAgentOpener({
  required Map<String, Object?> llm,
  required String codelabHome,
  required Logger logger,
  String? hostProfile,
  String? permissionMode,
  String? sessionsDir,
  List<String> models = const [],
  bool localProcessProbe = false,
  bool execThroughClient = false,
  Clock clock = const SystemClock(),
  IdGenerator? ids,
  void Function(EmbeddedAgentConfig config, EmbeddedHostServices services)?
  onAssembled,
}) {
  // Параметр вызова называется так же, как параметр фабрики (тип
  // `EmbeddedAgentOpener`), поэтому заданный профиль запоминается заранее.
  final forcedProfile = hostProfile;
  return ({required String cwd, required String hostProfile}) async {
    final profile = forcedProfile ?? hostProfile;
    final files = sessionsDir == null
        ? null
        : JsonlSessionStore(root: sessionsDir, clock: clock, logger: logger);
    final store = CwdTrackingStore(files ?? MemorySessionStore());
    final script = LlmScript.fromJson(
      llm,
      models: [for (final id in models) ModelId(id)],
      clock: clock,
      cwdOf: store.cwdOf,
    );
    final environment = {'CODELAB_HOME': codelabHome};
    // Один стиль хоста на открыватель, в том числе для загрузчика (D7).
    final hostPaths = localHostPaths;
    final loaded = ConfigLoader(hostPaths: hostPaths).load(
      cwd: cwd,
      environment: environment,
      flags: withScriptedProviders(
        ConfigTree(
          kind: ConfigLayerKind.flags,
          source: 'flags',
          values: {
            if (permissionMode != null) 'permissions': {'mode': permissionMode},
          },
        ),
        script.models,
      ),
      scripted: true,
    );
    if (loaded.issues.isNotEmpty) {
      throw EmbeddedAgentConfigException(loaded.issues, home: codelabHome);
    }
    final env = LocalExecutionEnv(cwd: cwd, hostPaths: hostPaths);
    final loader = ProjectFilesLoader(
      home: null,
      userHome: null,
      local: env,
      hostPaths: hostPaths,
    );
    // Сети у сценария нет: запрос к провайдеру — ошибка теста. Тот же клиент
    // стоит под HTTP-транспортом MCP.
    final http = MockClient(
      (_) async => throw StateError('the scripted agent has no network'),
    );
    final agentConfig = EmbeddedAgentConfig(
      hostProfile: profile,
      core: loaded.config!,
      host: loaded.host!,
      hostPaths: hostPaths,
      execThroughClient: execThroughClient,
    );
    final services = EmbeddedHostServices(
      baseEnv: env,
      localEnv: (sessionCwd) =>
          LocalExecutionEnv(cwd: sessionCwd, hostPaths: hostPaths),
      sessions: store,
      // Порт `usage.json` — только при файловом журнале (design.md change
      // `add-usage-ledger`, D3, D11): иначе `/usage` строит отчёт в памяти.
      usageLedger: files == null ? null : JsonlUsageLedgerStore(files),
      secrets: openHostSecrets(
        codelabHome: codelabHome,
        environment: environment,
        backend: 'env',
        debug: false,
        logger: logger,
        selectionReason: 'forced by scripted opener',
      ),
      http: http,
      // Как у бинаря и `localEmbeddedAgentOpener` (D1: проводка MCP —
      // осознанный дубль): без коннектора план выключает capability `mcp`, и
      // `initialize` перестаёт объявлять `mcpCapabilities.http`, а корпус
      // `acp/initialize-capabilities` ждёт `true`. Серверы MCP фикстур
      // (`setup.mcp`) в процесс не передаются (драйвер пропускает их, D8).
      mcp: McpClientConnector(
        transports: McpTransports(
          stdio: StdioMcpTransportFactory(
            hostEnvironment: environment,
            hostPaths: hostPaths,
          ),
          http: StreamableHttpTransportFactory(client: http, clock: clock),
        ),
        clock: clock,
        // Джиттер задержек повтора MCP-серверов (D11, PKG-6).
        random: Random(0),
      ),
      logger: logger,
      clock: clock,
      ids: ids ?? RandomIdGenerator(Random.secure()),
      random: Random(0),
      platform: Platform.operatingSystem,
      // Как у бинаря со сценарием: контекст проекта читается, а
      // `$CODELAB_HOME` — нет, прогон не зависит от файлов разработчика.
      projectFiles: loader,
      // Навыки подключены как у `--llm-script` (D19): без пользовательского
      // уровня. Конфигурацию с `extra_roots` и `trusted_projects` этому
      // открывателю не задать, поэтому навыков он фактически не видит.
      skillFiles: loader,
      hostFiles: env,
      // Только по явной просьбе (D17.1): умолчание — без пробы, см. doc выше.
      processProbe: localProcessProbe ? LocalProcessProbe() : null,
    );
    onAssembled?.call(agentConfig, services);
    return assembleEmbeddedAgent(
      config: agentConfig,
      services: services,
      models: FixedModelCatalog(script.models),
      streamFunction: script.function.call,
      extraNarrowing: {
        if (sessionsDir == null)
          HostCapability.sessionPersistence: const CapabilityOff(
            'сценарий: сессии в памяти',
          ),
      },
    );
  };
}
