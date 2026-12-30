import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';

import '../domain/domain_models.dart';

/// Что обработчики запросов агента (`fs/*`, `terminal/*`,
/// `session/request_permission`) берут у ядра клиента.
///
/// Почему: поколение, эпоха потерь, сессии и отправка ответов общие с
/// остальным протоколом (подключение, ходы), поэтому владеет ими
/// `AcpClientApplication`. Интерфейс, а не набор функций: значения читаются
/// заново после каждого `await`, а у отправки есть именованные параметры.
///
/// Для чего: явная граница между выполнением запроса и соединением;
/// обработчики не импортируют ядро, цикла импортов нет.
///
/// Как использовать: обработчик расширяет его своими портами (`FsRequestHost`,
/// `TerminalRequestHost`, `PermissionRequestHost`), реализует ядро. Геттеры
/// возвращают текущее значение, а не снимок.
abstract interface class ClientRequestHost {
  /// Поколение соединения: растёт при замене транспорта.
  int get generation;

  /// Счётчик потерь соединения: растёт и при обрыве без смены поколения.
  int get connectionLossEpoch;

  /// Соединение уже потеряно, а новое не установлено.
  ///
  /// Почему: транспорт после сбоя может доставлять кадры дальше, а обрыв не
  /// меняет [generation]. Обработчик проверяет признак до разбора запроса и
  /// отбрасывает его: отвечать некому, а действие осталось бы без хозяина
  /// (`AGENTS.md` §9).
  bool get isConnectionDead;

  /// Рабочая папка сессии — граница для `path` и `cwd`; `null` — сессии нет.
  String? sessionCwd(SessionId sessionId);

  /// Отправляет ответ, если он ещё принадлежит живому соединению запроса.
  ///
  /// [lossEpoch] — эпоха на момент запроса. Обязательна: обрыв без
  /// переподключения не меняет [generation], и без неё ответ ушёл бы в мёртвый
  /// транспорт.
  Future<void> sendResponse(
    int generation,
    String method,
    JsonRpcResponse message, {
    required int lossEpoch,
  });

  /// Отправляет ошибку [error] по тем же правилам, что [sendResponse].
  Future<void> sendError(
    JsonRpcId id, {
    required String method,
    required AcpProtocolError error,
    required int generation,
    required int lossEpoch,
  });

  /// Пишет `event_ignored` о запросе или результате прежнего соединения.
  void logStaleEvent(
    String kind,
    int eventGeneration, {
    String? method,
    JsonRpcId? requestId,
    String? reason,
  });

  /// Добавляет запись диагностики клиента; маскирование делает ядро.
  void recordDiagnostic({
    required String message,
    required DiagnosticSeverity severity,
    String? source,
    Object? cause,
    Map<String, Object?> context,
  });
}
