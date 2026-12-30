import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show Implementation;
import 'package:codelab_agent_acp/codelab_agent_acp.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:codelab_agent_io/testing.dart';
import 'package:codelab_agent_mcp/codelab_agent_mcp.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

import '../cli/serve_args.dart';
import 'host_shutdown_exception.dart';
import 'serve_config.dart';

/// Версия бинаря в `agentInfo` ответа `initialize`.
const agentVersion = '0.1.1';

/// Хост ядра в бинаре `codelab-agent`: собранное ядро и конфиг ACP-сервера.
///
/// Почему: хост решает, откуда модель (провайдеры конфигурации или сценарий),
/// где журнал (`JsonlSessionStore` или память; у сценария — память или
/// каталог `--sessions-dir`) и где исполняются инструменты. С `--local-exec`
/// файлы и команды обслуживает агент в пределах выбранных рабочих папок
/// (это ограничение `cwd`, а не песочница для команд). Без флага они идут
/// через клиента, локальный листинг доступен по stdio. Ядро собирается через
/// `buildAgentCore` (HOST-6; design.md change `add-codelab-agent-binary`, D3).
///
/// Для чего: одно ядро на процесс; `serve --stdio` и `serve --ws` создают на
/// нём сервер [createServer] и обслуживают им соединения. Настройки ядра
/// приходят из результата `ConfigLoader` (файлы, переменные, флаги): каталог
/// моделей, маршрут провайдеров, журнал сессий, сужение профиля и MCP-серверы
/// конфигурации (design.md change `add-agent-configuration`, D4, D10, D11).
///
/// Как использовать: `await AgentHost.build(options, logger: …, loaded: …)` —
/// [loaded] обязателен: это результат `loadServeConfig(options, cwd: …)`, и
/// хост не выбирает каталог проекта сам (тесты не должны читать `.codelab/`
/// рабочего каталога).
/// Невалидный сценарий даёт [UsageError], невалидный конфиг —
/// `ConfigException`; затем [createServer] и `server.serve(transport)`; в
/// конце — [shutdown]. [httpClient] — шов тестов (`MockClient`); без него
/// создаётся один `http.Client` на процесс (PKG-6).
///
/// Живая перезагрузка (design.md change `add-config-writer-and-reload`, D8,
/// D13; agent-binary «Перезагрузка конфига в serve»): без `--llm-script` хост
/// создаёт `FileConfigSource` корня запуска, передаёт его ядру вместе с
/// `modelsFor` и владеет им — [shutdown] закрывает источник после
/// `runtime.dispose()`. От папки запуска хост берёт процесс (секреты, журнал,
/// HTTP-клиент, профиль, наблюдатель) и снимок корня. По stdio или с
/// `--local-exec` без сценария папка сессии задаёт `CoreConfig` (провайдеры,
/// разрешения, бюджет, MCP-серверы конфигурации): тот же источник служит
/// портом `ProjectConfigLoader` (design.md change `require-project-folder`,
/// D21, Q18). По WebSocket даже с локальным исполнением хост собирает ядро с
/// `configCommand: false`: ответ
/// `/config check` содержит пути и тексты проблем машины агента, а клиент
/// WebSocket может быть на другой (R0-3).
final class AgentHost {
  AgentHost._({
    required this.core,
    required this.serverConfig,
    required ExecutionEnv baseEnv,
    required Logger logger,
    required Clock clock,
    required http.Client httpClient,
    required FileConfigSource? source,
  }) : _baseEnv = baseEnv,
       _logger = logger,
       _clock = clock,
       _httpClient = httpClient,
       _source = source;

  final BuiltAgentCore core;
  final AcpServerConfig serverConfig;
  final ExecutionEnv _baseEnv;
  final Logger _logger;
  final Clock _clock;
  final http.Client _httpClient;
  final FileConfigSource? _source;
  final _servers = <AcpAgentServer>[];

  /// Базовое окружение, переданное ядру.
  ///
  /// Для чего: тест «один стиль путей на хост» проверяет, что `hostPaths`
  /// окружения, фабрики `serverConfig.localListing` и сервера — один экземпляр
  /// (design.md change `unify-host-paths`, D7).
  @visibleForTesting
  ExecutionEnv get baseEnv => _baseEnv;

  /// Источник конфига, переданный ядру; `null` со сценарием `--llm-script`.
  ///
  /// Для чего: тесты проверяют, что источник есть и закрыт после [shutdown];
  /// закрывает его только хост.
  @visibleForTesting
  ConfigSource? get configSource => _source;

  /// [cwd] — корень проектных слоёв: тот же, что у `loadServeConfig` для
  /// [loaded] (источник перезагрузки и пути PERM-11 строятся от него); по
  /// умолчанию каталог процесса. [modelsFor] — шов тестов: заменяет фабрику
  /// «функция модели и каталог по снимку»; по умолчанию — провайдеры
  /// конфигурации (`createConfiguredStreamFunction` + `StaticModelCatalog`).
  /// Со сценарием не используется. [hostPaths] — стиль путей хоста (по
  /// умолчанию `localHostPaths`, D7): хост берёт его один раз и передаёт тот же
  /// экземпляр серверу ACP, базовому окружению, фабрике окружения сессии, MCP и
  /// PERM-11; шов тестов ветки Windows.
  static Future<AgentHost> build(
    ServeOptions options, {
    required Logger logger,
    required ConfigLoadResult loaded,
    Clock clock = const SystemClock(),
    http.Client? httpClient,
    String? cwd,
    HostPaths? hostPaths,
    @visibleForTesting ConfiguredModels Function(CoreConfig config)? modelsFor,
  }) async {
    final root = cwd ?? Directory.current.path;
    final style = hostPaths ?? localHostPaths;
    // Невалидный конфиг — `ConfigException` со всеми проблемами; значения
    // секретов в них нет (CFG-2).
    final loadedConfig = loaded;
    final config = loadedConfig.orThrow();
    final settings = loadedConfig.host!;
    logConfigWarnings(logger, loadedConfig);
    if (options.debugLlmErrors) {
      // Переменная легко остаётся в профиле оболочки: одна запись при старте
      // сообщает, что лог содержит тела ответов провайдера (D3, «Режим,
      // забытый включённым»). Полей нет: ни значений, ни путей.
      logger.log(LogLevel.warning, 'llm.provider_error.body_enabled');
    }

    final stdio = options.transport == ServeTransport.stdio;
    final localExec = options.localExec;
    final agentSide = stdio || localExec;
    if (localExec) {
      logger.log(
        LogLevel.warning,
        'serve.local_exec',
        fields: {
          'transport': options.transport.name,
          'workspace_roots': [
            for (final root in options.workspaceRoots) root.resolved,
          ],
          'message': 'files and commands of every session run on this machine',
        },
      );
    }
    final narrowing = <HostCapability, CapabilityState>{
      // Без явного разрешения на локальное исполнение клиент WebSocket
      // не должен видеть файлы агента или запускать MCP-серверы на хосте.
      if (!agentSide)
        HostCapability.fileListing: const CapabilityOff(
          'WebSocket: клиент может быть не на этой машине',
        ),
      // Отключаем и серверы конфигурации, и серверы клиента (D5).
      if (!agentSide)
        HostCapability.mcp: const CapabilityOff(
          'stdio MCP servers are disabled over WebSocket',
        ),
    };

    final ModelCatalog catalog;
    final StreamFunction streamFunction;
    final SessionStore sessions;
    // Файл журнала usage сессии: только у журнала на диске; сценарий пишет его
    // лишь в явном `--sessions-dir` (change `add-usage-ledger`, D3, D13).
    UsageLedgerStore? usageLedger;
    // Фабрика пары «функция модели + каталог» для перезагрузки; со сценарием
    // источника нет, и она не нужна (D8, «modelsFor и streamFunction»).
    ConfiguredModels Function(CoreConfig config)? reloadModels;
    // Один резолвер на процесс: им пользуются функция модели (ключ и заголовки
    // провайдеров, при первом запросе) и ядро (MCP-серверы конфигурации, перед
    // подключением; D4). Хранилище выбирает `openHostSecrets` по
    // `secrets.backend` загруженного конфига (D11, D15). Сценарий `--llm-script`
    // всегда использует `env` независимо от конфига: он не читает
    // `$CODELAB_HOME`, а тесты не должны открывать `secrets.yaml`
    // разработчика; секреты сценария задаются `CODELAB_SECRET_<…>` (D11).
    final SecretResolver secrets;
    try {
      secrets = openHostSecrets(
        codelabHome: options.codelabHome,
        environment: options.environment,
        backend: options.llmScript != null ? 'env' : settings.secretsBackend,
        debug: options.debugSecrets,
        logger: logger,
        selectionReason: options.llmScript != null
            ? 'forced by --llm-script'
            : null,
      );
    } on SecretStoreUnavailableException catch (error) {
      // Недопустимый `secrets.backend` загрузка конфига уже отвергла; сюда
      // попадает только расхождение платформы (защита в глубину, D7): код `64`
      // до старта транспорта.
      throw UsageError('secrets.backend: ${error.reason}');
    }
    // Клиент создаётся после хранилища секретов: ошибка выше (код `64`) не должна
    // оставлять открытый сокетный клиент.
    // HTTP-клиент хоста: один на процесс, им пользуются провайдеры LLM и
    // streamable HTTP MCP-серверов; закрывается в `shutdown` (PKG-6).
    final client = httpClient ?? http.Client();
    if (options.llmScript case final path?) {
      // Сценарий не трогает `$CODELAB_HOME`: журнал на диске — только в
      // каталоге `--sessions-dir` (D1 change `add-llm-script-session-store`),
      // а `sessions.dir` и `sessions.fsync` конфигурации к сценарию не
      // применяются (о заданном ключе хост сообщает ниже).
      for (final key in [
        if (settings.sessionsDir != null) 'sessions.dir',
        if (settings.fsync != null) 'sessions.fsync',
      ]) {
        // Со сценарием читается только файл `--config` / `CODELAB_CONFIG`,
        // поэтому он и есть источник ключа.
        logger.log(
          LogLevel.warning,
          'config.key.not_applied',
          fields: {
            'key': key,
            'source':
                options.configPath ?? options.environment['CODELAB_CONFIG'],
          },
        );
      }
      final files = options.sessionsDir == null
          ? null
          : JsonlSessionStore(
              root: options.sessionsDir!,
              clock: clock,
              logger: logger,
            );
      final store = CwdTrackingStore(files ?? MemorySessionStore());
      final LlmScript script;
      try {
        script = LlmScript.load(
          path,
          models: options.models,
          clock: clock,
          cwdOf: store.cwdOf,
        );
      } on LlmScriptException catch (error) {
        // Разбор сценария — в `codelab_agent_io` (D8 change
        // `add-embedded-agent-mode`); бинарь отвечает кодом `64`.
        throw UsageError(error.message);
      }
      catalog = FixedModelCatalog(script.models);
      streamFunction = script.function.call;
      sessions = store;
      // Порт `usage.json` — только при `--sessions-dir`: каталог задан явно и
      // принадлежит тесту (драйвер `test-scenario` даёт временный), поэтому
      // фикстуры `usageLedger` видят «rebuilt from journal» (change
      // `add-usage-ledger`, D3, D11). Без каталога сессии в памяти — отчёт
      // `/usage` строится «in memory».
      if (files != null) {
        usageLedger = JsonlUsageLedgerStore(files);
      }
      // `buildAgentCore` не видит память под обёрткой, поэтому capability
      // сужает хост (D2).
      if (options.sessionsDir == null) {
        narrowing[HostCapability.sessionPersistence] = const CapabilityOff(
          '--llm-script: сессии в памяти',
        );
      }
    } else {
      // Каталог — модели всех провайдеров конфигурации, запрос уходит
      // провайдеру выбранной модели (D11).
      // Одна фабрика на старт и на каждую перезагрузку: хост с источником
      // строит начальную функцию и каталог одним вызовом того же замыкания
      // (D8, «modelsFor и streamFunction при сборке»). Сервисы LLM — одни на
      // процесс (PKG-6); цепочки провайдеров строятся заново на каждом
      // снимке, потому что держат разрешённый ключ.
      final llm = CoreLlmServices(
        httpClient: client,
        clock: clock,
        random: Random.secure(),
        logger: logger,
        // Режим диагностики (design.md change `log-provider-error-body`, D3):
        // сервисы одни на процесс, перезагрузка конфига их переиспользует.
        logProviderErrorBodies: options.debugLlmErrors,
      );
      reloadModels =
          modelsFor ??
          (snapshot) => (
            stream: createConfiguredStreamFunction(
              snapshot,
              llm,
              secrets: secrets,
            ),
            catalog: StaticModelCatalog(snapshot.providers, logger: logger),
          );
      final initialModels = reloadModels(config);
      catalog = initialModels.catalog;
      streamFunction = initialModels.stream;
      final journals = openHostSessions(
        codelabHome: options.codelabHome,
        settings: settings,
        clock: clock,
        logger: logger,
      );
      sessions = journals;
      usageLedger = JsonlUsageLedgerStore(journals);
    }
    logger.log(
      LogLevel.info,
      'host.config.loaded',
      fields: {
        'sources': loadedConfig.sources,
        'warnings': loadedConfig.warnings.length,
        'project_root': config.projectRoot,
        'transport': options.transport.name,
        'models': [for (final m in catalog.models) m.id.value],
      },
    );

    // Сужение из `profile.agent-serve.*` применяется первым, сужение
    // транспорта — вторым: повторное сужение допустимо, расширить профиль
    // нельзя (HOST-2).
    // Один локальный env хоста: и базовое окружение инструментов, и чтение
    // файлов проекта идут через один и тот же экземпляр.
    // Логгер хоста — для `exec.tree_walk_failed` (D13.9, меры 3 и 6).
    final localEnv = LocalExecutionEnv(
      cwd: root,
      hostPaths: style,
      logger: logger,
    );
    // Пути PERM-11 (D8): те же входы, что у загрузки конфига. Сценарий
    // `--llm-script` `$CODELAB_HOME` не читает, поэтому защищает только
    // список §7.6.1. Непредставимый путь защиты (UNC, недопустимый сегмент у
    // `$CODELAB_HOME` или абсолютного корня навыков) — ошибка использования
    // (код `64`, `serve.usage`), а не сбой: хост без защиты пути не
    // собирается, текст исключения пути не содержит (D6 «Ошибка пути PERM-11
    // у хоста»).
    final AgentConfigPaths? agentConfigPaths;
    try {
      agentConfigPaths = options.llmScript != null
          ? null
          : agentConfigPathsFor(
              cwd: root,
              environment: options.environment,
              extraConfig: options.configPath,
              // Абсолютные и `~`-элементы `skills.extra_roots` корня запуска —
              // пути хоста PERM-11 (D19, `skillExtraRoots`).
              skillExtraRoots: config.skills.extraRoots,
              hostPaths: style,
            );
    } on ConfigUsageException catch (error) {
      throw UsageError(error.message);
    }
    // По умолчанию cwd удалённого клиента не даёт доступа к файлам хоста.
    if (!agentSide) {
      logger.log(
        LogLevel.info,
        'project_files.skipped',
        fields: {
          'reason': 'project files are not read over WebSocket',
          'transport': options.transport.name,
        },
      );
    }

    final profile = HostProfile.of('agent-serve')
        .narrowed(settings.profileNarrowing['agent-serve'] ?? const {})
        .narrowed(narrowing);
    // Источник создаётся последним перед сборкой: конструктор запускает
    // наблюдатель, и всё, что может бросить раньше (сценарий, секреты,
    // журнал), не должно оставить его работающим. Со сценарием источника нет
    // (D13); `config.watch: false` даёт источник без наблюдателя.
    final source = options.llmScript != null
        ? null
        : serveConfigSource(
            options,
            initial: loadedConfig,
            cwd: root,
            clock: clock,
            logger: logger,
            hostPaths: style,
          );
    final ProjectFilesLoader? projectLoader = agentSide
        ? ProjectFilesLoader(
            home: options.llmScript == null ? options.codelabHome : null,
            userHome: options.llmScript == null
                ? userHomeOf(options.environment)
                : null,
            local: localEnv,
            hostPaths: style,
          )
        : null;
    final BuiltAgentCore core;
    try {
      core = buildAgentCore(
        profile: profile,
        services: AgentCoreServices(
          baseEnv: localEnv,
          gate: const _ConnectionGate(),
          logger: logger,
          clock: clock,
          ids: RandomIdGenerator(Random.secure()),
          sessions: sessions,
          usageLedger: usageLedger,
          // Проба процессов ОС для фоновых задач и восстановления после сбоя
          // (change `add-background-jobs`, D13.1): `host` и время старта в записи
          // `job`, опознание и завершение сирот при `session/load`.
          processProbe: LocalProcessProbe(),
          platform: Platform.operatingSystem,
          models: catalog,
          secrets: secrets,
          // Источник перезагрузки (D8, D13); `null` — сценарий.
          config: source,
          // Конфигурация папки сессии (change `require-project-folder`, D21,
          // Q18): тот же источник читает слои другой папки тем же загрузчиком,
          // окружением и флагами. В режиме --local-exec сервер проверяет
          // cwd до загрузки слоёв. Со сценарием источника нет.
          projectConfig: agentSide ? source : null,
          // Пути PERM-11 (D8): те же входы, что у загрузки конфига. Сценарий
          // `--llm-script` `$CODELAB_HOME` не читает, поэтому защищает только
          // список §7.6.1.
          agentConfigPaths: agentConfigPaths,
          // Память последней явно выбранной модели (design.md change
          // `optional-default-model`, D8): файл под `$CODELAB_HOME`. Сценарий
          // `--llm-script` детерминирован и от файла пользователя не зависит,
          // поэтому памяти не имеет и `state/` не создаёт.
          lastModel: options.llmScript != null
              ? null
              : FileLastModelStore(
                  codelabHome: options.codelabHome,
                  logger: logger,
                ),
          // Файлы проекта и навыки сессии: один загрузчик на два порта
          // (agent-project-context «Один загрузчик для двух портов»).
          // По WebSocket без --local-exec ни загрузчика, ни hostFiles нет.
          // Сценарий `--llm-script` не трогает
          // `$CODELAB_HOME` и `~/.agents` (`home` и `userHome` — `null`) и
          // читает контекст и навыки проекта (навыки — только доверенного
          // проекта, как везде) и абсолютные `skills.extra_roots` из
          // `--config`: так прогон детерминирован и не зависит от файлов
          // разработчика (D16).
          projectFiles: projectLoader,
          skillFiles: projectLoader,
          // Корни только для чтения навыков вне рабочей папки читает ФС
          // процесса агента (D5, D17, D19).
          hostFiles: agentSide ? localEnv : null,
          // MCP-серверы сессии: процессы stdio запускает `codelab_agent_io`,
          // streamable HTTP — `codelab_agent_mcp` на HTTP-клиенте хоста;
          // закрываются они вместе с сессией (design.md change
          // `add-agent-mcp-client`, D3, D6, D9, D10).
          mcp: McpClientConnector(
            transports: McpTransports(
              stdio: StdioMcpTransportFactory(hostPaths: style),
              http: StreamableHttpTransportFactory(
                client: client,
                clock: clock,
              ),
            ),
            clock: clock,
            // Джиттер задержек повтора MCP-серверов (D11, PKG-6).
            random: Random.secure(),
          ),
        ),
        config: config,
        streamFunction: streamFunction,
        modelsFor: reloadModels,
        // `serve --ws`: ответ `/config check` содержит пути и тексты проблем
        // машины агента, а клиент может быть на другой (R0-3, D12, D13).
        configCommand: stdio,
      );
    } on Object {
      await source?.close();
      rethrow;
    }
    LocalExecutionEnv sessionEnv(String cwd) => LocalExecutionEnv(
      cwd: cwd,
      hostPaths: style,
      hostEnvironment: options.environment,
      logger: logger,
    );

    return AgentHost._(
      core: core,
      baseEnv: localEnv,
      serverConfig: AcpServerConfig(
        agentInfo: const Implementation(
          name: 'codelab-agent',
          title: 'CodeLab Agent',
          version: agentVersion,
        ),
        // Обычный ход отменяется и при разрыве с локальным исполнением.
        detachGrace: Duration.zero,
        hostPaths: style,
        localEnv: localExec ? sessionEnv : null,
        workspaceRoots: localExec ? options.workspaceRoots : null,
        shellThroughClient: false,
        localListing: stdio && !localExec ? sessionEnv : null,
      ),
      logger: logger,
      clock: clock,
      httpClient: client,
      source: source,
    );
  }

  /// Сервер на ядре хоста; у WebSocket — один на все подключения.
  AcpAgentServer createServer() {
    final server = AcpAgentServer(
      core: core,
      config: serverConfig,
      logger: _logger,
      clock: _clock,
    );
    _servers.add(server);
    return server;
  }

  /// Безопасное завершение (§13.10): ходы отменяются и ждутся не дольше
  /// [grace], соединения закрываются, общий HTTP-клиент хоста (провайдер LLM
  /// и streamable HTTP MCP-серверов) освобождается после закрытия сессий.
  ///
  /// Сбой одного шага не отменяет следующие: иначе ошибка сервера оставила бы
  /// без владельца сессии рантайма и процессы их MCP-серверов. Каждый сбой
  /// пишется в `serve.shutdown.failed` (шаг и класс ошибки, без её текста),
  /// о первом [shutdown] сообщает в конце через [HostShutdownException].
  Future<void> shutdown({Duration grace = const Duration(seconds: 5)}) async {
    (HostShutdownException, StackTrace)? failure;
    Future<void> step(String name, FutureOr<void> Function() action) async {
      try {
        await action();
      } on Object catch (error, stack) {
        final errorClass = error.runtimeType.toString();
        _logger.log(
          LogLevel.error,
          'serve.shutdown.failed',
          fields: {'step': name, 'error_class': errorClass},
        );
        failure ??= (
          HostShutdownException(step: name, errorClass: errorClass),
          stack,
        );
      }
    }

    for (final server in _servers) {
      await step('server', () => server.shutdown(grace: grace));
    }
    _servers.clear();
    await step('runtime', core.runtime.dispose);
    // Источник закрывается ПОСЛЕ `runtime.dispose()`: рантайм владеет подпиской
    // на `changes` и отменяет её сам; закрытый раньше источник оборвал бы
    // перезагрузку, идущую во время остановки (D7, D13).
    await step('config_source', () => _source?.close());
    await step('http', _httpClient.close);
    if (failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  }
}

/// Gate сборки: включает `interactiveApproval`, а вопросы задаёт
/// `AcpPermissionGate` соединения каждой сессии (D6 change
/// `add-dart-agent-acp-server`).
final class _ConnectionGate implements PermissionGate {
  const _ConnectionGate();

  @override
  Future<PermissionDecision> request(
    PermissionRequest req,
    CancelToken cancel,
  ) => throw StateError('the ACP server asks through AcpPermissionGate');
}
