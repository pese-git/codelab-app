import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';

/// Имя уведомления агента `_codelab/background/output` (расширение CodeLab
/// `background`, change `stream-background-job-output`, D14).
const backgroundOutputNotificationMethod = '_codelab/background/output';

/// Имя уведомления агента `_codelab/background/exit` (D14).
const backgroundExitNotificationMethod = '_codelab/background/exit';

/// Имя запроса клиента `_codelab/background/kill` (D14).
const backgroundKillMethod = '_codelab/background/kill';

/// Уведомление `_codelab/background/output|exit`, принятое от агента, в
/// сыром виде.
///
/// Почему: разбор формы и проверку размеров ведёт одна реализация в ядре
/// клиента (`BackgroundOutputDecoder`, `codelab_client_core`, D17, D18), а
/// этот слой только маршрутизирует кадр после согласования расширения и
/// ничего в нём не интерпретирует (образец — `UsageNotification`); поэтому
/// [params] остаются сырыми, включая неизвестные поля (forward
/// compatibility, D18).
///
/// Для чего: запись публикует `AcpClientApplication.backgroundNotifications`.
/// [generation] — поколение соединения, по которому пришёл кадр: потребитель
/// сравнивает его с текущим и не применяет вывод старого соединения
/// (`AGENTS.md` §9).
///
/// Как использовать: подписаться до `connect`; [method] — одна из констант
/// [backgroundOutputNotificationMethod] и [backgroundExitNotificationMethod].
/// Ответа на уведомление нет.
final class BackgroundNotification {
  const BackgroundNotification({
    required this.method,
    required this.params,
    required this.generation,
  });

  /// Имя метода уведомления.
  final String method;

  /// Параметры уведомления целиком, без разбора значений.
  final Map<String, Object?> params;

  /// Поколение соединения на момент приёма кадра.
  final int generation;
}

/// Успешный ответ агента на `_codelab/background/kill`.
///
/// Почему: ответ — итоговое состояние задачи (`killed` либо уже
/// завершённое, D14: остановка идемпотентна), а вызывающему нужно знать,
/// на каком поколении соединения запрос ушёл.
///
/// Для чего: результат `AcpClientApplication.requestKillBackgroundJob`;
/// потребитель отбрасывает итог, если поколение сменилось (`AGENTS.md` §9).
final class BackgroundKillReply {
  const BackgroundKillReply({required this.state, required this.generation});

  /// Строка `state` из ответа агента как есть (`killed`, `exited`, ...);
  /// пустая строка, если агент прислал неверную форму: значение для
  /// показа, а не для логики (новые состояния клиент читает как
  /// «завершено», D18).
  final String state;

  /// Поколение соединения на момент отправки запроса.
  final int generation;
}

/// Агент отклонил `_codelab/background/kill`.
///
/// Почему: вызывающему нужны код JSON-RPC и `data.codelab.reason`, а не
/// разбор `JsonRpcError` руками (spec acp-protocol-client «Остановка
/// задачи»; D14, «Запрос клиент → агент»).
///
/// Для чего: `-32602` — неизвестная задача ([unknownJobReason]) или неверная
/// форма (без причины); `-32002` — сессия не привязана к этому
/// соединению; `-32601` — расширение не согласовано.
///
/// Как использовать: ловить у `requestKillBackgroundJob`; текст сообщения
/// агента не показывать без маскирования — это payload.
final class BackgroundKillException implements Exception {
  const BackgroundKillException({
    required this.code,
    required this.message,
    this.reason,
    this.cause,
  });

  /// `data.codelab.reason` неизвестной задачи.
  static const unknownJobReason = 'unknownJob';

  /// Код JSON-RPC ошибки агента.
  final int code;
  final String message;

  /// `data.codelab.reason`, если агент прислал строку; иначе `null`.
  final String? reason;
  final JsonRpcError? cause;

  /// Агент не знает такую задачу в этой сессии.
  bool get isUnknownJob => reason == unknownJobReason;

  @override
  String toString() => 'BackgroundKillException($code, reason: $reason)';
}
