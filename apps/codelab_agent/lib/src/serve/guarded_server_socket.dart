import 'dart:async';
import 'dart:io';

/// Слушающий сокет, который переживает соединения, оборванные при приёме.
///
/// Почему: `HttpServer` настраивает каждый принятый сокет (`setOption`) без
/// `try`. Если клиент уже сбросил соединение, ОС отвечает ошибкой, она
/// остаётся необработанной и завершает процесс агента со всеми сессиями.
/// Токен для этого не нужен: до HTTP дело не доходит.
///
/// Для чего: ошибка приёма закрывает только свой сокет. Зона с обработчиком
/// (`runZonedGuarded`) не подошла: она скрыла бы и чужие сбои в сессиях.
///
/// Как использовать: `HttpServer.listenOn(GuardedServerSocket(socket, …))`.
/// `HttpServer.close` такой сокет не закрывает, это делает владелец.
final class GuardedServerSocket extends StreamView<Socket>
    implements ServerSocket {
  GuardedServerSocket(this._inner, {required this.onRejected}) : super(_inner);

  final ServerSocket _inner;

  /// Соединение не принято; сокет к этому моменту уже закрыт.
  final void Function(Object error) onRejected;

  @override
  InternetAddress get address => _inner.address;

  @override
  int get port => _inner.port;

  @override
  StreamSubscription<Socket> listen(
    void Function(Socket socket)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => super.listen(
    onData == null
        ? null
        : (socket) {
            try {
              onData(socket);
            } on Object catch (error) {
              socket.destroy();
              onRejected(error);
            }
          },
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  Future<ServerSocket> close() => _inner.close();
}
