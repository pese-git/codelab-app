// Ручной замер памяти колец вывода фоновых задач: 8 колец `JobOutputSink` по
// 1 МиБ, в каждое - 4 МиБ одинаковых строк длиной 2, 8 и 100 байт; печатается
// прирост RSS процесса после сборки мусора, одна строка на длину строки.
// Не запускается в CI; нужен для проверки, что кольцо стоит порядка
// `buffer_bytes`, а не десятков `buffer_bytes` на коротких строках
// (design.md change `bound-background-job-memory`, D9, задачи 1.1 и 1.10).
//
//   fvm dart run tool/job_output_memory.dart            # JIT, все длины
//   fvm dart compile exe tool/job_output_memory.dart -o /tmp/job_output_memory
//   /tmp/job_output_memory                              # AOT, все длины
//   fvm dart run tool/job_output_memory.dart --len=2    # одна длина
//
// Каждая длина идёт в отдельном процессе (так память одной длины не
// маскируется кучей, уже выросшей от предыдущей). RSS включает запас кучи
// сборщика мусора, поэтому число на кольцо - верхняя оценка.
// ignore_for_file: avoid_print
import 'dart:io';
import 'dart:typed_data';

import 'package:codelab_agent_core/src/jobs/job_output_sink.dart';
import 'package:codelab_agent_core/src/util/clock.dart';

const _rings = 8;
const _ringBytes = 1 << 20;
const _perRing = 4 << 20;
const _chunkBytes = 64 << 10;
const _lengths = [2, 8, 100];

Future<void> main(List<String> args) async {
  final single = args
      .where((a) => a.startsWith('--len='))
      .map((a) => int.parse(a.substring('--len='.length)))
      .firstOrNull;
  if (single != null) {
    await _measure(single);
    return;
  }
  // JIT: `dart <скрипт> --len=N`; AOT: сам исполняемый файл `<exe> --len=N`.
  final jit = Platform.script.path.endsWith('.dart');
  for (final length in _lengths) {
    final result = await Process.run(Platform.resolvedExecutable, [
      if (jit) Platform.script.toFilePath(),
      '--len=$length',
    ]);
    stdout.write(result.stdout);
    stderr.write(result.stderr);
  }
}

/// Строка заданной длины в байтах: `y\n`, `xxxxxx\n`, ... (с переводом).
String _line(int length) => '${'x' * (length - 1)}\n';

/// Давление на кучу: несколько циклов выделения и сброса, чтобы сборщик
/// мусора отдал недостижимое до замера RSS.
void _churn() {
  for (var round = 0; round < 4; round++) {
    for (var i = 0; i < 32; i++) {
      Uint8List(4 << 20)[0] = 1;
    }
  }
}

Future<void> _measure(int length) async {
  _churn();
  await Future<void>.delayed(const Duration(milliseconds: 50));
  final before = ProcessInfo.currentRss;
  final line = _line(length);
  final chunk = line * (_chunkBytes ~/ line.length);
  final sinks = [
    for (var i = 0; i < _rings; i++)
      JobOutputSink(clock: const SystemClock(), bufferBytes: _ringBytes),
  ];
  for (final sink in sinks) {
    for (var fed = 0; fed < _perRing; fed += chunk.length) {
      sink.add(chunk);
    }
    sink.finish();
  }
  _churn();
  await Future<void>.delayed(const Duration(milliseconds: 50));
  final after = ProcessInfo.currentRss;
  final delta = (after - before) / (1 << 20);
  final perRing = delta / _rings;
  // Ссылки на кольца живы до печати: сборщик их не уберёт раньше замера.
  final total = sinks.fold<int>(0, (sum, s) => sum + s.total);
  print(
    'line=${length}B rings=$_rings ring=1MiB fed=4MiB/ring '
    'rss_delta=${delta.toStringAsFixed(1)}MiB '
    'per_ring=${perRing.toStringAsFixed(1)}MiB total=$total',
  );
}
