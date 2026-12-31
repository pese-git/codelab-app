import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';

/// Пишет в лог сбой соединения `serve`: класс ошибки и стек, без чужого текста.
///
/// Почему: ошибка сокета или файла несёт в тексте адрес или путь, а лог
/// бинаря попадает в файл и в отчёты об ошибках (§16).
///
/// Для чего: один вид записи у `serve.stdio.failed` и
/// `serve.ws.connection_failed`. Текст [AcpTransportException] остаётся:
/// это код и постоянная фраза транспорта, причину (`cause`) он не содержит.
///
/// Как использовать: из `onError` вызова `server.serve(transport)`; [fields] —
/// поля самого события, `error_class` добавляется здесь.
void logServeFailure(
  Logger logger,
  String event,
  Object error,
  StackTrace stack, {
  Map<String, Object?> fields = const {},
}) {
  final transport = error is AcpTransportException;
  logger.log(
    LogLevel.error,
    event,
    fields: {
      ...fields,
      // У freezed-класса `runtimeType` — приватное `_AcpTransportException`;
      // в логе ищут публичное имя.
      'error_class': transport
          ? 'AcpTransportException'
          : error.runtimeType.toString(),
    },
    error: transport ? error : null,
    stack: stack,
  );
}
