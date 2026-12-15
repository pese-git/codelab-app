// Снимок вывода терминала строится из ограниченного хвоста
// `TerminalProcessHandle.outputTail`, а не из полного `output` (change
// `show-terminal-output-in-tool-call`, задача 9.5; acp-terminal-client
// «Ограниченное чтение хвоста вывода terminal-процесса» — «Большой буфер без
// outputByteLimit», «Трёхбайтовые символы не ломают выравнивание по строке»;
// «Снимок вывода встроенного терминала» — «Хвост большого вывода»;
// design.md D5, D6).
//
// Красный тест: нужны (а) `outputTail` в порту, (б) константа
// `terminalOutputReadLimit`, (в) в `ManualTerminalHandle`
// (`terminal_output_harness.dart`) счётчик чтений `outputReads` и
// `lastTailMaxBytes` — последний `maxBytes`, переданный `outputTail`
// (всё это — 9.2/9.6). Порядок событий задаёт тест, время не ждётся.

import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

import 'terminal_output_harness.dart';

const _term1 = TerminalId('term-1');
const _mib = 1024 * 1024;

/// Процесс без `outputByteLimit`, чей `outputTail` возвращает заданный ответ:
/// проверка, что `cut` порта попадает в `truncated` снимка независимо от
/// `truncated` самого процесса и обрезки `terminalOutputTail`.
final class _CutTailHandle implements TerminalProcessHandle {
  final _changes = StreamController<void>.broadcast();

  @override
  String get output => 'x\n';

  @override
  ({String text, bool cut}) outputTail(int maxBytes) =>
      (text: 'x\n', cut: true);

  /// Фейк без потока терминала: `outputSince` не читается (задачи 2.2a, 2.10e).
  @override
  ({int from, int to, String text, int total}) outputSince(
    int offset,
    int maxBytes,
  ) => (from: offset, to: offset, text: '', total: 0);

  @override
  bool get truncated => false;

  @override
  TerminalProcessState get state => const TerminalProcessState.running();

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<TerminalProcessState> waitForExit() =>
      Completer<TerminalProcessState>().future;

  @override
  Future<void> kill() async {}

  void signal() => _changes.add(null);
}

void main() {
  late ManualTerminalHandle handle;
  late TerminalHarness h;

  Future<void> start(TerminalProcessHandle process) async {
    h = await TerminalHarness.start(runner: QueueTerminalRunner([process]));
    await h.createTerminal(1);
  }

  tearDown(() => h.dispose());

  String line(int i) => 'L${i.toString().padLeft(5, '0')}'.padRight(79, '.');

  group('large output without outputByteLimit', () {
    setUp(() async {
      handle = ManualTerminalHandle();
      await start(handle);
    });

    test('1 MiB in lines of 80: the snapshot is a tail of at most 65 536 '
        'characters from a line start; output is not read, outputTail gets '
        'terminalOutputReadLimit', () async {
      const lines = _mib ~/ 80;
      for (var i = 0; i < lines; i++) {
        handle.append('${line(i)}\n');
      }
      await pump();

      final snapshot = h.session.terminals[_term1]!;
      expect(snapshot.text.length, lessThanOrEqualTo(65536));
      expect(snapshot.text.length, greaterThan(0));
      expect(snapshot.truncated, isTrue);
      expect(snapshot.text, endsWith('${line(lines - 1)}\n'));
      final kept = snapshot.text.split('\n')..removeLast();
      expect(kept.every((l) => l.length == 79 && l.startsWith('L')), isTrue);
      // O(N)-чтение полного буфера в окне склейки — то, что устраняет раздел 9.
      expect(handle.outputReads, 0);
      expect(handle.lastTailMaxBytes, terminalOutputReadLimit);
      expect(handle.lastTailMaxBytes, 262144);
    });

    test('terminal/output still answers with the whole output and '
        'truncated: false', () async {
      const lines = _mib ~/ 80;
      for (var i = 0; i < lines; i++) {
        handle.append('${line(i)}\n');
      }
      await pump();

      await h.terminalRequest(2, terminalOutputMethod, 'term-1');

      final response = h.responseTo(2)!;
      expect(response.error, isNull);
      final body = TerminalOutputResponse.fromJson(response.result);
      expect(body.output.length, lines * 80);
      expect(body.output, startsWith(line(0)));
      expect(body.truncated, isFalse);
    });

    test('300 000 three-byte characters in lines of 40: at most 65 536 '
        'characters from a line start, truncated: true (choice of 4x, '
        'D6)', () async {
      final unit = '€' * 40;
      for (var i = 0; i < 300000 ~/ 40; i++) {
        handle.append('$unit\n');
      }
      await pump();

      final snapshot = h.session.terminals[_term1]!;
      expect(snapshot.text.length, lessThanOrEqualTo(65536));
      expect(snapshot.text.length, greaterThan(0));
      expect(snapshot.truncated, isTrue);
      final kept = snapshot.text.split('\n')..removeLast();
      expect(kept.every((l) => l == unit), isTrue);
      expect(snapshot.text, endsWith('$unit\n'));
      expect(handle.outputReads, 0);
    });
  });

  test('outputTail.cut: true with handle.truncated: false and a text the '
      'tail limit does not cut gives truncated: true', () async {
    final cutHandle = _CutTailHandle();
    await start(cutHandle);

    cutHandle.signal();
    await pump();

    final snapshot = h.session.terminals[_term1]!;
    expect(snapshot.text, 'x\n');
    expect(snapshot.truncated, isTrue);
  });
}
