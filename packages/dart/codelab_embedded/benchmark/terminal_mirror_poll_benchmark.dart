// Замер Q8: задержка цикла событий на опросе `terminal/output` зеркалом
// фоновой задачи встроенного агента (design.md change
// `show-embedded-exec-output`, D8, «Риски», задача 5.5, вопрос Q8).
//
// НЕ В CI: замер ручной, на разработческой машине (как
// `stream_latency_benchmark.dart`); в `melos run check` и в тесты не входит.
//
// Почему: при `execThroughClient` фоновая задача живёт в терминале клиента, а
// агент раз в `jobs.poll_interval` (5 с по умолчанию) просит `terminal/output`.
// Ответ несёт буфер терминала до `jobs.buffer_bytes` (1 МиБ) в JSON, и всё это
// в одном isolate с UI. Решение Q8 («оставить 5 с и 1 МиБ или уменьшить буфер»)
// принимается по числам.
//
// Что мерит: настоящий встроенный агент (`scriptedEmbeddedAgentOpener`,
// `execThroughClient: true`, клиент без `_meta.codelab.background`, поэтому
// запасной путь опросом), настоящий процесс с непрерывным выводом
// (`hostProcessLauncher`, `yes`) и кадровый клиент, который держит последний
// 1 МиБ вывода и отвечает на `terminal/output` строкой этого размера. Таймер в
// 1 мс в том же isolate показывает, насколько позже срока он срабатывает.
//
// Ограничение: клиент здесь — заглушка, а не `TerminalProcessRunner` из
// `codelab_client_io` (мост от клиентских пакетов не зависит). Стоимость
// накопления буфера и сборки ответа у настоящего раннера может отличаться;
// число замеряет агентскую сторону опроса, проводку пары и заглушку клиента.
//
// Как использовать (критерий — AOT, как релиз Flutter):
//   fvm dart compile exe packages/dart/codelab_embedded/benchmark/terminal_mirror_poll_benchmark.dart -o <out>
//   <out> [--polls=3]
// либо `fvm dart run .../terminal_mirror_poll_benchmark.dart` (JIT, справочно).
// Занимает около `polls * 5` секунд. Только POSIX (`yes`, `sh`).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart' show localHostPaths;
import 'package:codelab_embedded/codelab_embedded.dart';
import 'package:codelab_embedded/io.dart';
import 'package:codelab_embedded/testing.dart';

/// Предел буфера терминала клиента: `jobs.buffer_bytes` по умолчанию.
const _bufferBytes = 1048576;

Future<void> main(List<String> args) async {
  final polls =
      int.tryParse(
        args
                .where((a) => a.startsWith('--polls='))
                .map((a) => a.substring('--polls='.length))
                .firstOrNull ??
            '3',
      ) ??
      0;
  if (polls < 1) {
    stderr.writeln('--polls must be an integer >= 1');
    exitCode = 64;
    return;
  }
  final temp = Directory.systemTemp.createTempSync('codelab_mirror_poll_');
  EmbeddedAgent? agent;
  _Client? client;
  try {
    final project = Directory('${temp.path}/project')..createSync();
    final opener = scriptedEmbeddedAgentOpener(
      llm: {
        'steps': [
          {
            'reply': [
              {
                'toolCall': {
                  'id': 'call_bg',
                  'name': 'exec',
                  'arguments': {
                    'command': 'yes xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx',
                    'run_in_background': true,
                  },
                },
              },
            ],
          },
          {
            'reply': [
              {'text': 'started'},
            ],
          },
        ],
      },
      codelabHome: '${temp.path}/home',
      permissionMode: 'bypass',
      execThroughClient: true,
      logger: const _SilentLogger(),
    );
    agent = await opener(cwd: project.path, hostProfile: 'embedded-cli');
    client = _Client(
      agent.clientTransport,
      hostProcessLauncher(
        environment: Platform.environment,
        hostPaths: localHostPaths,
      ),
    );
    await client.start();

    // Таймер ставится заново на каждом срабатывании (как в
    // `stream_latency_benchmark.dart`): нужен сдвиг сверх 1 мс.
    final lateness = <(int at, int late)>[]; // микросекунды от старта
    final clock = Stopwatch()..start();
    var sampling = true;
    void arm() {
      final armedAt = clock.elapsedMicroseconds;
      Timer(const Duration(milliseconds: 1), () {
        final now = clock.elapsedMicroseconds;
        final late = now - armedAt - 1000;
        lateness.add((now, late < 0 ? 0 : late));
        if (sampling) arm();
      });
    }

    arm();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final idle = [for (final s in lateness) s.$2]..sort();
    lateness.clear();

    await client.call('initialize', {
      'protocolVersion': 1,
      'clientCapabilities': {
        'fs': {'readTextFile': true, 'writeTextFile': true},
        'terminal': true,
      },
    });
    final created = await client.call('session/new', {
      'cwd': project.path,
      'mcpServers': <Object?>[],
    });
    final windowStart = clock.elapsedMicroseconds;
    await client.call('session/prompt', {
      'sessionId': created['sessionId'],
      'prompt': [
        {'type': 'text', 'text': 'go'},
      ],
    });
    // Ждём `polls` опросов зеркала; ожидание — событием, не паузой.
    await client.waitForPolls(polls).timeout(const Duration(seconds: 60));
    // Таймеры, задержанные последним опросом, срабатывают уже после ответа:
    // даём им 100 мс, иначе задержка последнего опроса не попадёт в числа.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final windowEnd = clock.elapsedMicroseconds;
    sampling = false;

    final window = [
      for (final s in lateness)
        if (s.$1 >= windowStart && s.$1 <= windowEnd) s.$2,
    ]..sort();
    int at(List<int> v, double q) => v[((v.length - 1) * q).round()];
    double ms(int us) => us / 1000;
    String f(num v) => v.toStringAsFixed(3);

    stdout
      ..writeln(
        'build: ${const bool.fromEnvironment('dart.vm.product') ? 'AOT (product)' : 'JIT'}',
      )
      ..writeln('os: ${Platform.operatingSystem} ${Platform.version}')
      ..writeln('buffer_bytes: $_bufferBytes, polls: ${client.pollCount}')
      ..writeln('idle p50 (baseline): ${f(ms(at(idle, 0.5)))} ms')
      ..writeln('timer samples in window: ${window.length}')
      ..writeln(
        'window p50: ${f(ms(at(window, 0.5)))} ms, '
        'p99: ${f(ms(at(window, 0.99)))} ms, max: ${f(ms(window.last))} ms',
      );
    for (var i = 0; i < client.polls.length; i++) {
      final p = client.polls[i];
      // Худшая задержка таймера, попавшая в окно опроса (запрос -> ответ + 50 мс).
      final during = [
        for (final s in lateness)
          if (s.$1 >= p.from && s.$1 <= p.to + 50000) s.$2,
      ];
      during.sort();
      stdout.writeln(
        'poll ${i + 1}: response ${p.bytes} bytes, '
        'handler ${f(ms(p.to - p.from))} ms, '
        'max timer lateness around poll '
        '${during.isEmpty ? 'n/a' : f(ms(during.last))} ms',
      );
    }
  } finally {
    await client?.stopProcess();
    await agent?.dispose();
    temp.deleteSync(recursive: true);
  }
}

/// Кадровый клиент: `terminal/*` обслуживает настоящим процессом хоста и
/// буфером последних [_bufferBytes] байт.
final class _Client {
  _Client(this._transport, this._launcher) {
    _transport.inbound.listen(_onMessage);
  }

  final AcpTransport _transport;
  final EmbeddedProcessLauncher _launcher;
  final _pending = <JsonRpcId, Completer<JsonRpcResponse>>{};
  var _next = 0;
  EmbeddedProcess? _process;
  final _chunks = <List<int>>[];
  var _held = 0;
  final _pollWaiters = <(int, Completer<void>)>[];

  /// Опросы `terminal/output`: границы по часам замера и размер ответа.
  final polls = <({int from, int to, int bytes})>[];
  final _clock = Stopwatch()..start();

  int get pollCount => polls.length;

  Future<void> start() => _transport.start();

  Future<void> waitForPolls(int count) {
    if (polls.length >= count) return Future.value();
    final done = Completer<void>();
    _pollWaiters.add((count, done));
    return done.future;
  }

  Future<void> stopProcess() async => _process?.kill();

  Future<Map<String, Object?>> call(String method, Object? params) async {
    final id = JsonRpcId.integer(_next++);
    final done = _pending[id] = Completer<JsonRpcResponse>();
    await _transport.send(
      JsonRpcMessage.request(id: id, method: method, params: params),
    );
    final response = await done.future.timeout(const Duration(seconds: 30));
    if (response.error case final error?) {
      throw StateError('$method: ${error.message}');
    }
    return (response.result as Map<String, Object?>?) ?? const {};
  }

  void _onMessage(JsonRpcMessage m) {
    switch (m) {
      case JsonRpcResponse():
        _pending.remove(m.id)?.complete(m);
      case JsonRpcRequest():
        unawaited(_answer(m));
      default:
    }
  }

  void _hold(List<int> data) {
    _chunks.add(data);
    _held += data.length;
    while (_held > _bufferBytes && _chunks.length > 1) {
      _held -= _chunks.removeAt(0).length;
    }
  }

  Future<void> _answer(JsonRpcRequest r) async {
    final params = (r.params as Map?)?.cast<String, Object?>() ?? const {};
    Object? result;
    switch (r.method) {
      case 'terminal/create':
        final process = _process = await _launcher.start(
          command: params['command']! as String,
          args: [...?(params['args'] as List?)?.cast<String>()],
          cwd: params['cwd']! as String,
        );
        process.stdout.listen(_hold);
        process.stderr.listen((_) {});
        result = {'terminalId': 'term_1'};
      case 'terminal/output':
        final from = _clock.elapsedMicroseconds;
        final bytes = [for (final c in _chunks) ...c];
        final output = utf8.decode(bytes, allowMalformed: true);
        result = {'output': output, 'truncated': true};
        polls.add((
          from: from,
          to: _clock.elapsedMicroseconds,
          bytes: bytes.length,
        ));
        for (final (count, done) in List.of(_pollWaiters)) {
          if (polls.length >= count && !done.isCompleted) done.complete();
        }
      case 'terminal/wait_for_exit':
        result = {'exitCode': await _process!.exitCode};
      case 'terminal/kill':
        await _process?.kill();
        result = <String, Object?>{};
      case 'terminal/release':
        result = <String, Object?>{};
      default:
        await _transport.send(
          JsonRpcMessage.response(
            id: r.id,
            error: JsonRpcError(code: -32601, message: 'no handler'),
          ),
        );
        return;
    }
    try {
      await _transport.send(JsonRpcMessage.response(id: r.id, result: result));
    } on AcpTransportException {
      // Поздний ответ после закрытия пары: отправлять некому.
    }
  }
}

final class _SilentLogger implements Logger {
  const _SilentLogger();

  @override
  bool isEnabled(LogLevel level) => false;

  @override
  void log(
    LogLevel level,
    String event, {
    Map<String, Object?> fields = const {},
    Object? error,
    StackTrace? stack,
  }) {}
}
