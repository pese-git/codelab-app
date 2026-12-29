// Дублёр ssh -T без SSH-сервера. Локальный дочерний процесс переносит
// строки ACP между клиентом и тестовым агентом из remote_workspace_test.
// Папка существует только в модели агента. Попытка запустить процесс
// в ней завершится ещё до первой строки initialize.
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  final port = int.parse(args.single);
  final token = Platform.environment['CODELAB_AGENT_TOKEN']!;
  final socket = await WebSocket.connect(
    'ws://127.0.0.1:$port/acp',
    headers: {HttpHeaders.authorizationHeader: 'Bearer $token'},
  );
  final responses = socket.listen(stdout.writeln);
  try {
    await for (final line
        in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
      socket.add(line);
    }
  } finally {
    await socket.close();
    await responses.cancel();
  }
}
