import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';

/// Базовая ошибка операций протокольного клиента.
///
/// Почему отдельный файл: ошибки нужны и ядру `AcpClientApplication`, и коду,
/// который оно вызывает (`TerminalRequestHandler`, `describeFailureMetadata`);
/// объявление рядом с ядром замыкало бы импорты в цикл.
///
/// Для чего: общий тип, по которому хост отличает отказ клиента от прочих
/// ошибок; [cause] хранит исходную ошибку, например `JsonRpcError` агента.
///
/// Как использовать: бросают методы ядра; наследники ниже называют причину,
/// которую вызывающему нужно различать.
final class AcpClientApplicationException implements Exception {
  const AcpClientApplicationException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'AcpClientApplicationException: $message';
}

/// Запрос снят, потому что транспорт соединения неожиданно отказал.
///
/// Почему: после отказа транспорта ответа на запрос уже не будет, а
/// ожидающий `session/prompt` должен завершиться, чтобы ход получил
/// `PromptFailure.connectionLost`, а не остался `running` (design D2 change
/// `add-connection-and-error-states`).
///
/// Для чего: типизированная причина ошибки ожидающих запросов при потере
/// соединения; по ней `sendPrompt` отличает обрыв от ответа-ошибки агента.
///
/// Как использовать: бросается из методов `AcpClientApplication`, чей запрос
/// ждал ответа в момент отказа транспорта состояния `ready`.
final class AcpConnectionLostException extends AcpClientApplicationException {
  const AcpConnectionLostException(super.message);
}

/// Операция обратилась к сессии, которой в ядре клиента нет.
///
/// Почему отдельный тип: сессию могли удалить или не восстановить после
/// переподключения; [sessionId] говорит хосту, какую именно.
///
/// Для чего: `use_cases.dart` превращает её в отдельный вид отказа, а не в
/// общую ошибку запроса.
///
/// Как использовать: бросают методы ядра, принимающие id сессии.
final class MissingAcpSessionException extends AcpClientApplicationException {
  const MissingAcpSessionException({
    required this.sessionId,
    required String message,
  }) : super(message);

  final SessionId sessionId;
}

/// Агент не ответил на запрос клиента за отведённое время.
///
/// Почему: без таймаута зависший агент оставляет запрос висеть навсегда —
/// кнопка, ждущая ответа на `session/new` или `session/load`, не
/// разблокируется (design D2 change `add-session-list-and-reload`).
///
/// Для чего: типизированный исход запроса, снятого по таймауту; хост
/// показывает его как обычную ошибку запроса.
///
/// Как использовать: бросается из методов `AcpClientApplication`, которые
/// отправляют запрос, кроме `AcpClientApplication.sendPrompt`; время
/// задаёт `requestTimeout` конструктора.
final class AcpRequestTimeoutException extends AcpClientApplicationException {
  AcpRequestTimeoutException({required this.method, required this.timeout})
    : super(
        'ACP request $method timed out after ${timeout.inMilliseconds} ms.',
      );

  /// Метод ACP снятого запроса.
  final String method;
  final Duration timeout;
}

/// Агент ответил на `initialize` версией ACP, которую клиент не поддерживает.
///
/// Почему отдельный тип: повтор подключения не поможет, нужна другая версия
/// агента или клиента; хост показывает обе версии.
///
/// Для чего: по типу хост отличает несовместимость от сбоя связи.
///
/// Как использовать: бросает установка соединения (`connect`, `reconnect`).
final class UnsupportedProtocolVersionException
    extends AcpClientApplicationException {
  UnsupportedProtocolVersionException({
    required this.requestedVersion,
    required this.agentVersion,
  }) : super(
         'Agent negotiated unsupported ACP protocol version '
         '${agentVersion.value} (client supports '
         '${requestedVersion.value}).',
       );

  final ProtocolVersion requestedVersion;
  final ProtocolVersion agentVersion;
}
