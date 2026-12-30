import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:codelab_acp_transports/io.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';

import '../cli/serve_args.dart';
import '../host/agent_host.dart';
import '../host/shutdown_steps.dart';
import 'exit_codes.dart';
import 'guarded_server_socket.dart';
import 'serve_failure.dart';
import 'signals.dart';

/// `codelab-agent serve --ws`: ACP-клиенты по WebSocket с Bearer-токеном.
///
/// Почему токен при upgrade: WebSocket на loopback доступен любому
/// локальному процессу, а агент исполняет команды от имени пользователя
/// (R-12, документ ядра §13.3). Отказ — до обмена ACP: `426` без upgrade,
/// `401` без верного `Authorization: Bearer <token>`. Путь не проверяется —
/// один процесс, один endpoint (DF-07; design.md change
/// `add-codelab-agent-binary`, D6).
///
/// Как использовать: из [runCodelabAgent]; токен — значение переменной
/// `options.tokenEnv` в [environment], пустая переменная — [usageExit].
/// Каждое подключение — отдельное соединение одного сервера; процесс живёт
/// до сигнала. [bind] и [watchSignals] — швы тестов: открытый сокет и
/// подписка на сигналы процесса.
Future<int> serveWs(
  AgentHost host,
  ServeOptions options,
  Map<String, String> environment,
  Logger logger, {
  Future<ServerSocket> Function(String, int) bind = ServerSocket.bind,
  StopSignals Function(void Function(int code)) watchSignals = watchStopSignals,
}) async {
  final token = environment[options.tokenEnv] ?? '';
  if (options.localExec ? utf8.encode(token).length < 32 : token.isEmpty) {
    logger.log(
      LogLevel.error,
      'serve.usage',
      fields: {
        'message': options.localExec
            ? '--local-exec over --ws needs a token of at least 32 bytes in ${options.tokenEnv}'
            : '--ws needs a Bearer token in ${options.tokenEnv}; '
                  'the server does not start without it',
      },
    );
    await host.shutdown(grace: Duration.zero);
    return usageExit;
  }
  final ServerSocket socket;
  try {
    socket = await bind(options.host, options.port);
  } on SocketException catch (error) {
    logger.log(
      LogLevel.error,
      'serve.ws.bind_failed',
      fields: {'host': options.host, 'port': options.port},
      error: error,
    );
    await host.shutdown(grace: Duration.zero);
    return failureExit;
  }
  // D3: localhost мог разрешиться во внешний адрес. До проверки не
  // объявляем готовность и не подписываемся на входящие подключения.
  if (options.localExec && !socket.address.isLoopback) {
    logger.log(
      LogLevel.error,
      'serve.usage',
      fields: {'message': localExecLoopbackError},
    );
    final steps = ShutdownSteps(logger);
    await steps.run('socket', socket.close);
    await steps.run('host', () => host.shutdown(grace: Duration.zero));
    steps.throwIfFailed();
    return usageExit;
  }
  if (!isLoopbackHost(options.host)) {
    logger.log(
      LogLevel.warning,
      'serve.ws.non_loopback',
      fields: {'host': options.host},
    );
  }
  logger.log(
    LogLevel.info,
    'serve.ws.listening',
    fields: {'host': options.host, 'port': socket.port},
  );

  final server = host.createServer();
  final expected = utf8.encode('Bearer $token');
  final stop = Completer<int>();
  final signals = watchSignals((code) {
    if (!stop.isCompleted) {
      stop.complete(code);
    }
  });
  // Клиент оборвал соединение до приёма; остальные принимаются дальше.
  void rejected(Object error) => logger.log(
    LogLevel.warning,
    'serve.ws.accept_failed',
    fields: {'error_class': error.runtimeType.toString()},
  );
  // Слушающий сокет закрылся сам: после любой его ошибки `dart:io` закрывает
  // порт. Живой процесс без порта никто бы не заметил, поэтому он выходит.
  void portLost([Object? error]) {
    if (stop.isCompleted) {
      return;
    }
    logger.log(
      LogLevel.error,
      'serve.ws.listen_failed',
      fields: {'error_class': ?error?.runtimeType.toString()},
    );
    stop.complete(failureExit);
  }

  final http = HttpServer.listenOn(
    GuardedServerSocket(socket, onRejected: rejected),
  );
  Future<void> answer(HttpRequest request, String? remote) async {
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      request.response.statusCode = HttpStatus.upgradeRequired;
      await request.response.close();
      return;
    }
    // Повторный заголовок — отказ: какое значение верное, решать не агенту.
    final authorization =
        switch (request.headers[HttpHeaders.authorizationHeader]) {
          [final single] => single,
          _ => '',
        };
    if (!_sameBytes(utf8.encode(authorization), expected)) {
      // Ни присланный, ни верный токен в лог не пишутся.
      logger.log(
        LogLevel.warning,
        'serve.ws.unauthorized',
        fields: {'remote': remote},
      );
      request.response
        ..statusCode = HttpStatus.unauthorized
        ..headers.set(
          HttpHeaders.wwwAuthenticateHeader,
          'Bearer realm="codelab-agent"',
        );
      await request.response.close();
      return;
    }
    final WebSocket webSocket;
    try {
      webSocket = await WebSocketTransformer.upgrade(request);
    } on Object catch (error) {
      logger.log(
        LogLevel.warning,
        'serve.ws.upgrade_failed',
        fields: {'remote': remote},
        error: error,
      );
      return;
    }
    logger.log(LogLevel.info, 'serve.ws.connected', fields: {'remote': remote});
    unawaited(
      server
          .serve(WebSocketServerAcpTransport(webSocket))
          .then(
            (_) => logger.log(
              LogLevel.info,
              'serve.ws.disconnected',
              fields: {'remote': remote},
            ),
            onError: (Object error, StackTrace stack) => logServeFailure(
              logger,
              'serve.ws.connection_failed',
              error,
              stack,
              fields: {'remote': remote},
            ),
          ),
    );
  }

  // Запрос приходит до проверки токена, и его ошибка (например, повторный
  // `Upgrade`, на котором бросает `HttpHeaders.value`) не должна завершать
  // процесс: она касается только этого клиента.
  final requests = http.listen(
    (request) async {
      final remote = request.connectionInfo?.remoteAddress.address;
      try {
        await answer(request, remote);
      } on Object catch (error) {
        logger.log(
          LogLevel.warning,
          'serve.ws.request_failed',
          fields: {
            'remote': remote,
            'error_class': error.runtimeType.toString(),
          },
        );
        try {
          request.response.statusCode = HttpStatus.badRequest;
          await request.response.close();
        } on Object {
          // Ответ уже начат или клиент ушёл: сообщить ему нечего.
        }
      }
    },
    onError: portLost,
    onDone: portLost,
  );

  final code = await stop.future;
  logger.log(LogLevel.info, 'serve.stop', fields: {'exit_code': code});
  final steps = ShutdownSteps(logger);
  await steps.run('socket', socket.close);
  await steps.run('requests', requests.cancel);
  await steps.run('http_server', () => http.close(force: true));
  await steps.run('host', host.shutdown);
  await steps.run('signals', signals.cancel);
  steps.throwIfFailed();
  return code;
}

/// Сравнение за постоянное время: длина и место первого расхождения не
/// должны угадываться по времени ответа.
bool _sameBytes(List<int> actual, List<int> expected) {
  var difference = actual.length ^ expected.length;
  for (var i = 0; i < expected.length; i++) {
    difference |= (i < actual.length ? actual[i] : 0) ^ expected[i];
  }
  return difference == 0;
}
