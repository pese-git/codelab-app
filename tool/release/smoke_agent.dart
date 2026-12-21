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
/// Конфигурация: агент не стартует без модели (`agent.default_model` и
/// провайдер с моделью), а `initialize` её не использует. Поэтому проверка
/// кладёт во временный `CODELAB_HOME` минимальный `config.yaml` (провайдер с
/// одной моделью, без ключа и сети) и передаёт каталог агенту через окружение:
/// пользовательский `~/.codelab` не читается и не меняется, секреты не нужны.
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
/// Агенту выставляется `CODELAB_HOME` во временный каталог с [smokeConfig];
/// каталог удаляется после запуска.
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
  final home = Directory.systemTemp.createTempSync('codelab_smoke_');
  File(
    '${home.path}${Platform.pathSeparator}config.yaml',
  ).writeAsStringSync(smokeConfig);
  try {
    return await _runSmoke(command, expectedVersion, timeout, home.path);
  } finally {
    try {
      home.deleteSync(recursive: true);
    } on FileSystemException {
      // На Windows только что убитый процесс может ещё держать каталог;
      // временный каталог раннера не стоит провала проверки.
    }
  }
}

/// Минимальный `config.yaml` для запуска агента: один провайдер с одной
/// моделью, без `api_key*` — `initialize` к модели не обращается.
///
/// Формат — `docs/user/configuration.md`; `agent.default_model` указывает
/// на модель провайдера как `<провайдер>/<модель>`.
const smokeConfig = '''
agent:
  default_model: smoke/smoke-model
providers:
  smoke:
    kind: openai-compatible
    base_url: http://127.0.0.1:9/v1
    models:
      smoke-model:
        context_window: 8192
        max_output_tokens: 1024
''';

Future<String?> _runSmoke(
  List<String> command,
  String expectedVersion,
  Duration timeout,
  String home,
) async {
  final Process process;
  try {
    process = await Process.start(
      command.first,
      [...command.skip(1), 'serve', '--stdio'],
      environment: {'CODELAB_HOME': home},
    );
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
