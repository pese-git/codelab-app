import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';

/// Исходящие запросы агента к клиенту и ожидание ответов (§13.1,
/// `PendingRequests`; §13.9).
///
/// Почему свой реестр: ответ клиента приходит в общий поток входящих кадров
/// соединения вперемешку с его запросами, и только по id можно отдать его
/// тому, кто ждёт: `AcpClientExecutionEnv`, `AcpPermissionGate`.
///
/// Как использовать: [nextId] выдаёт id с префиксом `perm`, `fs` или
/// `term` и счётчиком на соединение — строки не пересекаются с числовыми id
/// клиента. [expect] регистрирует ожидание, [complete] отдаёт пришедший
/// ответ; `false` — ответа никто не ждёт (поздний или чужой). Запрос,
/// прекращённый через [abandon], поздний ответ ещё принимает.
final class PendingRequests {
  /// [abandonedLimit] — предел учёта брошенных запросов (design.md change
  /// `handle-late-terminal-create`, D4); тесты передают малое значение.
  PendingRequests({this.abandonedLimit = 64});

  /// Предел учёта брошенных запросов на соединение (D4).
  final int abandonedLimit;

  final _waiting = <JsonRpcId, Completer<JsonRpcResponse>>{};

  /// Брошенные запросы в порядке вставки: первый — самый старый (D4). Срока
  /// жизни нет: поздний ответ через любое время означает живой процесс.
  final _abandoned =
      <
        JsonRpcId,
        ({void Function(JsonRpcResponse) onLate, void Function() onEvicted})
      >{};
  var _counter = 0;

  /// Ошибка разрыва после [failAll]: ответа на новый запрос уже не будет.
  Object? _closed;

  /// Соединение закрыто: новые запросы отправлять некуда.
  bool get isClosed => _closed != null;

  final _closedSignal = Completer<void>();

  /// Завершается один раз, при [failAll]: сигнал разрыва для тех, кто живёт
  /// дольше одного запроса (фоновый процесс в терминале клиента, change
  /// `add-background-jobs`, D15.4). Завершается значением, не ошибкой:
  /// подписчик без обработчика ошибок не должен получить необработанное
  /// исключение.
  Future<void> get closed => _closedSignal.future;

  JsonRpcId nextId(String prefix) => JsonRpcId.string('$prefix-${++_counter}');

  /// Ожидание ответа на запрос [id]; завершается ответом клиента или
  /// ошибкой из [fail]. После [failAll] — сразу ошибкой разрыва: иначе
  /// запрос в закрытое соединение ждал бы своего таймаута.
  Future<JsonRpcResponse> expect(JsonRpcId id) {
    if (_closed case final error?) {
      return Future.error(error);
    }
    final completer = Completer<JsonRpcResponse>();
    _waiting[id] = completer;
    return completer.future;
  }

  /// Отдаёт [response] тому, кто ждёт его id, или обработчику позднего ответа
  /// брошенного запроса ([abandon], D2). `false` — id не известен: вызывающий
  /// (`InboundRouter`) пишет `acp.frame.bad`.
  bool complete(JsonRpcResponse response) {
    final completer = _waiting.remove(response.id);
    if (completer == null) {
      final abandoned = _abandoned.remove(response.id);
      abandoned?.onLate(response);
      return abandoned != null;
    }
    completer.complete(response);
    return true;
  }

  /// Ожидание [id] прекращается ошибкой (таймаут, отмена); поздний ответ
  /// клиента после этого — «неизвестный id». Запрос, чей поздний ответ нужен,
  /// прекращают через [abandon].
  void fail(JsonRpcId id, Object error) {
    _waiting.remove(id)?.completeError(error);
  }

  /// Прекращает ожидание [id] ошибкой [error], как [fail], но помнит id:
  /// поздний ответ уйдёт в [onLate], а не станет «неизвестным id».
  ///
  /// Почему: поздний ответ на `terminal/create` означает запущенный у клиента
  /// процесс, и его надо освободить (design.md change
  /// `handle-late-terminal-create`, D1, D2).
  ///
  /// Как использовать: зовёт `ClientRequests` по таймауту и отмене. Если [id]
  /// уже не ждёт (ответ пришёл, сработал другой повод), вызов ничего не
  /// делает. Обработчики вызываются синхронно, не больше одного из двух и не
  /// больше раза, и не должны бросать: [onLate] идёт из цикла чтения.
  /// [onEvicted] — запись вытеснена пределом [abandonedLimit] (D4).
  void abandon(
    JsonRpcId id,
    Object error, {
    required void Function(JsonRpcResponse response) onLate,
    required void Function() onEvicted,
  }) {
    final completer = _waiting.remove(id);
    if (completer == null) {
      return;
    }
    _abandoned[id] = (onLate: onLate, onEvicted: onEvicted);
    completer.completeError(error);
    if (_abandoned.length > abandonedLimit) {
      _abandoned.remove(_abandoned.keys.first)!.onEvicted();
    }
  }

  /// Разрыв соединения: все ожидания и все будущие запросы завершаются
  /// ошибкой [error]. Учёт брошенных очищается без вызовов: освобождать
  /// терминал уже не через что (D7).
  void failAll(Object error) {
    _closed = error;
    if (!_closedSignal.isCompleted) {
      _closedSignal.complete();
    }
    _abandoned.clear();
    final all = [..._waiting.values];
    _waiting.clear();
    for (final completer in all) {
      completer.completeError(error);
    }
  }
}
