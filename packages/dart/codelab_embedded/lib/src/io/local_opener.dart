import 'dart:io';
import 'dart:math';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:codelab_agent_mcp/codelab_agent_mcp.dart';
import 'package:http/http.dart' as web;

import '../create_embedded_agent.dart';
import '../embedded_agent.dart';
import '../embedded_agent_config.dart';

/// Открыватель встроенного агента для настольных хостов: загрузка
/// конфигурации, секреты, журнал, файлы проекта и MCP (design.md change
/// `add-embedded-agent-mode`, D2, D5; `agent-core-architecture` §10.1).
///
/// Почему одна функция: оба клиента (CLI и desktop) всегда вызывают загрузку
/// конфигурации и сборку служб подряд, а `secrets.backend` и `sessions.dir`
/// известны только из загруженного конфига. Своего загрузчика, хранилища
/// секретов и формата журнала у пакета нет: всё переиспользует
/// `codelab_agent_io`, как бинарь `codelab-agent` (D1, в).
///
/// Для чего: на каждый вызов [EmbeddedAgentOpener] —
/// `ConfigLoader().load` → `openHostSecrets` → `createEmbeddedAgent`. Сетевой
/// клиент и прочие ресурсы создаются только после успешной загрузки
/// конфигурации: невалидный конфиг не оставляет ни сокетов, ни процессов (D5).
///
/// Как использовать: [environment] — `Platform.environment` процесса
/// (`CODELAB_HOME`, `CODELAB_SECRET_*`, `CODELAB_CONFIG`); тест передаёт
/// временный. [debugSecrets] включает `secrets.lookup` (`--debug-secrets`;
/// `CODELAB_DEBUG_SECRETS=1` читается здесь же). [debugLlmErrors] включает
/// режим диагностики ошибок провайдера (`--debug-llm-errors` клиента;
/// `CODELAB_DEBUG_LLM_ERRORS=1` читается здесь же): вслед за
/// `llm.provider_error` пишется `llm.provider_error.body` с замаскированным
/// телом, а при открытии — одна запись `llm.provider_error.body_enabled`
/// (design.md change `log-provider-error-body`, D3, D11). [httpClient] — шов тестов
/// (`MockClient`): переданный клиент агент не закрывает, созданный
/// самостоятельно — закрывает в `dispose` (D6). [clock] — шов детерминизма
/// (PKG-6): часы сессий, MCP и таймеров источника конфигурации; тест
/// передаёт `FakeClock` и по `pendingTimers` проверяет, что `dispose` не
/// оставил таймеров (change `add-config-writer-and-reload`, D13). Невалидный
/// конфиг, `~user` в `CODELAB_HOME` и недоступное хранилище секретов дают
/// [EmbeddedAgentConfigException]; профиль вне `embedded-*` —
/// `HostWiringException`. `EmbeddedAgent.secretsInConfig` — `true`, если среди
/// предупреждений загрузки есть `config.secret.in_file` (D8 change
/// `add-config-literal-secrets-and-migrate`); старт такие предупреждения не
/// блокируют. Папка запуска ([cwd] открывателя) задаёт процесс: секреты,
/// журнал, HTTP, наблюдатель за конфигом и снимок корня. Сессия другой папки
/// получает конфигурацию своей папки через `FileConfigSource` как
/// `ProjectConfigLoader` (провайдеры, разрешения, бюджет, MCP-серверы
/// конфигурации; design.md change `require-project-folder`, D21). Нет ключа
/// провайдера — не ошибка открытия: первый ход завершается ошибкой
/// провайдера с именем секрета (D13, п. 2).
///
/// Путь хоста (design.md change `unify-host-paths`, D6, D7): открыватель берёт
/// `localHostPaths` один раз и передаёт тот же экземпляр в
/// `EmbeddedAgentConfig.hostPaths` (сервер ACP), базовое окружение, фабрику
/// `localEnv` и PERM-11, чтобы сервер и окружение не разошлись в стиле. Папка
/// запуска [cwd], которую хост не переводит в путь ядра (UNC, недопустимый
/// сегмент), — `EmbeddedAgentConfigException` с источником `cwd` до загрузки
/// конфигурации; путь в текст не попадает. [hostPaths] — шов теста ветки
/// Windows на Linux (`HostPaths.windows`); рабочий код его не задаёт.
/// [execThroughClient] (change `show-embedded-exec-output`, D3, D8): composition
/// root клиента задаёт `true`, когда клиентская половина (раннер терминалов
/// моста, `hostProcessLauncher`) проведена; по умолчанию команды локальные.
/// [onAssembled] — шов теста: получает конфигурацию и службы, переданные
/// сборке агента, чтобы проверить, что стиль один (`identical`); рабочий код
/// его не задаёт.
EmbeddedAgentOpener localEmbeddedAgentOpener({
  required Map<String, String> environment,
  required Logger logger,
  bool debugSecrets = false,
  bool debugLlmErrors = false,
  web.Client? httpClient,
  Clock clock = const SystemClock(),
  HostPaths? hostPaths,
  bool execThroughClient = false,
  void Function(EmbeddedAgentConfig config, EmbeddedHostServices services)?
  onAssembled,
}) => ({required String cwd, required String hostProfile}) async {
  // Чужой профиль отвергается до загрузки конфига, чтения секретов и
  // создания HTTP-клиента.
  checkEmbeddedProfile(hostProfile);
  final home = _homeOf(environment);
  final style = hostPaths ?? localHostPaths;
  // Папка запуска проверяется до `ConfigLoader().load`: загрузчик и окружение
  // принимают только путь, который переводится в путь ядра (D6 «Рабочий
  // каталог хоста»).
  if (workingDirectoryProblem(cwd, style) case final problem?) {
    throw EmbeddedAgentConfigException([
      _usageIssue('cwd', problem),
    ], home: home);
  }
  final ConfigLoadResult loaded;
  try {
    loaded = ConfigLoader(
      hostPaths: style,
    ).load(cwd: cwd, environment: environment);
  } on ConfigUsageException catch (error) {
    throw EmbeddedAgentConfigException([
      _usageIssue(error.source, error.message),
    ], home: home);
  }
  // Предупреждения пишутся и при невалидном конфиге, до исключения: так же
  // делает бинарь в `_reportInvalidConfig`, и опечатка в `CODELAB_*` видна
  // рядом с проблемами.
  logConfigWarnings(logger, loaded);
  if (loaded.issues.isNotEmpty) {
    throw EmbeddedAgentConfigException(loaded.issues, home: home);
  }
  final config = loaded.config!;
  final settings = loaded.host!;
  // PERM-11 (D8): что агент перечитывает на лету, модель не правит без
  // человека; те же входы, что у загрузки конфига. Считается до создания
  // ресурсов (секреты, журналы, HTTP, источник конфигурации): непредставимый
  // путь защиты (UNC, недопустимый сегмент) — ошибка конфигурации открытия, а
  // не сырое `ConfigUsageException`, и закрывать к этому моменту нечего (D6
  // «Ошибка пути PERM-11 у хоста»). Текст пути не содержит.
  final AgentConfigPaths agentConfigPaths;
  try {
    agentConfigPaths = agentConfigPathsFor(
      cwd: cwd,
      environment: environment,
      // Абсолютные `skills.extra_roots` корня запуска — пути хоста PERM-11
      // (D19).
      skillExtraRoots: config.skills.extraRoots,
      hostPaths: style,
    );
  } on ConfigUsageException catch (error) {
    throw EmbeddedAgentConfigException([
      _usageIssue(error.source, error.message),
    ], home: home);
  }
  final logLlmErrorBodies =
      debugLlmErrors || environment['CODELAB_DEBUG_LLM_ERRORS'] == '1';
  if (logLlmErrorBodies) {
    // Переменная легко остаётся в профиле оболочки: одна запись при открытии
    // сообщает, что лог содержит тела ответов провайдера (D3). Полей нет.
    logger.log(LogLevel.warning, 'llm.provider_error.body_enabled');
  }

  // Один резолвер на агента: им пользуются и функция модели, и ядро
  // (MCP-серверы конфигурации); `selectionReason` не передаётся (D15
  // change `add-agent-secret-store`).
  final SecretResolver secrets;
  try {
    secrets = openHostSecrets(
      codelabHome: home,
      environment: environment,
      backend: settings.secretsBackend,
      debug: debugSecrets || environment['CODELAB_DEBUG_SECRETS'] == '1',
      logger: logger,
      testStorePath: testSecretStorePath(environment),
    );
  } on SecretStoreUnavailableException catch (error) {
    throw EmbeddedAgentConfigException([
      _usageIssue('secrets.backend', error.reason),
    ], home: home);
  }

  // Журналы сессий; тот же объект даёт путь файла `usage.json` (change
  // `add-usage-ledger`, D3, D13).
  final journals = openHostSessions(
    codelabHome: home,
    settings: settings,
    clock: clock,
    logger: logger,
  );
  // Ресурсы — только после успешной загрузки конфига и выбора хранилища.
  final owned = httpClient == null;
  final http = httpClient ?? web.Client();
  // Логгер хоста — для `exec.tree_walk_failed` (D13.9, меры 3 и 6).
  final env = LocalExecutionEnv(
    cwd: cwd,
    hostPaths: style,
    hostEnvironment: environment,
    logger: logger,
  );
  final loader = ProjectFilesLoader(
    home: home,
    userHome: userHomeOf(environment),
    local: env,
    hostPaths: style,
  );
  // Источник перезагрузки (D7, D13): параметры загрузки те же, что у
  // `ConfigLoader().load` выше, а наблюдатель стартует в конструкторе, поэтому
  // создаётся сразу после стартовой загрузки и внутри `try`: любой срыв
  // открытия дальше закрывает его до проброса ошибки.
  FileConfigSource? source;
  try {
    source = FileConfigSource(
      initial: loaded,
      cwd: cwd,
      environment: environment,
      clock: clock,
      logger: logger,
      // Тот же стиль, что у остального хоста: `loadForProject` переводит путь
      // ядра в форму хоста (D6, задача 3.4).
      hostPaths: style,
    );
    final watching = source;
    final agentConfig = EmbeddedAgentConfig(
      hostProfile: hostProfile,
      core: config,
      host: settings,
      hostPaths: style,
      execThroughClient: execThroughClient,
    );
    final services = EmbeddedHostServices(
      baseEnv: env,
      localEnv: (sessionCwd) => LocalExecutionEnv(
        cwd: sessionCwd,
        hostPaths: style,
        hostEnvironment: environment,
        logger: logger,
      ),
      sessions: journals,
      usageLedger: JsonlUsageLedgerStore(journals),
      // Восстановление фоновых задач после сбоя (D13.1).
      processProbe: LocalProcessProbe(),
      logProviderErrorBodies: logLlmErrorBodies,
      secrets: secrets,
      http: http,
      closeHttpOnDispose: owned,
      logger: logger,
      clock: clock,
      ids: RandomIdGenerator(Random.secure()),
      random: Random.secure(),
      platform: Platform.operatingSystem,
      // Процессы stdio запускает `codelab_agent_io`, streamable HTTP —
      // `codelab_agent_mcp` на HTTP-клиенте хоста; закрываются вместе
      // с сессией (change `add-agent-mcp-client`, D3, D6, D9).
      mcp: McpClientConnector(
        transports: McpTransports(
          // Одно окружение для `exec` и MCP-процессов: источник — аргумент
          // открывателя, а не скрытый `Platform.environment`.
          stdio: StdioMcpTransportFactory(
            hostEnvironment: environment,
            hostPaths: style,
          ),
          http: StreamableHttpTransportFactory(client: http, clock: clock),
        ),
        clock: clock,
        // Джиттер задержек повтора MCP-серверов (D11, PKG-6).
        random: Random.secure(),
      ),
      // Один загрузчик на два порта: файлы проекта и навыки; пользовательский
      // уровень — `$CODELAB_HOME` и `userHomeOf(environment)` (change
      // `add-agent-skills`, D3, D19).
      projectFiles: loader,
      skillFiles: loader,
      // Корни навыков вне рабочей папки читает ФС процесса клиента (D5, D19).
      hostFiles: env,
      // Память последней явно выбранной модели над тем же `$CODELAB_HOME`,
      // что у бинаря `codelab-agent`: один пользователь и один конфиг, выбор
      // модели в CLI виден app со следующей сессии (design.md change
      // `optional-default-model`, D8). Сценарный открыватель памяти не имеет.
      lastModel: FileLastModelStore(codelabHome: home, logger: logger),
      // PERM-11 (D8): что агент перечитывает на лету, модель не правит без
      // человека; те же входы, что у загрузки конфига выше.
      agentConfigPaths: agentConfigPaths,
      configSource: source,
      // Тот же объект даёт конфигурацию папок других сессий (D21, Q18):
      // слои, окружение, флаги и доверие те же, что у стартовой загрузки.
      projectConfig: source,
      closeConfigSource: watching.close,
    );
    onAssembled?.call(agentConfig, services);
    return await createEmbeddedAgent(
      // Признак для кнопки «Перенести секреты» (D8): только факт наличия
      // предупреждения, без путей ключей и значений; не пересчитывается.
      secretsInConfig: loaded.warnings.any((w) => w.event == secretInFileEvent),
      config: agentConfig,
      services: services,
    );
  } catch (_) {
    // Ошибка до готовности агента (неверный профиль, сбой сборки): агента
    // у вызывающего не будет, поэтому созданный здесь клиент закрывается.
    // `close` у клиентов идемпотентен, повторное закрытие внутри сборки
    // безвредно. Источник закрывается после освобождения ядра (если оно
    // было собрано) и до проброса ошибки: утечки наблюдателя нет (D13).
    await source?.close();
    if (owned) {
      http.close();
    }
    rethrow;
  }
};

/// `$CODELAB_HOME` с раскрытием `~`; недопустимое значение — проблема
/// конфигурации с текстом загрузчика (D5).
String _homeOf(Map<String, String> environment) {
  try {
    return codelabHomeOf(environment);
  } on ConfigUsageException catch (error) {
    throw EmbeddedAgentConfigException(
      [_usageIssue(error.source, error.message)],
      // Раскрыть каталог нельзя: подсказка называет его как задан.
      home: environment['CODELAB_HOME'] ?? '~/.codelab',
    );
  }
}

/// Проблема использования (не файл конфигурации) в форме `ConfigIssue`.
ConfigIssue _usageIssue(String? source, String message) => ConfigIssue(
  kind: ConfigIssueKind.value,
  key: '',
  source: source ?? 'config',
  message: message,
);
