/// Дымовая проверка собранного агента: `serve --stdio` отвечает на
/// `initialize` версией выпуска.
///
/// Почему: джоб `build-cli` релизного workflow не должен загружать бинарь,
/// который не запускается или несёт другую версию (требование
/// `release-pipeline` «Артефакты выпуска»; change
/// `harden-ci-and-add-release-pipeline`, D12). `initialize` и поле
/// `agentInfo.version` уже есть в ACP и в `agent_host.dart`, новых методов нет.
/// Только `dart:io`: запускается без `pub get`.
///
/// Как использовать: `dart tool/release/smoke_agent.dart <бинарь> <версия>`.
/// Коды выхода: `0` — версия совпала; `1` — проверка не пройдена (причина в
/// stderr); `64` — неверное использование.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Точка входа: `<бинарь> <версия>`.
Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln('Использование: smoke_agent <бинарь агента> <версия>');
    exitCode = 64;
    return;
  }
  final error = await smokeAgent([args[0]], args[1]);
  if (error != null) {
    stderr.writeln(error);
    exitCode = 1;
  }
}

/// Запускает [command] с аргументами `serve --stdio`, отправляет `initialize`
/// и сверяет `result.agentInfo.version` с [expectedVersion].
///
/// Возвращает `null`, если всё верно, иначе текст ошибки. Любая неудача
/// (бинарь не стартует, молчит дольше [timeout], ответ без `agentInfo`,
/// другая версия) — это текст, а не исключение: вызывающий печатает его в
/// `::error::`. Процесс завершается закрытием stdin, а при зависании —
/// убивается.
Future<String?> smokeAgent(
  List<String> command,
  String expectedVersion, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final Process process;
  try {
    process = await Process.start(command.first, [
      ...command.skip(1),
      'serve',
      '--stdio',
    ]);
  } on ProcessException catch (e) {
    return 'агент не запустился: ${e.message}';
  }
  // Поток stderr нужно вычитывать, иначе заполненный буфер остановит агента.
  final errText = StringBuffer();
  process.stderr.transform(utf8.decoder).listen(errText.write);
  try {
    process.stdin.writeln(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': 1},
      }),
    );
    final lines = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    final Map<String, Object?> reply;
    try {
      reply = await lines
          .map(_tryDecode)
          .firstWhere((m) => m != null && m['id'] == 1)
          .timeout(timeout)
          .then((m) => m!);
    } on TimeoutException {
      return 'агент не ответил на initialize за ${timeout.inSeconds} с';
    } on StateError {
      return 'агент завершился без ответа на initialize: $errText';
    }
    final result = reply['result'];
    final info = result is Map ? result['agentInfo'] : null;
    if (info is! Map) {
      return 'в ответе на initialize нет agentInfo: ${jsonEncode(reply)}';
    }
    final actual = info['version'];
    if (actual != expectedVersion) {
      return 'версия агента $actual, ожидалась $expectedVersion';
    }
    return null;
  } finally {
    await process.stdin.close().catchError((Object _) {});
    process.kill();
  }
}

/// Разбирает строку как JSON-объект; не JSON или не объект — `null`.
Map<String, Object?>? _tryDecode(String line) {
  try {
    final v = jsonDecode(line);
    return v is Map<String, Object?> ? v : null;
  } on FormatException {
    return null;
  }
}
