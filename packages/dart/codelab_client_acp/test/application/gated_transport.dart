import 'dart:async';

import 'package:codelab_acp_testing/codelab_acp_testing.dart';

/// Транспорт, который по требованию задерживает отправки.
///
/// Почему: у `FakeAcpTransport` отправка заканчивается сразу, а настоящий
/// stdio ждёт записи; гонки «пока сообщение отправляется» на фейке не видны.
///
/// Как использовать: поставить [hold] — следующие сообщения копятся в [held] и
/// до `inner` не доходят, пока тест не вызовет [HeldSend.release],
/// [HeldSend.fail] или [HeldSend.finish].
final class GatedTransport implements AcpTransport {
  GatedTransport(this.inner);

  final FakeAcpTransport inner;
  final held = <HeldSend>[];
  var hold = false;

  @override
  Stream<JsonRpcMessage> get inbound => inner.inbound;

  @override
  Stream<AcpTransportEvent> get events => inner.events;

  @override
  AcpTransportState get state => inner.state;

  @override
  Future<void> start() => inner.start();

  @override
  Future<void> send(JsonRpcMessage message) {
    if (!hold) return inner.send(message);
    final send = HeldSend._(inner, message);
    held.add(send);
    return send._done.future;
  }

  @override
  Future<void> close({Duration? timeout}) => inner.close();
}

/// Одна задержанная отправка [GatedTransport].
final class HeldSend {
  HeldSend._(this._inner, this.message);

  final FakeAcpTransport _inner;
  final JsonRpcMessage message;
  final _done = Completer<void>();

  /// Доставляет сообщение агенту и завершает отправку.
  void release() => _done.complete(_inner.send(message));

  /// Завершает отправку ошибкой, сообщение не доставлено.
  void fail() => _done.completeError(
    const AcpTransportException(
      code: AcpTransportErrorCode.sendFailed,
      message: 'send failed',
    ),
  );

  /// Завершает отправку успехом, когда транспорт уже заменён.
  void finish() => _done.complete();
}
