/// Таймауты запросов агента к клиенту (§13.9).
///
/// Почему отдельный файл: значения задаёт конфигурация сервера, а читает
/// окружение `AcpClientExecutionEnv`, которое сервер сам и собирает. Пока класс
/// лежал рядом с сервером, их файлы импортировали друг друга.
///
/// Для чего: клиент, который не отвечает на `fs/*` или `terminal/*`, не должен
/// держать ход бесконечно.
///
/// Как использовать: хост передаёт значения через `AcpServerConfig.timeouts`;
/// без них действуют умолчания конструктора.
final class AcpTimeouts {
  const AcpTimeouts({
    this.fs = const Duration(seconds: 30),
    this.terminalCreate = const Duration(seconds: 30),
    this.terminalOutput = const Duration(seconds: 30),
    this.terminalKill = const Duration(seconds: 10),
    this.terminalRelease = const Duration(seconds: 10),
  });

  final Duration fs;
  final Duration terminalCreate;
  final Duration terminalOutput;
  final Duration terminalKill;
  final Duration terminalRelease;
}
