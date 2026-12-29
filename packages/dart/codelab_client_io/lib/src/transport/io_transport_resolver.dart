import 'package:codelab_acp_transports/io.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:codelab_process/codelab_process.dart';

/// Резолвер профилей kit в настоящие транспорты: процесс агента для
/// `StdioProfile` и WebSocket-соединение для `WebSocketProfile`.
///
/// Почему: kit не открывает процессы и сокеты сам, а перевод профиля в
/// конфигурацию транспорта уже есть в `ConfigTransportResolver`; здесь
/// подставляются только фабрики `dart:io` (design D8 change
/// `extract-acp-client-kit`).
///
/// Как использовать: composition root CLI или другого хоста на `dart:io` —
/// `ClientWorkspace(resolvers: [ioTransportResolver(secrets: ..., logger: ...)])`;
/// [secrets] даёт значение токена по `WebSocketProfile.tokenRef`. [logger]
/// необязателен: с ним `close` stdio-транспорта пишет итог завершения дерева
/// агента `stdio_agent_tree_terminated` ([stdioTreeLogger], D8 change
/// `add-client-process-tree-termination`); без него транспорт молчит.
ConfigTransportResolver ioTransportResolver({
  SecretSource? secrets,
  Logger? logger,
}) {
  final onTreeTerminated = logger == null ? null : stdioTreeLogger(logger);
  return ConfigTransportResolver(
    stdio: (config) =>
        StdioAcpTransport(config, onTreeTerminated: onTreeTerminated),
    webSocket: WebSocketAcpTransport.new,
    secrets: secrets,
  );
}

/// Обратный вызов `StdioAcpTransport.onTreeTerminated`, который пишет итог в
/// [logger] событием `stdio_agent_tree_terminated` (компонент `transport`).
///
/// Почему здесь: тип `ProcessTreeTermination` принадлежит `codelab_process`, а
/// приложениям прямая зависимость от него не нужна (D8, D10): app со своими
/// фабриками транспорта берёт готовую функцию отсюда.
///
/// Как использовать: `StdioAcpTransport(config, onTreeTerminated:
/// stdioTreeLogger(logger))`. Поля — `descendants`, `killed`, `snapshot`;
/// pid, команд и аргументов профиля в событии нет. Уровень `warning` при
/// `snapshot: failed` (часть потомков могла остаться без сигнала, D5), иначе
/// `info`. Сбой логгера глотается: он не должен мешать закрытию транспорта.
void Function(ProcessTreeTermination) stdioTreeLogger(Logger logger) =>
    (termination) {
      try {
        final bound = logger.bind({logComponentKey: transportComponent});
        final context = {
          'descendants': termination.descendants,
          'killed': termination.killed,
          'snapshot': termination.snapshot.name,
        };
        if (termination.snapshot == ProcessTreeStatus.failed) {
          bound.warning('stdio_agent_tree_terminated', context: context);
        } else {
          bound.info('stdio_agent_tree_terminated', context: context);
        }
      } on Object {
        // Писать о сбое журнала некуда: закрытие транспорта важнее.
      }
    };
