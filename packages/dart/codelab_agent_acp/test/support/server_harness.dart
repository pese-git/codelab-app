import 'dart:async';
import 'dart:collection';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' hide SessionId;
import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_agent_acp/codelab_agent_acp.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

/// Модель тестов сервера: провайдер `scripted`, как в фикстурах (§14.7).
final scriptedModel = ModelRef(
  provider: 'scripted',
  id: 'scripted-1',
  api: ProviderApi.openaiChat,
  baseUrl: Uri.parse('http://localhost:8080/v1'),
  contextWindow: 32000,
  maxOutputTokens: 4096,
);

/// Встроенные команды в кадре `available_commands_update` (agent-slash-commands
/// «Встроенные команды MVP», «Список команд сессии»; design.md change
/// `add-agent-builtin-slash-commands`, D2): порядок `compact`, `mode`,
/// `model`, `status`, `usage`, `config`, `mcp`, `rename`, `help`, затем шаблоны. Профиль
/// `agent-serve` включает capability `compaction`; `config` и `mcp` тест
/// вставляет сам между [builtinCommandsBeforeConfig] и [builtinRenameCommand].
const builtinCommandsBeforeConfig = <Map<String, Object?>>[
  {
    'name': 'compact',
    'description': 'Compact the session history',
    'input': {'hint': '[focus]'},
  },
  {
    'name': 'mode',
    'description': 'Switch the session mode',
    'input': {'hint': 'plan | ask | standard | accept-edits | bypass'},
  },
  {
    'name': 'model',
    'description': 'Switch the model',
    'input': {'hint': 'provider/model'},
  },
  {
    'name': 'status',
    'description': 'Show the model, mode, working directory and MCP servers',
  },
  // Сразу после `status` (design.md change `add-usage-ledger`, D5); команда
  // есть всегда, независимо от порта журнала usage.
  {
    'name': 'usage',
    'description': 'Show token usage and cost of the session',
    'input': {'hint': '[rebuild]'},
  },
];

/// Команда-ярлык `rename` стоит после `mcp` и перед `help` (§13.4;
/// design.md change `add-session-management-actions`, D1, D17): объявляется
/// всегда, независимо от `sessionPersistence`.
const builtinRenameCommand = <String, Object?>{
  'name': 'rename',
  'description': 'Set a custom title for this session',
  'input': {'hint': '<title>'},
};

/// Команда `help` — последняя из встроенных (D2).
const builtinHelpCommand = <String, Object?>{
  'name': 'help',
  'description': 'List commands',
};

/// `agentInfo` сервера в тестах (§13.2).
const testAgentInfo = Implementation(
  name: 'codelab-agent',
  title: 'CodeLab Agent',
  version: '0.1.0',
);

/// Сервер на агентском конце `InProcessAcpLink` и клиент на другом.
///
/// Ядро собирается так же, как хост собрал бы его для `agent-serve`:
/// журнал — [JournalStore] (постоянное хранилище для сборки, в памяти для
/// теста), env хоста — [HostEnv], сессии получают env соединения.
final class ServerHarness {
  ServerHarness._(
    this.core,
    this.server,
    this.client,
    this.logger,
    this.store,
    this.clock,
    this.model,
    this.toolsSeen,
  );

  /// [mcp] — коннектор MCP для `AgentCoreServices.mcp` (design.md change
  /// `add-agent-mcp-client`, D11); без него capability `mcp` выключена и
  /// `mcpCapabilities.http` — `false`.
  ///
  /// [projectFiles] — порт файлов проекта для `AgentCoreServices` (design.md
  /// change `add-agent-project-files`, D1); без него сессии без файлов.
  ///
  /// [skillFiles] и [trustedProjects] — порт файлов навыков и доверенные
  /// проекты (design.md change `add-agent-skills`, D1, D16): навыки проекта
  /// читаются только из доверенного.
  ///
  /// [baseEnv] — env хоста вместо памяти: резолвер политики разрешений берёт
  /// из него признак «обычный файл» (`FileSystem.stat`), без которого
  /// исключения E1–E3 для скриптов навыков не действуют (fail closed, D17).
  ///
  /// [hostFiles] — `AgentCoreServices.hostFiles`: без него корни навыков вне
  /// рабочей папки не строятся, и `exec` в каталоге навыка не отличается от
  /// любого другого `cwd` вне корня (design.md `add-agent-skills`, D5, D17).
  ///
  /// [localEnv] — `AcpServerConfig.localEnv`: env сессии от хоста вместо
  /// `fs/*` и `terminal/*` клиента (design.md change
  /// `add-embedded-agent-mode`, D4).
  ///
  /// [configSource] — источник конфигурации для живой перезагрузки (design.md
  /// change `add-config-writer-and-reload`, D8): ядро собирается по его
  /// `initial`, каталог моделей — по `providers` снимка, а `modelsFor`
  /// строит такой же каталог при каждой применённой перезагрузке.
  ///
  /// [lastModel] и [defaultModelSource] — память последней модели и источник
  /// модели по умолчанию (design.md change `optional-default-model`, D5, D6,
  /// D11): без конфига-источника `CoreConfig` собирается из них.
  ///
  /// [projectConfig] и [rootConfig] — порт конфигурации папки сессии и
  /// снимок корня запуска (design.md change `require-project-folder`, D21):
  /// сессия папки, отличной от `rootConfig.projectRoot`, получает свой
  /// каталог моделей от порта. Без [configSource] корень берётся из
  /// [rootConfig].
  ///
  /// [wrapRuntime] — обёртка над рантаймом ядра: тест видит `SessionSpec`,
  /// который сервер передал в `createSession` (проверка `SessionHostPorts`).
  ///
  /// [slow] — агентский конец отдаёт каждый кадр с задержкой: проверка
  /// порядка «уведомления → ответ» на медленном транспорте (ACP-3).
  ///
  /// [usageLedger] — порт файла журнала usage (design.md change
  /// `add-usage-ledger`, D3): без него отчёт журнала — `inMemory`.
  ///
  /// [wrapLogger] — обёртка над логгером ядра и сервера: тест заставляет
  /// запись определённого события бросить исключение (сбой в `after:` ответа).
  /// `ServerHarness.logger` остаётся внутренним `RecordingLogger`.
  ///
  /// [provider] — настоящий адаптер провайдера вместо сценария модели:
  /// тест подаёт `MockClient` и проверяет, что доходит до ACP (design.md
  /// change `log-provider-error-body`, D9, задача 2.4).
  ///
  /// [configure] — подмена `AcpServerConfig` целиком: получает конфигурацию,
  /// собранную из остальных параметров, и возвращает свою. Так тест задаёт
  /// поля, которых харнесс не знает (`shellThroughClient`, `requireLocalShell`;
  /// design.md change `show-embedded-exec-output`, D2, D12), без правки
  /// харнесса под каждое.
  ///
  /// [defaultModel] и [compaction] — модель по умолчанию (например, с ценами
  /// `ModelCost`) и пороги сжатия для `CoreConfig`, когда нет
  /// [configSource] и [rootConfig] (design.md change `add-usage-extension`,
  /// D18 Т8, задача 1.3: стоимость шага и `/compact` без `setup.config`).
  static Future<ServerHarness> start({
    String profile = 'agent-serve',
    Map<HostCapability, CapabilityState> narrow = const {},
    List<Map<String, Object?>> steps = const [],
    ExecutionEnv Function(String cwd)? localListing,
    ExecutionEnv Function(String cwd)? localEnv,
    JournalStore? sessions,
    TurnBudget budget = const TurnBudget(),
    bool slow = false,
    ModelCatalog? models,
    Duration detachGrace = const Duration(seconds: 30),
    HostPaths hostPaths = HostPaths.posix,
    McpConnector Function(Clock clock)? mcp,
    ProjectFilesSource? projectFiles,
    SkillFilesSource? skillFiles,
    ExecutionEnv? baseEnv,
    ExecutionEnv? hostFiles,
    List<String> trustedProjects = const [],
    ConfigSource? configSource,
    ProjectConfigLoader? projectConfig,
    CoreConfig? rootConfig,
    LastModelStore? lastModel,
    DefaultModelSource defaultModelSource = DefaultModelSource.config,
    AgentRuntime Function(AgentRuntime inner)? wrapRuntime,
    ModelRef? defaultModel,
    CompactionOverrides compaction = const CompactionOverrides(),
    UsageLedgerStore? usageLedger,
    Logger Function(RecordingLogger inner)? wrapLogger,
    StreamFunction Function(Clock clock, Logger logger)? provider,
    AcpServerConfig Function(AcpServerConfig base)? configure,
  }) async {
    final clock = FakeClock();
    final recording = RecordingLogger();
    final Logger logger = wrapLogger == null
        ? recording
        : wrapLogger(recording);
    final store = sessions ?? JournalStore();
    final model = ScriptedStreamFunction.fromJson({
      'steps': steps,
    }, clock: clock);
    // Имена инструментов каждого запроса к модели: так тесты MCP видят,
    // что получила модель, не зная точного состава встроенных инструментов.
    final toolsSeen = <List<String>>[];
    final initial = configSource?.initial.config ?? rootConfig;
    ModelCatalog catalogOf(CoreConfig config) =>
        StaticModelCatalog(config.providers, logger: logger);
    final providerStream = provider?.call(clock, logger);
    final core = buildAgentCore(
      profile: HostProfile.of(profile).narrowed({
        if (localListing == null && localEnv == null)
          HostCapability.fileListing: const CapabilityOff(
            'клиент не на этой машине',
          ),
        ...narrow,
      }),
      services: AgentCoreServices(
        baseEnv: baseEnv ?? HostEnv(MemoryExecutionEnv(cwd: '/', clock: clock)),
        gate: const UnusedGate(),
        logger: logger,
        clock: clock,
        ids: SequentialIdGenerator(),
        sessions: store,
        usageLedger: usageLedger,
        models: initial == null ? models : catalogOf(initial),
        config: configSource,
        projectConfig: projectConfig,
        mcp: mcp?.call(clock),
        projectFiles: projectFiles,
        skillFiles: skillFiles,
        hostFiles: hostFiles,
        lastModel: lastModel,
      ),
      config:
          initial ??
          CoreConfig(
            defaultModel: defaultModel ?? scriptedModel,
            compaction: compaction,
            defaultModelSource: defaultModelSource,
            budget: budget,
            trustedProjects: trustedProjects,
          ),
      modelsFor: configSource == null && projectConfig == null
          ? null
          : (config) => (
              stream: (model_, context, {cancel}) =>
                  model.call(model_, context, cancel: cancel),
              catalog: catalogOf(config),
            ),
      streamFunction:
          providerStream ??
          (model_, context, {cancel}) {
            toolsSeen.add([for (final tool in context.tools) tool.name]);
            return model.call(model_, context, cancel: cancel);
          },
    );
    final baseConfig = AcpServerConfig(
      agentInfo: testAgentInfo,
      localListing: localListing,
      localEnv: localEnv,
      detachGrace: detachGrace,
      hostPaths: hostPaths,
    );
    final serverConfig = configure == null ? baseConfig : configure(baseConfig);
    final server = AcpAgentServer(
      core: wrapRuntime == null
          ? core
          : BuiltAgentCore(plan: core.plan, runtime: wrapRuntime(core.runtime)),
      config: serverConfig,
      logger: logger,
      clock: clock,
    );
    final link = InProcessAcpLink();
    unawaited(server.serve(slow ? SlowTransport(link.agent) : link.agent));
    final client = TestClient(link.client);
    await client.start();
    return ServerHarness._(
      core,
      server,
      client,
      recording,
      store,
      clock,
      model,
      toolsSeen,
    );
  }

  final BuiltAgentCore core;
  final AcpAgentServer server;
  final TestClient client;
  final RecordingLogger logger;
  final JournalStore store;
  final FakeClock clock;
  final ScriptedStreamFunction model;

  /// Имена инструментов в каждом запросе к модели, по порядку запросов.
  final List<List<String>> toolsSeen;

  /// Новое соединение к тому же серверу, уже после `initialize`.
  ///
  /// [clientCapabilities] — `clientCapabilities` этого соединения вместо
  /// умолчания (fs и terminal): так тест подключает к открытой сессии клиента
  /// без `terminal` (agent-acp-server «Клиент без terminal», `reattach`).
  Future<TestClient> connect({Object? clientCapabilities}) async {
    final link = InProcessAcpLink();
    unawaited(server.serve(link.agent));
    final other = TestClient(link.client);
    await other.start();
    await other.request(
      'initialize',
      initializeParams(clientCapabilities: clientCapabilities),
    );
    return other;
  }

  /// `initialize` с fs и terminal, как codelab-app.
  Future<JsonRpcResponse> initialize({Object? clientCapabilities}) =>
      client.request(
        'initialize',
        initializeParams(clientCapabilities: clientCapabilities),
      );

  static Map<String, Object?> initializeParams({Object? clientCapabilities}) =>
      {
        'protocolVersion': 1,
        'clientCapabilities':
            clientCapabilities ??
            {
              'fs': {'readTextFile': true, 'writeTextFile': true},
              'terminal': true,
            },
        'clientInfo': {'name': 'codelab-app', 'version': '0.4.0'},
      };

  /// `session/new` в `/work/demo`; возвращает `sessionId`, уведомление
  /// `available_commands_update` после ответа снимается из очереди.
  Future<String> newSession({String cwd = '/work/demo'}) async {
    final response = await client.request('session/new', {
      'cwd': cwd,
      'mcpServers': <Object?>[],
    });
    await client.next();
    return response.resultMap['sessionId']! as String;
  }

  /// `session/prompt` с одним текстовым блоком.
  Future<JsonRpcResponse> prompt(String sessionId, String text) =>
      client.request('session/prompt', {
        'sessionId': sessionId,
        'prompt': [
          {'type': 'text', 'text': text},
        ],
      });

  Future<void> dispose() => server.shutdown(grace: Duration.zero);
}

/// Транспорт, который отправляет каждый кадр после паузы в цикле событий.
final class SlowTransport implements AcpTransport {
  SlowTransport(this._inner);

  final AcpTransport _inner;

  @override
  Stream<JsonRpcMessage> get inbound => _inner.inbound;

  @override
  Stream<AcpTransportEvent> get events => _inner.events;

  @override
  AcpTransportState get state => _inner.state;

  @override
  Future<void> start() => _inner.start();

  @override
  Future<void> send(JsonRpcMessage message) async {
    await Future<void>.delayed(Duration.zero);
    await _inner.send(message);
  }

  @override
  Future<void> close({Duration? timeout}) => _inner.close(timeout: timeout);
}

/// Клиент теста над концом транспорта: запросы с ожиданием ответа по id и
/// очередь остальных входящих кадров.
final class TestClient {
  TestClient(this.transport);

  final AcpTransport transport;

  /// Ответы на запросы агента по методу; запрос без обработчика попадает в
  /// очередь [next], и тест отвечает [respond].
  final handlers = <String, FutureOr<Object?> Function(JsonRpcRequest)>{};

  /// Все кадры агента в порядке прихода, включая ответы.
  final received = <JsonRpcMessage>[];
  final _pending = <JsonRpcId, Completer<JsonRpcResponse>>{};
  final _frames = Queue<JsonRpcMessage>();
  final _waiting = Queue<Completer<JsonRpcMessage>>();
  var _nextId = 100;

  final _closed = Completer<void>();

  /// Агент закрыл соединение: входящий поток завершён.
  Future<void> get closed => _closed.future;

  Future<void> start() async {
    transport.inbound.listen(_onMessage, onDone: _closed.complete);
    await transport.start();
  }

  void _onMessage(JsonRpcMessage message) {
    received.add(message);
    if (message case JsonRpcRequest(
      :final method,
    ) when handlers.containsKey(method)) {
      unawaited(_answer(message, handlers[method]!));
      return;
    }
    if (message case JsonRpcResponse(:final id)) {
      final pending = _pending.remove(id);
      if (pending != null) {
        pending.complete(message);
        return;
      }
    }
    if (_waiting.isNotEmpty) {
      _waiting.removeFirst().complete(message);
    } else {
      _frames.add(message);
    }
  }

  /// Запрос с новым числовым id; ответ — по этому id.
  ///
  /// [timeout] — сколько ждать ответ; замер журнала usage на 40 000 шагов
  /// (`usage_ledger_size_test.dart`) ждёт дольше обычных пяти секунд.
  Future<JsonRpcResponse> request(
    String method, [
    Object? params,
    Duration timeout = const Duration(seconds: 5),
  ]) {
    final id = JsonRpcId.integer(_nextId++);
    return send(
      JsonRpcMessage.request(id: id, method: method, params: params)
          as JsonRpcRequest,
      timeout,
    );
  }

  /// Отправляет запрос как есть и ждёт ответ на его id.
  Future<JsonRpcResponse> send(
    JsonRpcRequest request, [
    Duration timeout = const Duration(seconds: 5),
  ]) async {
    final completer = Completer<JsonRpcResponse>();
    _pending[request.id] = completer;
    await transport.send(request);
    return completer.future.timeout(timeout);
  }

  Future<void> notify(String method, [Object? params]) => transport.send(
    JsonRpcMessage.notification(method: method, params: params),
  );

  Future<void> raw(JsonRpcMessage message) => transport.send(message);

  /// Ответ на запрос агента.
  Future<void> respond(JsonRpcRequest request, Object? result) =>
      transport.send(JsonRpcMessage.response(id: request.id, result: result));

  Future<void> _answer(
    JsonRpcRequest request,
    FutureOr<Object?> Function(JsonRpcRequest) handler,
  ) async {
    JsonRpcMessage response;
    try {
      response = JsonRpcMessage.response(
        id: request.id,
        result: await handler(request),
      );
    } on JsonRpcError catch (error) {
      // Обработчик бросает JsonRpcError, чтобы ответить ошибкой.
      response = JsonRpcMessage.response(id: request.id, error: error);
    }
    await transport.send(response);
  }

  /// Файлы клиента в памяти для `fs/*` (как codelab-app по рабочей папке).
  void serveFiles(MemoryExecutionEnv files) {
    handlers['fs/read_text_file'] = (request) async {
      final params = request.params! as Map<String, Object?>;
      final read = await files.readText(
        params['path']! as String,
        line: params['line'] as int?,
        limit: params['limit'] as int?,
      );
      return switch (read) {
        Ok(:final value) => {'content': value},
        Err(:final error) => throw JsonRpcError(
          code: error.code == FileErrorCode.notFound ? -32002 : -32603,
          message: '${error.code.name}: ${error.path}',
        ),
      };
    };
    handlers['fs/write_text_file'] = (request) async {
      final params = request.params! as Map<String, Object?>;
      await files.writeText(
        params['path']! as String,
        params['content']! as String,
      );
      return <String, Object?>{};
    };
  }

  /// Уведомления `session/update` из [frames] — их `update`.
  static List<Map<String, Object?>> updates(
    Iterable<JsonRpcMessage> frames,
  ) => [
    for (final frame in frames)
      if (frame case JsonRpcNotification(
        method: 'session/update',
        :final params,
      ))
        (params! as Map<String, Object?>)['update']! as Map<String, Object?>,
  ];

  /// Следующий кадр агента, кроме ответов на запросы этого клиента.
  Future<JsonRpcMessage> next() {
    if (_frames.isNotEmpty) {
      return Future.value(_frames.removeFirst());
    }
    final completer = Completer<JsonRpcMessage>();
    _waiting.add(completer);
    return completer.future.timeout(const Duration(seconds: 5));
  }

  /// Кадры, пришедшие к этому моменту, без ожидания.
  Future<List<JsonRpcMessage>> drain() async {
    await pumpEventQueue();
    final all = [..._frames];
    _frames.clear();
    return all;
  }
}

/// `SessionStore` с журналом в памяти, который сборка считает постоянным:
/// так тест проверяет `agent-serve` с включённой `sessionPersistence`.
final class JournalStore implements SessionStore {
  final inner = MemorySessionStore();

  /// Готовые снимки журналов: `open` отдаёт их без `append` по одной записи.
  /// Нужны замеру `usage_ledger_size_test.dart`: 80 000 записей через
  /// `MemorySessionStore.append` (копия списка на запись) строились бы
  /// минутами, а замеряется не запись журнала, а ответ по нему.
  final prebuilt = <SessionId, SessionSnapshot>{};

  /// Сбой хранилища: пока задан, `append` бросает его. Так тест проверяет
  /// отказ записи как `-32603` без текста исключения в ответе
  /// (`session_actions_test.dart`; design.md change
  /// `add-session-management-actions`, D5 «Коды ошибок»).
  Object? appendFailure;

  /// Ошибка чтения заголовка перед изменением сессии по идентификатору.
  Object? openFailure;

  /// Сбой удаления: пока задан, `delete` бросает его (отказ хранилища в
  /// `_codelab/session/delete` — `-32603`).
  Object? deleteFailure;

  /// Сессии, чьё закрытие бросает: одна незакрывшаяся сессия не должна
  /// прервать остановку сервера (`shutdown_test.dart`).
  final failCloseOf = <SessionId>{};

  /// Успешно закрытые журналы в порядке закрытия.
  final closed = <SessionId>[];

  /// Ворота записи: пока задан, `append` ждёт его завершения. Так тест
  /// держит ход начавшимся (`turnActive`), а его запись `user` — ещё не в
  /// журнале (`usage_ledger_request_test.dart`, `running`).
  Completer<void>? appendGate;

  /// Выборочные ворота: пока заданы, `append` записи, для которой
  /// [holdWhen] истинно, ждёт [releaseHeld]; [heldReached] завершается, когда
  /// запись дошла до ворот. Так тест ставит «команда уже оплатила вызов, а
  /// запись учёта ещё идёт» без пауз (гонки отмены, change
  /// `fix-discarded-compaction-usage`, Q9).
  bool Function(SessionRecord record)? holdWhen;
  final _heldGate = Completer<void>();
  final _heldReached = Completer<void>();

  Future<void> get heldReached => _heldReached.future;

  void releaseHeld() => _heldGate.complete();

  @override
  Future<void> create(SessionHeader header) => inner.create(header);

  @override
  Future<String> createChild(SessionHeader header) => inner.createChild(header);

  @override
  Future<SessionSnapshot> openChild(
    String journal, {
    required SessionId rootSessionId,
  }) => inner.openChild(journal, rootSessionId: rootSessionId);

  /// Ворота чтения журнала потомка при реплее дерева: каждый вызов ждёт
  /// своего завершения, ошибка в воротах — сбой `session/load` посреди
  /// загрузки (`detach_test.dart`).
  final childReadGates = Queue<Completer<void>>();

  @override
  Future<SessionSnapshot> openChildReadOnly(
    String journal, {
    required SessionId rootSessionId,
  }) async {
    if (childReadGates.isNotEmpty) {
      await childReadGates.removeFirst().future;
    }
    return inner.openChildReadOnly(journal, rootSessionId: rootSessionId);
  }

  @override
  Future<void> append(
    SessionId id,
    SessionRecord record, {
    bool durable = false,
  }) async {
    if (appendFailure case final failure?) {
      throw failure;
    }
    if (appendGate case final gate?) {
      await gate.future;
    }
    if (holdWhen?.call(record) ?? false) {
      if (!_heldReached.isCompleted) {
        _heldReached.complete();
      }
      await _heldGate.future;
    }
    await inner.append(id, record, durable: durable);
  }

  @override
  Future<void> flush(SessionId id) => inner.flush(id);

  @override
  Future<SessionHeader> readHeader(SessionId id) async {
    if (openFailure case final failure?) throw failure;
    return prebuilt[id]?.header ?? await inner.readHeader(id);
  }

  @override
  Future<SessionSnapshot> open(SessionId id) async {
    if (openFailure case final failure?) throw failure;
    return prebuilt[id] ?? await inner.open(id);
  }

  @override
  Future<SessionPage> list({String? cwd, String? cursor, int pageSize = 50}) =>
      inner.list(cwd: cwd, cursor: cursor, pageSize: pageSize);

  @override
  Future<void> close(SessionId id) async {
    if (failCloseOf.contains(id)) {
      throw StateError('close failed');
    }
    await inner.close(id);
    closed.add(id);
  }

  @override
  Future<void> delete(SessionId id) async {
    if (deleteFailure case final failure?) {
      throw failure;
    }
    await inner.delete(id);
  }
}

/// Env хоста для сборки: сессии сервера его не используют — они получают env
/// соединения (design.md, D5), но сборка проверяет, что `shellExec` и
/// `fileListing` есть у хоста.
final class HostEnv implements ExecutionEnv, DirectoryListing {
  HostEnv(this._inner);

  final MemoryExecutionEnv _inner;

  @override
  String get cwd => _inner.cwd;

  @override
  Future<Result<String, FileError>> readText(
    String path, {
    int? line,
    int? limit,
  }) => _inner.readText(path, line: line, limit: limit);

  @override
  Future<Result<void, FileError>> writeText(String path, String content) =>
      _inner.writeText(path, content);

  @override
  Future<Result<FileStat, FileError>> stat(String path) => _inner.stat(path);

  @override
  Future<Result<List<FileStat>, FileError>> listDir(String path) =>
      _inner.listDir(path);

  @override
  Future<Result<ExecResult, ExecError>> exec(
    String command,
    ExecOptions options,
  ) => _inner.exec(command, options);
}

/// Gate хоста для сборки: сессии сервера спрашивают через
/// `AcpPermissionGate` соединения.
final class UnusedGate implements PermissionGate {
  const UnusedGate();

  @override
  Future<PermissionDecision> request(
    PermissionRequest req,
    CancelToken cancel,
  ) => throw StateError('the server must use AcpPermissionGate');
}

/// Тело ответа или ошибка JSON-RPC — для коротких проверок.
extension ResponseParts on JsonRpcResponse {
  Map<String, Object?> get resultMap => result! as Map<String, Object?>;

  int? get errorCode => error?.code;
}

/// Коннектор MCP для тестов: записывает запросы ядра и ничего не подключает
/// (design.md change `add-agent-mcp-client`, D11).
///
/// Для чего: проверить отображение `acp.McpServer` в `McpServerConfig` и
/// вызовы `replaceServers`, не поднимая клиент MCP.
final class SpyMcpConnector implements McpConnector {
  SpyMcpConnector({this.transports = const {'stdio', 'http'}});

  /// Если задан, `replaceServers` ждёт его завершения (медленное
  /// подключение серверов).
  Completer<void>? replaceGate;

  @override
  final Set<String> transports;

  /// Запросы `connect` в порядке прихода.
  final requests = <McpConnectRequest>[];

  /// Серверы сессий, уже закрытых или заменённых, — для проверки порядка.
  final sessions = <SpyMcpSession>[];

  @override
  Future<McpSessionTools> connect(McpConnectRequest request) async {
    requests.add(request);
    final session = SpyMcpSession(this);
    sessions.add(session);
    return session;
  }
}

/// Подключённые серверы одной сессии для [SpyMcpConnector].
final class SpyMcpSession implements McpSessionTools {
  SpyMcpSession(this._owner);

  final SpyMcpConnector _owner;

  /// Аргументы каждого вызова `replaceServers`.
  final replaced = <List<McpServerConfig>>[];
  var closed = false;

  @override
  List<AgentTool> get tools => const [];

  @override
  List<McpServerSummary> get servers => const [];

  /// Поток состояний (D12): этим тестам события не нужны, поток пуст.
  @override
  Stream<List<McpServerSummary>> get changes => const Stream.empty();

  @override
  McpToolsUpdate? takeUpdate() => null;

  @override
  Future<void> replaceServers(List<McpServerConfig> servers) async {
    replaced.add(servers);
    if (_owner.replaceGate case final gate?) {
      await gate.future;
    }
  }

  /// Имена из вызовов `reconnect` и `(имя, enabled)` из `setEnabled` (D11).
  final reconnected = <String>[];
  final enabledCalls = <(String, bool)>[];

  @override
  Future<void> reconnect(String name) async => reconnected.add(name);

  @override
  Future<void> setEnabled(String name, bool enabled) async =>
      enabledCalls.add((name, enabled));

  @override
  Future<void> close() async {
    closed = true;
  }
}
