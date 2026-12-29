import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:codelab_agent_acp/codelab_agent_acp.dart' show WorkspaceRoot;
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart'
    show
        ConfigUsageException,
        ProviderPreconfigFlags,
        before1Note,
        checkConfigFileName,
        codelabHomeOf,
        localHostPaths,
        maxConfigBytes;

import 'config_cli.dart';
import 'mcp_cli.dart';
import 'provider_cli.dart';
import 'secret_cli.dart';

/// Транспорт команды `serve`.
enum ServeTransport { stdio, ws }

/// Провайдер из флага `--provider` (документ ядра §15.6).
enum ProviderKind {
  openaiCompatible('openai-compatible'),
  anthropic('anthropic');

  const ProviderKind(this.flag);

  /// Значение флага.
  final String flag;
}

/// Ошибка использования: неверные флаги или переменные окружения.
///
/// Почему отдельный тип: такой запуск не стартует сервер и завершается кодом
/// `64` с текстом в stderr (документ ядра §13.10), а не трассой исключения.
/// Текст никогда не содержит значения ключа провайдера.
final class UsageError implements Exception {
  const UsageError(this.message);

  final String message;

  @override
  String toString() => 'UsageError: $message';
}

/// Опции запуска `codelab-agent serve` после разбора флагов.
///
/// Почему: флаги и переменные этапа 4 больше не «весь конфиг» бинаря. С
/// этапа 8 (change `add-agent-configuration`, D4) конфигурацию собирает
/// `ConfigLoader` из файлов, переменных `CODELAB_*` и флагов, а здесь
/// остаётся то, что относится к запуску: транспорт, адрес WebSocket, путь
/// `--config`, сценарий `--llm-script` и слой флагов [flags].
///
/// Для чего: вход загрузки конфига (`loadServeConfig`) и сборки хоста
/// (`AgentHost.build`). Провайдер, адрес, режим, лимит шагов и ключ в полях
/// не хранятся: они целиком в слое [flags] (ключ — в [environment], слой
/// называет только переменную), а настройки ядру и хосту даёт результат
/// загрузки конфига. [logLevel], [logFile] и [models] нужны, пока конфиг не
/// загружен (лог при невалидном конфиге, модели сценария).
///
/// Как использовать: `parseServeArgs(args, environment: Platform.environment)`;
/// ошибка — [UsageError]. [environment] — все переменные процесса; в
/// [toString] их значений нет.
final class ServeOptions {
  const ServeOptions._({
    required this.transport,
    required this.workspaceRoots,
    required this.host,
    required this.port,
    required this.tokenEnv,
    required this.models,
    required this.llmScript,
    required this.sessionsDir,
    required this.logLevel,
    required this.logFile,
    required this.codelabHome,
    required this.configPath,
    required this.debugSecrets,
    required this.debugLlmErrors,
    required this.flags,
    required this.preconfig,
    required this.environment,
  });

  final ServeTransport transport;

  /// Корни оператора в формате ядра. Пусто только без `--local-exec` (D2).
  final List<WorkspaceRoot> workspaceRoots;

  /// Локальное исполнение невозможно без явно заданных корней.
  bool get localExec => workspaceRoots.isNotEmpty;

  /// Адрес и порт `--ws`; по умолчанию `127.0.0.1:8765`.
  final String host;
  final int port;

  /// Имя переменной с токеном WebSocket.
  final String tokenEnv;

  /// Модели каталога: `cli/<id>` у провайдера, `scripted/<id>` у сценария;
  /// первая — модель по умолчанию. Пусто только у сценария: тогда модель —
  /// из `llm.model` файла.
  final List<ModelId> models;

  /// Путь к сценарию модели (только тесты, в справке скрыт).
  final String? llmScript;

  /// Корень журнала сессий сценария из `--sessions-dir` (только тесты, в
  /// справке скрыт). Почему отдельный флаг: со сценарием `$CODELAB_HOME` не
  /// трогается, а e2e клиентов нужны сессии, пережившие перезапуск процесса
  /// (D1 change `add-llm-script-session-store`). `null` — сессии в памяти.
  final String? sessionsDir;

  final LogLevel logLevel;

  /// Файл лога из `--log-file` или `CODELAB_LOG_FILE`; `null` — только stderr.
  final String? logFile;

  /// Корень состояния (`CODELAB_HOME`, по умолчанию `~/.codelab`).
  final String codelabHome;

  /// `--config <path>`: дополнительный файл конфигурации (слой 5); `null` —
  /// флага нет (тогда действует `CODELAB_CONFIG`).
  final String? configPath;

  /// Режим отладки секретов: `--debug-secrets` или `CODELAB_DEBUG_SECRETS=1`
  /// (design.md change `add-agent-secret-store`, D11). Включает событие
  /// `secrets.lookup` у `SecretResolver`; уровень лога не меняет. Другие
  /// значения переменной — как не заданная.
  final bool debugSecrets;

  /// Режим диагностики ошибок провайдера: `--debug-llm-errors` или
  /// `CODELAB_DEBUG_LLM_ERRORS=1` (design.md change `log-provider-error-body`,
  /// D3). Включает `CoreLlmServices.logProviderErrorBodies`: вслед за
  /// `llm.provider_error` пишется `llm.provider_error.body` с телом ответа
  /// после маскирования. Уровень лога режим не меняет; другие значения
  /// переменной — как не заданная.
  final bool debugLlmErrors;

  /// Слой флагов для `ConfigLoader`: провайдер `cli`, модель, режим, лимит
  /// шагов и логи из флагов (§15.6). Секретов в нём нет: ключ провайдера
  /// назван переменной `api_key_env`.
  final ConfigTree flags;

  /// Предконфигурация провайдера из `--provider-type` и `--provider-config`
  /// (`null` — флагов нет). Хранит текст JSON, который может содержать
  /// заголовки с токеном, поэтому в [toString] его нет (CFG-12). Загрузчик
  /// строит из неё слой флагов перед слоем [flags] и не читает переменные
  /// `CODELAB_PROVIDER_*` (design.md change `add-config-writer-and-reload`,
  /// D3).
  final ProviderPreconfigFlags? preconfig;

  /// Переменные процесса: из них загрузчик берёт `CODELAB_HOME`,
  /// `CODELAB_CONFIG`, слой окружения и значения `${ENV}`. Содержат секреты,
  /// поэтому в [toString] не попадают.
  final Map<String, String> environment;

  @override
  String toString() =>
      'ServeOptions(transport: ${transport.name}, '
      'models: ${models.map((m) => m.value).join(',')}, '
      'logLevel: ${logLevel.name}, logFile: $logFile, '
      'config: $configPath)';
}

const _cli = 'cli';
const _scripted = 'scripted';

final ArgParser _serveParser = ArgParser()
  ..addFlag(
    'stdio',
    negatable: false,
    help: 'Serve one client over stdin/stdout.',
  )
  ..addFlag('ws', negatable: false, help: 'Serve clients over WebSocket.')
  ..addFlag(
    'local-exec',
    negatable: false,
    help:
        'Run commands and file operations on this machine. Requires '
        '--workspace-root. WebSocket requires loopback and a token of at '
        'least 32 UTF-8 bytes.',
  )
  ..addMultiOption(
    'workspace-root',
    splitCommas: false,
    valueHelp: 'dir',
    help:
        'Allowed session directory tree for --local-exec (repeatable). '
        'Does not sandbox commands.',
  )
  ..addOption('host', defaultsTo: '127.0.0.1', help: 'WebSocket address.')
  ..addOption('port', defaultsTo: '8765', help: 'WebSocket port.')
  ..addOption(
    'token-env',
    defaultsTo: 'CODELAB_AGENT_TOKEN',
    help: 'Variable with the Bearer token for WebSocket clients.',
  )
  ..addOption(
    'provider',
    allowed: [for (final kind in ProviderKind.values) kind.flag],
    help: 'LLM provider; the key comes from CODELAB_API_KEY.',
  )
  ..addOption(
    'base-url',
    help: 'Provider endpoint (required for openai-compatible).',
  )
  ..addMultiOption(
    'model',
    splitCommas: false,
    help:
        'Model id; repeat for more models, the first is the default '
        '(CODELAB_MODEL). Without --provider: <provider>/<model> from the '
        'config.',
  )
  ..addOption(
    'provider-type',
    help:
        'Provider kind of the preconfiguration; use together with '
        '--provider-config (CODELAB_PROVIDER_TYPE). Not with --provider.',
  )
  ..addOption(
    'provider-config',
    help:
        'Provider JSON (id, base_url, model, context_window, …) or @path to '
        'a file with it (CODELAB_PROVIDER_CONFIG). Prefer @path: JSON in '
        'argv is visible to other users via ps.',
  )
  ..addOption(
    'permission-mode',
    help:
        'plan, ask, standard, accept-edits, bypass or autopilot '
        '(CODELAB_PERMISSION_MODE).',
  )
  ..addOption(
    'log-level',
    help: 'trace, debug, info, warning or error, any case (CODELAB_LOG_LEVEL).',
  )
  ..addOption('log-file', help: 'JSON Lines log file (CODELAB_LOG_FILE).')
  ..addOption(
    'config',
    help: 'Extra config.yaml, above config.local.yaml (CODELAB_CONFIG).',
  )
  ..addFlag(
    'debug-secrets',
    negatable: false,
    help:
        'Log secrets.lookup (name, source, found) for every secret lookup; '
        'never the value (CODELAB_DEBUG_SECRETS=1).',
  )
  ..addFlag(
    'debug-llm-errors',
    negatable: false,
    help:
        'Log the masked body of a provider error response as '
        'llm.provider_error.body; the body may include fragments of the '
        'request (CODELAB_DEBUG_LLM_ERRORS=1).',
  )
  ..addOption(
    'max-steps',
    help: 'Model steps per turn, a positive integer (CODELAB_MAX_STEPS).',
  )
  // Только тесты: сценарий модели вместо провайдера (§15.6, §14.7).
  ..addOption('llm-script', hide: true)
  // Только тесты: журнал сессий сценария на диске (D1 change
  // `add-llm-script-session-store`).
  ..addOption('sessions-dir', hide: true);

final ArgParser _parser = ArgParser()
  ..addCommand('serve', _serveParser)
  ..addCommand('config', configParser)
  ..addCommand('provider', providerParser)
  ..addCommand('mcp', mcpParser)
  ..addCommand('secret', secretParser);

/// Разбирает верхний уровень командной строки: `serve`, `config`,
/// `provider`, `mcp` или `secret`.
///
/// Почему отдельная функция: `run.dart` выбирает команду по результату, а
/// каждая команда сама проверяет свои аргументы. Ошибка разбора — [UsageError].
ArgResults parseCommandLine(List<String> args) {
  try {
    return _parser.parse(args);
  } on ArgParserException catch (error) {
    throw UsageError(error.message);
  }
}

/// Текст справки `codelab-agent`; `--llm-script` и `--sessions-dir` в нём
/// нет.
String serveUsage() =>
    'Usage: codelab-agent serve (--stdio | --ws) [options]\n'
    '       codelab-agent config check|path|get|set|unset ...\n'
    '       codelab-agent provider add|list|remove ...\n'
    '       codelab-agent mcp add|list|remove ...\n'
    '       codelab-agent secret set|delete|list|migrate\n\n'
    '$before1Note\n\n'
    '${_serveParser.usage}';

/// Разбирает [args] и [environment] по правилам §15.6: флаг сильнее
/// переменной, `--model` повторяется, `--stdio` и `--ws`, `--provider` и
/// `--llm-script` взаимоисключающие, `--sessions-dir` — только со сценарием.
/// Ошибка — [UsageError].
ServeOptions parseServeArgs(
  List<String> args, {
  required Map<String, String> environment,
}) => parseServeResults(parseCommandLine(args), environment: environment);

/// То же, что [parseServeArgs], для уже разобранной командной строки [top].
///
/// Почему отдельная функция: `run.dart` разбирает аргументы один раз, чтобы
/// выбрать между `serve` и `config`, и не должен парсить их второй раз.
ServeOptions parseServeResults(
  ArgResults top, {
  required Map<String, String> environment,
  HostPaths? hostPaths,
  String? workingDirectory,
}) {
  final serve = top.command;
  if (serve == null || serve.name != 'serve') {
    throw const UsageError('missing command: codelab-agent serve');
  }
  if (serve.rest.isNotEmpty) {
    // Токены не цитируются: после `secret` среди них может быть значение
    // секрета (agent-secrets: ошибка разбора не печатает argv; D8).
    throw UsageError('unexpected arguments (${serve.rest.length})');
  }

  final stdio = serve.flag('stdio');
  final ws = serve.flag('ws');
  if (stdio == ws) {
    throw const UsageError('pass exactly one of --stdio or --ws');
  }

  final host = serve.option('host')!;
  final localExec = serve.flag('local-exec');
  final roots = serve.multiOption('workspace-root');
  if (localExec && roots.isEmpty) {
    throw const UsageError('--local-exec needs at least one --workspace-root');
  }
  if (!localExec && roots.isNotEmpty) {
    throw const UsageError('--workspace-root requires --local-exec');
  }
  if (localExec && ws && !isLoopbackHost(host)) {
    throw const UsageError(localExecLoopbackError);
  }
  final port = int.tryParse(serve.option('port')!);
  if (port == null || port < 0 || port > 65535) {
    throw UsageError(
      '--port must be a number 0..65535: ${serve.option('port')}',
    );
  }

  final llmScript = serve.option('llm-script');
  final provider = switch (serve.option('provider')) {
    null => null,
    final flag => ProviderKind.values.firstWhere((k) => k.flag == flag),
  };
  if (provider != null && llmScript != null) {
    throw const UsageError(
      '--provider and --llm-script are mutually exclusive',
    );
  }
  final sessionsDir = serve.option('sessions-dir');
  // Корень журнала провайдера задаёт `sessions.dir` конфигурации
  // (по умолчанию `$CODELAB_HOME/sessions`); флаг нужен только сценарию,
  // у которого конфиг-слои 2–4 не читаются (D1 change
  // `add-llm-script-session-store`).
  if (sessionsDir != null && llmScript == null) {
    throw const UsageError('--sessions-dir requires --llm-script');
  }
  final rawModels = serve.multiOption('model');
  final envModel = _nonEmpty(environment['CODELAB_MODEL']);
  final List<ModelId> models;
  if (provider != null || llmScript != null) {
    // Провайдер запуска: `--model` — id модели этого провайдера (`cli` или
    // `scripted`); `CODELAB_MODEL` подменяет отсутствующий флаг (§15.6).
    final modelValues = rawModels.isNotEmpty ? rawModels : [?envModel];
    final providerId = provider == null ? _scripted : _cli;
    models = [for (final value in modelValues) _modelId(value, providerId)];
    if (provider != null && models.isEmpty) {
      throw const UsageError('--provider needs --model (or CODELAB_MODEL)');
    }
  } else {
    // Без провайдера запуска модель выбирает конфиг (D4): `--model` называет
    // `<провайдер>/<модель>` из `providers`, а `CODELAB_MODEL` попадает в
    // слой окружения загрузчика, не сюда.
    if (rawModels.length > 1) {
      throw const UsageError(
        '--model can be repeated only together with --provider',
      );
    }
    models = [for (final value in rawModels) _configModelId(value)];
  }

  Uri? baseUrl;
  if (provider != null) {
    final raw = serve.option('base-url');
    baseUrl = switch ((provider, raw)) {
      (_, final String url) => Uri.tryParse(url),
      // §15.4: у anthropic есть адрес по умолчанию.
      (ProviderKind.anthropic, null) => Uri.parse('https://api.anthropic.com'),
      (ProviderKind.openaiCompatible, null) => throw const UsageError(
        '--provider openai-compatible needs --base-url',
      ),
    };
    if (baseUrl == null || !baseUrl.hasScheme) {
      throw UsageError('--base-url must be an absolute URL: $raw');
    }
  }

  // Имя режима проверяется здесь, чтобы опечатка дала код `64` до загрузки
  // файлов; сам режим уходит в слой флагов строкой.
  _checkMode(
    serve.option('permission-mode'),
    environment['CODELAB_PERMISSION_MODE'],
  );

  final levelName =
      serve.option('log-level') ?? environment['CODELAB_LOG_LEVEL'] ?? 'info';
  // Регистр не важен: профиль codelab-app по умолчанию передаёт
  // `CODELAB_LOG_LEVEL=DEBUG` (так понимал Python-агент).
  final normalizedLevel = levelName.toLowerCase();
  final logLevel =
      LogLevel.values.where((l) => l.name == normalizedLevel).firstOrNull ??
      (throw UsageError('unknown log level: $levelName'));

  // Под `--llm-script` `$CODELAB_HOME` не читается и не проверяется (D16,
  // D17): значение не раскрывается, ошибка тильды не даёт код 64.
  final String home;
  if (llmScript != null) {
    home = '';
  } else {
    try {
      home = codelabHomeOf(environment);
    } on ConfigUsageException catch (error) {
      throw UsageError(error.message);
    }
  }

  final configPath = serve.option('config');
  if (configPath != null) {
    try {
      checkConfigFileName(configPath, origin: '--config');
    } on ConfigUsageException catch (error) {
      throw UsageError(error.message);
    }
  }
  final maxStepsText = serve.option('max-steps');
  int? maxSteps;
  if (maxStepsText != null) {
    maxSteps = int.tryParse(maxStepsText);
    if (maxSteps == null || maxSteps < 1) {
      throw UsageError('--max-steps must be a positive integer: $maxStepsText');
    }
  }

  final preconfig = _preconfigFlags(
    serve,
    withProvider: provider != null || serve.option('base-url') != null,
  );

  final flags = _flagsLayer(
    provider: provider,
    scripted: llmScript != null,
    baseUrl: baseUrl,
    apiKeyEnv: _nonEmpty(environment['CODELAB_API_KEY']) != null,
    models: models,
    permissionMode: serve.option('permission-mode'),
    maxSteps: maxSteps,
    logLevel: serve.option('log-level')?.toLowerCase(),
    logFile: serve.option('log-file'),
  );

  return ServeOptions._(
    transport: stdio ? ServeTransport.stdio : ServeTransport.ws,
    workspaceRoots: List.unmodifiable([
      for (final root in roots)
        _workspaceRoot(root, hostPaths ?? localHostPaths, workingDirectory),
    ]),
    host: host,
    port: port,
    tokenEnv: serve.option('token-env')!,
    models: models,
    llmScript: llmScript,
    sessionsDir: sessionsDir,
    logLevel: logLevel,
    logFile:
        serve.option('log-file') ?? _nonEmpty(environment['CODELAB_LOG_FILE']),
    codelabHome: home,
    configPath: configPath,
    debugSecrets:
        serve.flag('debug-secrets') ||
        environment['CODELAB_DEBUG_SECRETS'] == '1',
    debugLlmErrors:
        serve.flag('debug-llm-errors') ||
        environment['CODELAB_DEBUG_LLM_ERRORS'] == '1',
    flags: flags,
    preconfig: preconfig,
    environment: Map.unmodifiable(environment),
  );
}

/// Предконфигурация провайдера из флагов (`agent-binary` «Флаги
/// предконфигурации провайдера»; design.md change
/// `add-config-writer-and-reload`, D3, OQ6).
///
/// Почему здесь: все три отказа — ошибки использования с кодом `64` до
/// загрузки конфига и старта транспорта. Проверка самого JSON и литеральных
/// секретных заголовков — не здесь, а в слое предконфигурации загрузчика
/// (`preconfigLayer`): так `config check` и встроенный агент проверяют то
/// же самое.
///
/// Как использовать: один флаг из пары, сочетание с `--provider`/`--base-url`
/// и нечитаемый файл `@путь` — [UsageError]. Путь `@путь` относителен
/// текущему каталогу процесса. Тексты не содержат значения `--provider-config`
/// (в JSON могут быть заголовки с токеном, CFG-12); путь файла называется.
ProviderPreconfigFlags? _preconfigFlags(
  ArgResults serve, {
  required bool withProvider,
}) {
  final type = serve.option('provider-type');
  final config = serve.option('provider-config');
  if (type == null && config == null) {
    return null;
  }
  if (type == null || config == null) {
    throw const UsageError(
      '--provider-type and --provider-config must be used together',
    );
  }
  if (withProvider) {
    throw const UsageError(
      '--provider-type cannot be combined with --provider (or --base-url): '
      'two ways to set the provider by flags are ambiguous',
    );
  }
  return ProviderPreconfigFlags(
    providerType: type,
    providerConfig: config.startsWith('@')
        ? _readConfigFile(config.substring(1))
        : config,
  );
}

/// Читает файл `--provider-config @путь` не больше [maxConfigBytes] в строгом
/// UTF-8; причина сбоя без текста файла и без цитат системной ошибки.
///
/// Только обычный файл: FIFO и устройства (`/dev/zero`) заблокировали бы или
/// переполнили чтение. Размер проверяется по факту чтения (`maxConfigBytes + 1`
/// байт), а не по `stat`: файл мог вырасти между проверкой и чтением.
String _readConfigFile(String path) {
  UsageError failure(String reason) =>
      UsageError('--provider-config: cannot read the file $path: $reason');
  try {
    if (File(path).statSync().type != FileSystemEntityType.file) {
      throw failure('not a regular file');
    }
    final file = File(path).openSync();
    final List<int> bytes;
    try {
      bytes = file.readSync(maxConfigBytes + 1);
    } finally {
      file.closeSync();
    }
    if (bytes.length > maxConfigBytes) {
      throw failure('the file is larger than 1 MiB');
    }
    return utf8.decode(bytes);
  } on FileSystemException {
    throw failure('no such file or no access');
  } on FormatException {
    throw failure('the file is not valid UTF-8');
  }
}

/// `<id>` или `<провайдер>/<id>` с провайдером этого запуска: у `--provider`
/// это `cli`, у `--llm-script` — `scripted`. Другие провайдеры живут в
/// конфиге и выбираются без `--provider` (D4).
ModelId _modelId(String value, String provider) {
  final slash = value.indexOf('/');
  if (slash < 0) {
    return ModelId('$provider/$value');
  }
  if (value.substring(0, slash) == provider && slash < value.length - 1) {
    return ModelId(value);
  }
  throw UsageError(
    '--model $value: with ${provider == _cli ? '--provider' : '--llm-script'} '
    'the model is <id> or $provider/<id>; to choose a provider from the '
    'config, drop the flag that fixes the provider',
  );
}

/// `--model <provider>/<model>` без `--provider` (D4).
ModelId _configModelId(String value) {
  final slash = value.indexOf('/');
  if (slash <= 0 || slash == value.length - 1) {
    throw const UsageError(
      '--model needs <provider>/<model> without --provider',
    );
  }
  return ModelId(value);
}

/// Слой флагов (`ConfigLayerKind.flags`, §15.6): только то, что запуск
/// назвал явно. Переменные окружения сюда не входят — их слой строит
/// загрузчик, и приоритет «флаг сильнее переменной» обеспечивает порядок
/// слоёв. Ключ провайдера в слой не попадает: `api_key_env` называет
/// переменную `CODELAB_API_KEY` (CFG-2).
ConfigTree _flagsLayer({
  required ProviderKind? provider,
  required bool scripted,
  required Uri? baseUrl,
  required bool apiKeyEnv,
  required List<ModelId> models,
  required String? permissionMode,
  required int? maxSteps,
  required String? logLevel,
  required String? logFile,
}) {
  final values = <String, Object?>{};
  if (provider != null) {
    values['providers'] = {
      _cli: {
        'kind': provider.flag,
        'base_url': baseUrl.toString(),
        // Только при непустой переменной: иначе ключ «не найден» и ход
        // упал бы, хотя локальному серверу ключ не нужен.
        if (apiKeyEnv) 'api_key_env': 'CODELAB_API_KEY',
        'models': {for (final id in models) id.model: <String, Object?>{}},
      },
    };
  }
  // Модели сценария (`--model scripted/<id>`) принадлежат сценарию, не
  // конфигу: слой для них дополняет `loadServeConfig`.
  if (models.isNotEmpty && (provider != null || !scripted)) {
    values['agent'] = {'default_model': models.first.value};
  }
  if (permissionMode != null) {
    values['permissions'] = {'mode': permissionMode};
  }
  if (maxSteps != null) {
    values['budget'] = {'max_steps': maxSteps};
  }
  final logging = <String, Object?>{'level': ?logLevel, 'file': ?logFile};
  if (logging.isNotEmpty) {
    values['logging'] = logging;
  }
  return ConfigTree(
    kind: ConfigLayerKind.flags,
    source: 'flags',
    values: values,
  );
}

/// Проверяет имя режима; `autopilot` допустим только флагом (CFG-4).
void _checkMode(String? flag, String? variable) {
  if (flag == 'autopilot') {
    return;
  }
  final value = flag ?? _nonEmpty(variable);
  if (value != null && !ModeId.values.any((m) => m.value == value)) {
    throw UsageError('unknown permission mode: $value');
  }
}

String? _nonEmpty(String? value) =>
    value == null || value.isEmpty ? null : value;

/// Одинаковый отказ до и после привязки сокета (add-agent-remote-exec, D3).
const localExecLoopbackError =
    '--local-exec over --ws listens only on a loopback address; '
    'reach it through an SSH tunnel or a TLS reverse proxy';

/// Имена, кроме localhost, не разрешаем через DNS. Фактический адрес
/// localhost повторно проверяет serveWs (D3).
bool isLoopbackHost(String host) =>
    host == 'localhost' ||
    (InternetAddress.tryParse(host)?.isLoopback ?? false);

/// D2: к каталогу процесса привязываем только относительный путь. Иначе
/// преобразование в абсолютный путь могло бы скрыть отказ HostPaths (Windows).
WorkspaceRoot _workspaceRoot(String input, HostPaths paths, String? cwd) {
  String checked(Result<String, HostPathError> result) => switch (result) {
    Ok(:final value) => normalizePath('/', value)!,
    Err(:final error) => throw UsageError(
      '--workspace-root: ${hostPathRejectionText(error.reason)}',
    ),
  };

  var absolute = input;
  var converted = paths.toCore(input);
  if (converted case Err(
    :final error,
  ) when error.reason == HostPathRejection.notAbsolute) {
    absolute = '${cwd ?? Directory.current.path}/$input';
    converted = paths.toCore(absolute);
  }
  final path = checked(converted);
  final directory = Directory(absolute);
  try {
    if (!directory.existsSync()) {
      throw UsageError('--workspace-root $input: not a directory');
    }
    // Раскрываем исходный путь: после ссылки ".." может вести в другой каталог.
    final resolved = checked(
      paths.toCoreResolved(directory.resolveSymbolicLinksSync()),
    );
    return WorkspaceRoot(path: path, resolved: resolved);
  } on FileSystemException {
    throw const UsageError('--workspace-root cannot be resolved');
  }
}
