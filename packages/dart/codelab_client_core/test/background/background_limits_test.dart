// Красные тесты 1.12a change `stream-background-job-output`: пределы вывода
// модели B — хвост 64 Ki символов с `truncated`, сброс на пропуске, не больше
// 32 завершённых задач на сессию. Spec acp-client-kit «Вывод фоновых задач в
// клиенте» (раздел «Пределы»), сценарий «Предел завершённых задач»;
// design.md D17 («Пределы — числа STO», Q19, Q22).
//
// Красные до 1.13a: проектор не заполняет `ToolCallView.backgroundOutput`.

import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

import '../support/background_scenario.dart';

const _maxChars = 64 * 1024;

/// Строка вывода `line-00007\n` длиной 11 символов: короткие строки
/// позволяют проверить границу «первая неполная строка отбрасывается».
String _line(int n) => 'line-${n.toString().padLeft(5, '0')}\n';

void main() {
  scenario('хвост 65 536 символов: больше предела — суффикс по границе '
      'строки с truncated: true', (s) async {
    s.startLocalJob();
    final buffer = StringBuffer();
    var offset = 0;
    var next = 0;
    // Три уведомления по 5000 строк (55 000 байт, каждое меньше 64 КиБ).
    for (var chunk = 0; chunk < 3; chunk++) {
      final text = [for (var i = 0; i < 5000; i++) _line(next++)].join();
      s.agent.output(offset: offset, text: text);
      offset += text.length;
      buffer.write(text);
      await s.settle();
    }
    final full = buffer.toString();

    final view = s.output() as BackgroundJobOutputViewAvailable;
    expect(view.truncated, isTrue);
    expect(view.text.length, lessThanOrEqualTo(_maxChars));
    expect(
      view.text.length,
      greaterThan(_maxChars - 11),
      reason: 'отбрасывается не больше одной неполной строки',
    );
    expect(full.endsWith(view.text), isTrue, reason: 'это суффикс вывода');
    expect(
      full[full.length - view.text.length - 1],
      '\n',
      reason: 'хвост начинается с начала строки: неполная первая отброшена',
    );
    expect(view.text, endsWith(_line(14999)));
  });

  scenario('ровно 65 536 символов: не усечено', (s) async {
    s.startLocalJob();
    // 32 768 строк `x\n` по 2 символа; двумя уведомлениями по 16 384 строки.
    final half = 'x\n' * 16384;
    s.agent.output(offset: 0, text: half);
    s.agent.output(offset: half.length, text: half);
    await s.settle();

    final view = s.output() as BackgroundJobOutputViewAvailable;
    expect(view.text.length, _maxChars);
    expect(view.truncated, isFalse);
  });

  scenario('truncated остаётся после обрезки, пока вывод продолжается', (
    s,
  ) async {
    s.startLocalJob();
    final big = 'z' * 60000 + '\n';
    s.agent.output(offset: 0, text: big);
    s.agent.output(offset: big.length, text: big);
    await s.settle();
    expect((s.output() as BackgroundJobOutputViewAvailable).truncated, isTrue);

    s.agent.output(offset: big.length * 2, text: 'tail\n');
    await s.settle();

    final view = s.output() as BackgroundJobOutputViewAvailable;
    expect(view.truncated, isTrue);
    expect(view.text, endsWith('tail\n'));
    expect(view.text.length, lessThanOrEqualTo(_maxChars));
  });

  scenario('пропуск по offset сбрасывает текст: до пропуска показ не '
      'сохраняется, «Earlier output omitted» — флаг truncated (Q19)', (
    s,
  ) async {
    s.startLocalJob();
    s.agent.output(offset: 0, text: 'before\n');
    await s.settle();

    s.agent.output(offset: 1000, text: 'after\n');
    await s.settle();

    expect(
      s.output(),
      const BackgroundJobOutputView.available(
        text: 'after\n',
        truncated: true,
        status: TerminalStatusView.running(),
      ),
    );
    // Собственного маркера пропуска в тексте нет: форма как у карточки STO.
    expect(s.text(), isNot(contains('omitted')));
  });

  scenario('пропуск после выхода агента не применяется: exit не снимает '
      'truncated и не стирает текст', (s) async {
    s.startLocalJob();
    s.agent.output(offset: 0, text: 'a\n');
    s.agent.output(offset: 500, text: 'b\n');
    s.agent.exit(state: 'exited', exitCode: 0);
    await s.settle();

    expect(
      s.output(),
      const BackgroundJobOutputView.available(
        text: 'b\n',
        truncated: true,
        status: TerminalStatusView.exited(exitCode: 0),
      ),
    );
  });

  scenario('предел завершённых задач: 33-я вытесняет самую раннюю, её '
      'вызов становится unavailable, остальные 32 сохранены', (s) async {
    for (var i = 1; i <= 33; i++) {
      s.startLocalJob(id: 'c$i', jobId: 'j$i');
      s.agent.output(
        toolCallId: 'c$i',
        jobId: 'j$i',
        offset: 0,
        text: 'out$i\n',
      );
      s.agent.exit(toolCallId: 'c$i', jobId: 'j$i', outputBytes: 0);
    }
    await s.settle();

    expect(s.output('c1'), const BackgroundJobOutputView.unavailable());
    expect(s.call('c1')!.canStopBackground, isFalse);
    for (var i = 2; i <= 33; i++) {
      expect(
        s.output('c$i'),
        BackgroundJobOutputView.available(
          text: 'out$i\n',
          truncated: false,
          status: const TerminalStatusView.exited(exitCode: 0),
        ),
        reason: 'задача $i',
      );
    }
  });

  scenario('предел считает только завершённые: 40 работающих задач '
      'сохраняют вывод', (s) async {
    for (var i = 1; i <= 40; i++) {
      s.startLocalJob(id: 'c$i', jobId: 'j$i');
      s.agent.output(
        toolCallId: 'c$i',
        jobId: 'j$i',
        offset: 0,
        text: 'out$i\n',
      );
    }
    await s.settle();

    for (var i = 1; i <= 40; i++) {
      expect(s.text('c$i'), 'out$i\n', reason: 'задача $i');
    }
  });

  scenario('вытесненная задача больше не принимает уведомления: output и '
      'повторный exit не воскрешают представление', (s) async {
    for (var i = 1; i <= 33; i++) {
      s.startLocalJob(id: 'c$i', jobId: 'j$i');
      s.agent.output(
        toolCallId: 'c$i',
        jobId: 'j$i',
        offset: 0,
        text: 'out$i\n',
      );
      s.agent.exit(toolCallId: 'c$i', jobId: 'j$i');
    }
    await s.settle();
    final revision = s.session.current.revision;

    s.agent.output(toolCallId: 'c1', jobId: 'j1', offset: 5, text: 'late\n');
    await s.settle();

    expect(s.output('c1'), const BackgroundJobOutputView.unavailable());
    expect(s.session.current.revision, revision);
  });
}
