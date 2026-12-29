import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';

/// Имена клиентских запросов `sessionActions` (change
/// `add-session-management-actions`, D2, D16).
const sessionRenameMethod = '_codelab/session/rename';
const sessionArchiveMethod = '_codelab/session/archive';
const sessionDeleteMethod = '_codelab/session/delete';

/// Успешный ответ агента на `_codelab/session/rename|archive|delete`.
///
/// Почему: результат этих методов — пустой объект (D16), вызывающему нужно
/// лишь знать, на каком поколении соединения запрос ушёл.
///
/// Для чего: потребитель (`SessionOperationsProvider`, kit) сравнивает
/// [generation] с текущим и не применяет итог старого соединения
/// (`AGENTS.md` §9).
///
/// Как использовать: результат `AcpClientApplication.requestRenameSession`,
/// `requestArchiveSession`, `requestDeleteSession`.
final class SessionActionReply {
  const SessionActionReply({required this.generation});

  /// Поколение соединения на момент отправки запроса.
  final int generation;
}

/// Агент отклонил `_codelab/session/rename|archive|delete`.
///
/// Почему: вызывающему нужны код JSON-RPC и `data.codelab.reason`, а не
/// разбор `JsonRpcError` руками (spec acp-protocol-client «Объявление и
/// вызов session actions»; design D5 «Коды ошибок»).
///
/// Для чего: единственная причина `reason` в контракте — [busyReason]
/// (удаление занятой сессии, `-32602`); `-32002` — неизвестная сессия при
/// rename/archive; `-32602` без причины — неверные параметры.
///
/// Как использовать: ловить при вызове запросов; сообщение агента не
/// показывать как есть без маскирования — это payload.
final class SessionActionException implements Exception {
  const SessionActionException({
    required this.code,
    required this.message,
    this.reason,
    this.cause,
  });

  /// `data.codelab.reason` занятой сессии.
  static const busyReason = 'sessionBusy';

  /// Код JSON-RPC ошибки агента.
  final int code;
  final String message;

  /// `data.codelab.reason`, если агент прислал строку; иначе `null`.
  final String? reason;
  final JsonRpcError? cause;

  /// Удаление отклонено, потому что в сессии идёт ход.
  bool get isBusy => reason == busyReason;

  @override
  String toString() => 'SessionActionException($code, reason: $reason)';
}

/// Читает `data.codelab.reason` ошибки агента; терпимый разбор.
String? sessionActionReasonOf(JsonRpcError error) {
  final data = error.data;
  final codelab = data is Map ? data['codelab'] : null;
  final reason = codelab is Map ? codelab['reason'] : null;
  return reason is String ? reason : null;
}

/// Признак архива элемента `session/list` (`_meta.codelab.archived`).
///
/// Почему: расширение `sessionActions` (D4) кладёт признак в `_meta`, а
/// модель `SessionInfo` протокола его не знает (`15-Extensibility.md`).
///
/// Для чего: единственная точка разбора; терпимая — отсутствие поля или
/// не-`bool` означает `false`.
extension SessionInfoArchived on SessionInfo {
  bool get archived {
    final codelab = meta?['codelab'];
    final value = codelab is Map ? codelab['archived'] : null;
    return value is bool && value;
  }
}
