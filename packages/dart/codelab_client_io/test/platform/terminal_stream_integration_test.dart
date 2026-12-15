// Поток терминала на настоящем процессе: `IoTerminalProcessRunner` через
// `AcpClientApplication` (задача 2.5 change `stream-background-job-output`;
// spec acp-terminal-client «Поток вывода и выхода терминала по запросу
// агента», сценарии «Терминал с потоком», «Многобайтный символ на границе
// чанков»; design.md D4).
//
// Задача 2.10e: сценарий «Неверные байты в потоке» — смещения без пропусков
// при нормализации вывода (красный, пока адаптер кладёт в буфер сырые байты).
// Синхронизация — по
// уведомлению `exit`, которое ждёт поток `FakeAcpTransport.sent`, с
// таймаутом тестового раннера; `Future.delayed` не используется (процесс
// сам выдерживает паузы между порциями вывода через `sleep`).
@TestOn('!windows')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_io/codelab_client_io.dart';
import 'package:test/test.dart';

const _session = SessionId('s1');
const _outputMethod = '_codelab/terminal/output';
const _exitMethod = '_codelab/terminal/exit';

void main() {
  late FakeAcpTransport fake;
  late AcpClientApplication app;
  late Directory cwd;

  setUp(() async {
    cwd = Directory.systemTemp.createTempSync('terminal_stream_');
    fake = FakeAcpTransport()
      ..initializeAgentCapabilities = const AgentCapabilities(
        meta: {
          'codelab': {
            'terminalEvents': {'version': 1},
          },
        },
      );
    app = AcpClientApplication(
      transport: FakeAcpTransport(),
      terminalProcessRunner: const IoTerminalProcessRunner(),
    );
    await app.connect(fake);
    final created = app.createSession(CreateSessionCommand(cwd: cwd.path));
    await Future<void>.delayed(Duration.zero);
    final request = fake.sentMessages.whereType<JsonRpcRequest>().last;
    fake.emitInbound(
      JsonRpcMessage.response(
        id: request.id,
        result: const NewSessionResponse(sessionId: _session).toJson(),
      ),
    );
    await created;
  });

  tearDown(() async {
    await app.dispose();
    cwd.deleteSync(recursive: true);
  });

  /// Агент просит терминал с потоком `s1` и ждёт `exit` процесса.
  Future<List<JsonRpcNotification>> runStreamed(
    String script, {
    int? outputByteLimit,
  }) async {
    final exited = fake.sent
        .where((m) => m is JsonRpcNotification && m.method == _exitMethod)
        .first;
    fake.emitInbound(
      JsonRpcMessage.request(
        id: const JsonRpcId.integer(7),
        method: terminalCreateMethod,
        params: CreateTerminalRequest(
          sessionId: _session,
          command: 'sh',
          args: ['-c', script],
          outputByteLimit: outputByteLimit,
          meta: const {
            'codelab': {
              'terminalEvents': {'stream': 's1'},
            },
          },
        ).toJson(),
      ),
    );
    await exited.timeout(const Duration(seconds: 5));
    return fake.sentMessages
        .whereType<JsonRpcNotification>()
        .where((n) => n.method.startsWith('_codelab/terminal/'))
        .toList();
  }

  List<Map<String, Object?>> outputs(List<JsonRpcNotification> stream) => [
    for (final n in stream)
      if (n.method == _outputMethod) (n.params! as Map).cast<String, Object?>(),
  ];

  test('поток без повторов: ответ раньше уведомлений, сумма текстов — '
      'вывод, один exit последним, outputBytes равен объёму', () async {
    final stream = await runStreamed('printf hello; sleep 0.1; printf world');

    final response = fake.sentMessages.whereType<JsonRpcResponse>().singleWhere(
      (r) => r.id == const JsonRpcId.integer(7),
    );
    expect((response.result! as Map).keys, ['terminalId']);
    expect(
      fake.sentMessages.indexOf(response),
      lessThan(fake.sentMessages.indexOf(stream.first)),
    );
    final out = outputs(stream);
    expect(out.map((o) => o['text']).join(), 'helloworld');
    var expected = 0;
    for (final o in out) {
      expect(o['stream'], 's1');
      expect(o['sessionId'], 's1');
      expect(o['offset'], expected, reason: 'повтор или пропуск смещения');
      expected += utf8.encode(o['text']! as String).length;
    }
    expect(expected, 10);
    expect(stream.where((n) => n.method == _exitMethod), hasLength(1));
    expect(stream.last.method, _exitMethod);
    final exit = (stream.last.params! as Map).cast<String, Object?>();
    expect(exit['outputBytes'], 10);
    expect((exit['exitStatus']! as Map)['exitCode'], 0);
  });

  test('символ ё, разрезанный между чанками пайпа: половина не уходит, '
      'outputBytes — 2', () async {
    final stream = await runStreamed(
      r"printf '\321'; sleep 0.2; printf '\221'",
    );

    final out = outputs(stream);
    expect(out.map((o) => o['text']).join(), 'ё');
    expect(out.any((o) => (o['text']! as String).contains('�')), isFalse);
    expect((stream.last.params! as Map)['outputBytes'], 2);
  });

  test('большой вывод: уведомления не больше 64 КиБ, без повторов, '
      'outputBytes равен объёму вывода', () async {
    const size = 300 * 1024;
    final stream = await runStreamed("head -c $size /dev/zero | tr '\\0' a");

    final out = outputs(stream);
    var expected = 0;
    for (final o in out) {
      expect(o['offset'], expected);
      final bytes = utf8.encode(o['text']! as String).length;
      expect(bytes, lessThanOrEqualTo(65536));
      expected += bytes;
    }
    expect(expected, size);
    expect((stream.last.params! as Map)['outputBytes'], size);
  });

  test('exit идёт после дочитывания: код выхода и последний output '
      'не теряются', () async {
    final stream = await runStreamed(r'printf tail; exit 3');

    expect(outputs(stream).map((o) => o['text']).join(), 'tail');
    expect(stream.last.method, _exitMethod);
    final exit = (stream.last.params! as Map).cast<String, Object?>();
    expect((exit['exitStatus']! as Map)['exitCode'], 3);
    expect(exit['outputBytes'], 4);
  });

  test('неверные байты в потоке (2.10e): смещения без пропусков, offset '
      'второго output — 6, outputBytes — 8', () async {
    // 61 FF 62 0A, пауза, 63 0A: FF заменяется U+FFFD (3 байта).
    final stream = await runStreamed(
      r"printf 'a\377b\n'; sleep 0.2; printf 'c\n'",
    );

    final out = outputs(stream);
    expect(out.map((o) => o['text']).join(), 'a\u{FFFD}b\nc\n');
    var expected = 0;
    for (final o in out) {
      expect(o['offset'], expected, reason: 'пропуск или повтор смещения');
      expected += utf8.encode(o['text']! as String).length;
    }
    expect(expected, 8);
    expect((stream.last.params! as Map)['outputBytes'], 8);
  });
}
