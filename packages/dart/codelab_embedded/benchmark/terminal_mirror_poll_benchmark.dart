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
// Режимы (`--mode=`):
//   poll   (по умолчанию) — запасной путь: клиент без `terminalEvents`, агент
//          опрашивает `terminal/output` (замер SEEO 5.5, Q8);
//   stream — рабочая пара: клиент объявляет `_meta.codelab.terminalEvents`
//          (`version: 1`), агент просит поток в `terminal/create`
//          (`outputSource: stream`), опроса `terminal/output` нет. Заглушка
//          клиента шлёт `_codelab/terminal/output` не чаще раза в 50 мс по
//          64 КиБ с курсора (как `TerminalOutputRegistry._streamStep` у
//          `AcpClientApplication`; change `stream-background-job-output`,
//          D4, задача 2.15). Окно замера — `polls * 5` секунд после первого
//          уведомления, чтобы числа сравнимы с режимом poll.
//
// Как использовать (критерий — AOT, как релиз Flutter):
//   fvm dart compile exe packages/dart/codelab_embedded/benchmark/terminal_mirror_poll_benchmark.dart -o <out>
//   <out> [--polls=3] [--mode=poll|stream]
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
  final modeArg =
      args
          .where((a) => a.startsWith('--mode='))
          .map((a) => a.substring('--mode='.length))
          .firstOrNull ??
      'poll';
  if (modeArg != 'poll' && modeArg != 'stream') {
    stderr.writeln('--mode must be poll or stream');
    exitCode = 64;
    return;
  }
  final stream = modeArg == 'stream';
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
      stream: stream,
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
        // Согласие на поток (D4): без него агент идёт опросом.
        if (stream)
          '_meta': {
            'codelab': {
              'terminalEvents': {'version': 1},
            },
          },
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
    if (stream) {
      // Первое уведомление — событием; затем окно замера длиной `polls * 5` с
      // (это интервал замера, а не синхронизация).
      await client.waitForNotifications(1).timeout(const Duration(seconds: 30));
      await Future<void>.delayed(Duration(seconds: polls * 5));
    } else {
      // Ждём `polls` опросов зеркала; ожидание — событием, не паузой.
      await client.waitForPolls(polls).timeout(const Duration(seconds: 60));
    }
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
      ..writeln('mode: $modeArg')
      ..writeln(
        'buffer_bytes: $_bufferBytes, polls: ${client.pollCount}, '
        'stream notifications: ${client.notifications.length}',
      )
      ..writeln('idle p50 (baseline): ${f(ms(at(idle, 0.5)))} ms')
      ..writeln('timer samples in window: ${window.length}')
      ..writeln(
        'window p50: ${f(ms(at(window, 0.5)))} ms, '
        'p99: ${f(ms(at(window, 0.99)))} ms, max: ${f(ms(window.last))} ms',
      )
      ..writeln(
        'samples later than 16 ms: ${window.where((v) => v > 16000).length}',
      );
    if (stream) {
      final work = [for (final n in client.notifications) n.to - n.from]
        ..sort();
      final sent = client.notifications.fold<int>(0, (a, n) => a + n.bytes);
      final around = [
        for (final n in client.notifications)
          [
            for (final s in lateness)
              if (s.$1 >= n.from && s.$1 <= n.to + 5000) s.$2,
          ].fold<int>(0, (a, b) => a > b ? a : b),
      ]..sort();
      stdout
        ..writeln('stream bytes sent: $sent')
        ..writeln(
          'stub tick (read+send): p50 ${f(ms(at(work, 0.5)))} ms, '
          'p99 ${f(ms(at(work, 0.99)))} ms, max ${f(ms(work.last))} ms',
        )
        ..writeln(
          'max timer lateness around tick: p50 ${f(ms(at(around, 0.5)))} ms, '
          'p99 ${f(ms(at(around, 0.99)))} ms, max ${f(ms(around.last))} ms',
        );
      // Откуда задержки: для каждой остановки цикла >16 мс — сколько прошло
      // от конца ближайшего прежнего тика заглушки до её начала. Малое число
      // — остановка вызвана обработкой уведомления агентом, большое — чем-то
      // не связанным с тиками (чтение вывода процесса и т. п.).
      final since = <int>[];
      for (final s in lateness) {
        if (s.$2 <= 16000 || s.$1 < windowStart || s.$1 > windowEnd) continue;
        final begin = s.$1 - s.$2;
        final prev = client.notifications
            .where((n) => n.to <= begin)
            .map((n) => begin - n.to)
            .fold<int>(1 << 60, (a, b) => a < b ? a : b);
        since.add(prev);
      }
      since.sort();
      if (since.isNotEmpty) {
        stdout.writeln(
          'stalls >16 ms: ${since.length}, start after last tick: '
          'p50 ${f(ms(at(since, 0.5)))} ms, max ${f(ms(since.last))} ms',
        );
      }
    }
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
  _Client(this._transport, this._launcher, {required this.stream}) {
    _transport.inbound.listen(_onMessage);
  }

  final AcpTransport _transport;
  final EmbeddedProcessLauncher _launcher;

  /// Режим `stream`: вместо ответов на опрос шлём `_codelab/terminal/output`.
  final bool stream;
  final _pending = <JsonRpcId, Completer<JsonRpcResponse>>{};
  var _next = 0;
  EmbeddedProcess? _process;
  final _chunks = <List<int>>[];
  var _held = 0;

  /// Сколько байт вывода получено всего и сколько уже отправлено потоком;
  /// `_chunks` держит хвост не больше [_bufferBytes] (позиции — в байтах).
  var _total = 0;
  var _sent = 0;
  String? _streamName;
  String? _sessionId;
  Timer? _tick;
  final _notifyWaiters = <(int, Completer<void>)>[];

  /// Уведомления потока: границы по часам замера (работа тика) и размер.
  final notifications = <({int from, int to, int bytes})>[];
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

  Future<void> waitForNotifications(int count) {
    if (notifications.length >= count) return Future.value();
    final done = Completer<void>();
    _notifyWaiters.add((count, done));
    return done.future;
  }

  Future<void> stopProcess() async {
    _tick?.cancel();
    await _process?.kill();
  }

  /// Один тик потока: до 64 КиБ с курсора, как `TerminalOutputRegistry._streamStep` клиента
  /// (при вытеснении буфера курсор прыгает вперёд — это пропуск `offset`).
  ///
  /// Нагрузка ASCII; разрез многобайтового символа на границе 64 КиБ и потеря
  /// ошибки отправки (unawaited) не обрабатываются.
  void _streamStep() {
    final name = _streamName;
    if (name == null) return;
    final from = _clock.elapsedMicroseconds;
    final held = _total - _held;
    var cursor = _sent < held ? held : _sent;
    final startOffset = cursor;
    final out = <int>[];
    var pos = held;
    for (final c in _chunks) {
      final end = pos + c.length;
      if (end > cursor && out.length < 65536) {
        final skip = cursor > pos ? cursor - pos : 0;
        final take = (c.length - skip).clamp(0, 65536 - out.length);
        out.addAll(c.sublist(skip, skip + take));
        cursor += take;
      }
      pos = end;
    }
    if (out.isEmpty) return;
    _sent = cursor;
    unawaited(
      _transport.send(
        JsonRpcMessage.notification(
          method: '_codelab/terminal/output',
          params: {
            'sessionId': _sessionId,
            'terminalId': 'term_1',
            'stream': name,
            'offset': startOffset,
            'text': utf8.decode(out, allowMalformed: true),
          },
        ),
      ),
    );
    notifications.add((
      from: from,
      to: _clock.elapsedMicroseconds,
      bytes: out.length,
    ));
    for (final (count, done) in List.of(_notifyWaiters)) {
      if (notifications.length >= count && !done.isCompleted) done.complete();
    }
  }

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
    _total += data.length;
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
        if (stream) {
          final meta = params['_meta'];
          final codelab = meta is Map ? meta['codelab'] : null;
          final events = codelab is Map ? codelab['terminalEvents'] : null;
          _streamName = events is Map ? events['stream'] as String? : null;
          _sessionId = params['sessionId'] as String?;
          if (_streamName == null) {
            throw StateError('stream mode: agent did not request a stream');
          }
          // Окно 50 мс — `defaultTerminalStreamInterval` клиента.
          _tick = Timer.periodic(
            const Duration(milliseconds: 50),
            (_) => _streamStep(),
          );
        }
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
