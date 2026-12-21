import 'dart:io';

import 'package:args/args.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart'
    show localHostPaths, logConfigWarnings, workingDirectoryProblem;

import 'cli/config_cli.dart';
import 'cli/mcp_cli.dart';
import 'cli/provider_cli.dart';
import 'cli/secret_cli.dart';
import 'cli/serve_args.dart';
import 'host/agent_host.dart';
import 'host/serve_config.dart';
import 'log/file_sink.dart';
import 'log/host_logger.dart';
import 'log/stderr_sink.dart';
import 'serve/exit_codes.dart';
import 'serve/serve_stdio.dart';
import 'serve/serve_ws.dart';

/// Запуск `codelab-agent` от аргументов до кода выхода (design.md change
/// `add-codelab-agent-binary`, D7).
///
/// Почему отдельная функция: `bin/` — только точка входа, а порядок
/// «флаги → лог → хост → транспорт → завершение» и коды выхода должны быть
/// одни для процесса и тестов.
///
/// Как использовать: `exit(await runCodelabAgent(args, environment:
/// Platform.environment))`. Ошибка использования — текст в stderr и [usageExit]
/// (`64`); stdout не трогается.
///
/// Рабочий каталог `serve` (design.md change `unify-host-paths`, D6, D7):
/// [workingDirectory] — каталог процесса (по умолчанию `Directory.current`),
/// [hostPaths] — стиль путей хоста (по умолчанию `localHostPaths`); хост берёт
/// стиль один раз и передаёт тот же экземпляр серверу, окружениям и загрузке
/// конфигурации. Каталог, который не переводится в путь ядра (UNC, недопустимый
/// сегмент), завершает `serve` кодом [usageExit] и одной строкой в stderr без
/// пути, до загрузки конфигурации. Оба параметра — швы тестов: на Linux
/// `HostPaths.windows` и строка `\\server\share\proj` проверяют ветку Windows.
Future<int> runCodelabAgent(
  List<String> args, {
  required Map<String, String> environment,
  String? workingDirectory,
  HostPaths? hostPaths,
}) async {
  // Командная строка разбирается один раз. `config`, `provider`, `mcp` и
  // `secret` — отдельные команды рядом с `serve` (D13 change
  // `add-agent-configuration`, D6 change `add-config-writer-and-reload`, D8
  // change `add-agent-secret-store`): сервер, транспорт и логи им не нужны,
  // поэтому они выходят до загрузки конфига `serve`.
  final ArgResults top;
  try {
    top = parseCommandLine(args);
  } on UsageError catch (error) {
    // Справка той команды, которую пользователь начал писать: после
    // `config check --bogus` флаги `serve` только запутали бы. Команда
    // ищется по всему argv, а не по первому слову: `--X provider add gw`
    // не должен цитировать `--X`. Текст ошибки разбора для `secret`,
    // `provider`, `mcp` и `config set|unset` не печатается: он цитирует
    // присланное слово, а это могло быть значение секрета (аргументом
    // подкоманды, неверным флагом либо значением `set`, начинающимся с `-`)
    // — agent-secrets «Ошибка флага верхнего уровня перед secret»; D8; D6
    // change `add-config-writer-and-reload`.
    final quietCommand = _quietCommandOf(args);
    final command = quietCommand ?? args.firstOrNull;
    final usage = switch (command?.split(' ').first) {
      'config' => configUsage(),
      'provider' => providerUsage(),
      'mcp' => mcpUsage(),
      'secret' => secretUsage(),
      _ => serveUsage(),
    };
    stderr
      ..writeln(
        quietCommand != null
            ? 'codelab-agent: invalid arguments for $quietCommand'
            : 'codelab-agent: ${error.message}',
      )
      ..writeln()
      ..writeln(usage);
    return usageExit;
  }
  if (top.command case final config? when config.name == 'config') {
    try {
      return await runConfigCommand(
        config,
        environment: environment,
        cwd: Directory.current.path,
        out: stdout,
        err: stderr,
      );
    } on Object catch (error) {
      // Как у `serve` (`serve.failed`): неожиданное исключение — код `1` и
      // одна строка в stderr, а не код `255` и трасса Dart. Только тип
      // исключения: текст мог бы цитировать значение ключа (CFG-10).
      stderr.writeln('codelab-agent: config failed: ${error.runtimeType}');
      return failureExit;
    }
  }

  if (top.command case final provider? when provider.name == 'provider') {
    try {
      return await runProviderCommand(
        provider,
        environment: environment,
        cwd: Directory.current.path,
        out: stdout,
        err: stderr,
      );
    } on Object catch (error) {
      // Только тип исключения: текст чужой реализации мог бы цитировать
      // значение ключа (CFG-10).
      stderr.writeln('codelab-agent: provider failed: ${error.runtimeType}');
      return failureExit;
    }
  }

  if (top.command case final mcp? when mcp.name == 'mcp') {
    try {
      return await runMcpCommand(
        mcp,
        environment: environment,
        cwd: Directory.current.path,
        out: stdout,
        err: stderr,
      );
    } on Object catch (error) {
      stderr.writeln('codelab-agent: mcp failed: ${error.runtimeType}');
      return failureExit;
    }
  }

  if (top.command case final secret? when secret.name == 'secret') {
    try {
      return await runSecretCommand(
        secret,
        environment: environment,
        out: stdout,
        err: stderr,
      );
    } on Object catch (error) {
      // Только тип исключения: текст чужой реализации мог бы цитировать
      // значение секрета (CFG-10).
      stderr.writeln('codelab-agent: secret failed: ${error.runtimeType}');
      return failureExit;
    }
  }

  final ServeOptions options;
  try {
    options = parseServeResults(
      top,
      environment: environment,
      hostPaths: hostPaths,
      workingDirectory: workingDirectory,
    );
  } on UsageError catch (error) {
    stderr
      ..writeln('codelab-agent: ${error.message}')
      ..writeln()
      ..writeln(serveUsage());
    return usageExit;
  }

  final directory = workingDirectory ?? Directory.current.path;
  final style = hostPaths ?? localHostPaths;
  // Каталог проверяется до `loadServeConfig`: загрузчик и `LocalExecutionEnv`
  // принимают только путь, который переводится в путь ядра, а `ArgumentError`
  // конструктора уронил бы процесс без диагностики. Тексты причин — функция
  // адаптера, общая со встроенным агентом; путь в строку не попадает (D6, D10).
  if (workingDirectoryProblem(directory, style) case final problem?) {
    stderr.writeln('codelab-agent: $problem');
    return usageExit;
  }

  // Конфиг грузится до логов и транспорта: по нему выбираются уровень и файл
  // лога, а невалидный конфиг завершает процесс кодом `64` до первого хода
  // (agent-binary «Конфиг бинаря из файлов, окружения и флагов»).
  final ConfigLoadResult loaded;
  try {
    loaded = loadServeConfig(options, cwd: directory, hostPaths: style);
  } on UsageError catch (error) {
    stderr.writeln('codelab-agent: ${error.message}');
    return usageExit;
  }

  final settings = logSettings(options, loaded);
  final sinks = <LogSink>[StderrLogSink(stderr)];
  if (settings.file case final path?) {
    try {
      sinks.add(FileLogSink.open(path));
    } on UsageError catch (error) {
      stderr.writeln('codelab-agent: ${error.message}');
      return usageExit;
    }
  }
  final logger = HostLogger(level: settings.level, sinks: sinks);
  try {
    if (loaded.config == null) {
      return _reportInvalidConfig(loaded, options, logger);
    }
    final AgentHost host;
    try {
      host = await AgentHost.build(
        options,
        logger: logger,
        loaded: loaded,
        cwd: directory,
        hostPaths: style,
      );
    } on UsageError catch (error) {
      logger.log(
        LogLevel.error,
        'serve.usage',
        fields: {'message': error.message},
      );
      return usageExit;
    }
    return switch (options.transport) {
      ServeTransport.stdio => await serveStdio(host, logger),
      ServeTransport.ws => await serveWs(host, options, environment, logger),
    };
  } on Object catch (error, stack) {
    logger.log(LogLevel.error, 'serve.failed', error: error, stack: stack);
    return failureExit;
  } finally {
    await logger.close();
  }
}

/// Проблемы конфига — в stderr по строке на проблему и в лог одним событием
/// `serve.config.invalid` (agent-binary «Логи бинаря»; design.md change
/// `add-agent-configuration`, D16). Код `64`: ошибка конфигурации — ошибка
/// использования (§13.10). Значений ключей в тексте нет: `ConfigIssue.message`
/// строится из пути и типа (CFG-2).
int _reportInvalidConfig(
  ConfigLoadResult loaded,
  ServeOptions options,
  Logger logger,
) {
  logConfigWarnings(logger, loaded);
  for (final issue in loaded.issues) {
    stderr.writeln('codelab-agent: $issue');
  }
  logger.log(
    LogLevel.error,
    'serve.config.invalid',
    fields: {
      'issues': [
        for (final issue in loaded.issues)
          {
            'source': issue.source,
            'line': issue.line,
            'column': issue.column,
            'key': issue.key,
            'kind': issue.kind.name,
          },
      ],
    },
  );
  return usageExit;
}

/// Команда, для которой текст ошибки разбора argv печатать нельзя, либо
/// `null` (design.md change `add-config-writer-and-reload`, D6; D8 change
/// `add-agent-secret-store`).
///
/// Почему по всему [args]: верхний парсер падает на первом неверном слове, а
/// оно может стоять и перед именем команды. `config` скрывается только для
/// `set` и `unset` (значение `set` может начинаться с `-` и быть секретом);
/// ошибки `config check|get|path` по-прежнему называют причину.
String? _quietCommandOf(List<String> args) {
  if (args.contains('secret')) {
    return 'secret';
  }
  if (args.contains('provider')) {
    return 'provider';
  }
  if (args.contains('mcp')) {
    return 'mcp';
  }
  final config = args.indexOf('config');
  if (config >= 0) {
    for (final word in args.skip(config + 1)) {
      if (word == 'set' || word == 'unset') {
        return 'config $word';
      }
    }
  }
  return null;
}
