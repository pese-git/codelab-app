// Красный тест 1.12a change `stream-background-job-output`: очистка вывода
// фоновой задачи — одно правило STO в потоковой форме. Spec acp-client-kit
// «Вывод фоновых задач в клиенте» (раздел «Текст»), сценарии «Возврат каретки
// и последовательность на границе уведомлений» и «Управляющие символы и
// секреты без маскирования»; design.md D20 («Критерий эквивалентности»).
//
// Свойство: для уведомлений одной задачи без пропуска текст представления
// равен `terminalDisplayText` от конкатенации их текстов, как бы поток ни был
// разбит на уведомления; незавершённая на конце уведомления последовательность
// удерживается и не показывается. Разбиения — все одиночные, поэлементные и
// заданные зерном случайные (детерминированно, без времени).
//
// Красный до 1.13a: проектор не заполняет `ToolCallView.backgroundOutput`.

import 'dart:convert';
import 'dart:math';

import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:codelab_client_core/src/transcript/terminal_text.dart'
    show terminalDisplayText;
import 'package:test/test.dart';

import '../support/background_agent.dart';
import '../support/background_scenario.dart';

/// Строки без незавершённого хвоста: каждая полная, поэтому результат
/// обязан совпасть с очисткой целого (иначе по D20 хвост удерживается).
const _corpus = <String, String>{
  'простые строки': 'plain\nlines\n',
  'индикатор прогресса': '10%\r50%\r100%\ndone\n',
  'CRLF': 'a\r\nb\r\n',
  'перезапись строки': 'abcdef\rxy\n',
  'возврат каретки в конце': 'line1\nabc\r',
  'бэкспейс': 'x\bYz\nab\b\bQ\n',
  'вращающийся индикатор': '|\r/\r-\r\\\rdone\n',
  'SGR-цвета': '\u001b[31mred\u001b[0m ok\n',
  'OSC с BEL': '\u001b]0;title\u0007after\n',
  'OSC 52 с ST': '$secretLine\n\u001b]52;c;SGVsbG8=\u001b\\rest\n',
  'OSC 8 и движение курсора':
      '\u001b]8;;http://evil.example\u001b\\click\u001b]8;;\u001b\\'
      '\u001b[2J\u001b[H done\n',
  'двухсимвольный ESC': 'x\u001b=y\u001b>z\n',
  'bidi': 'a\u202Eb\u2066c\u2069d\u202Ae\n',
  'C0, DEL, C1': 'a\u0000b\u0007c\u007fd\u009be\tf\ng\n',
  'юникод и суррогаты': 'ёж 😀 日本\n😀\r😁x\n',
};

/// Символы, которых в тексте представления быть не должно (D20): C0 кроме
/// `\t` и `\n`, DEL, C1, bidi.
final _forbidden = RegExp(
  '[\u0000-\u0008\u000B-\u001F\u007F-\u009F\u202A-\u202E\u2066-\u2069]',
);

/// Разбивает [raw] на куски по границам рун (суррогатная пара не рвётся:
/// `utf8.encode` заменил бы половину пары, и смещения разошлись бы).
List<String> _split(String raw, List<int> cuts) {
  final runes = raw.runes.toList();
  final points = [
    0,
    ...cuts.where((c) => c > 0 && c < runes.length),
    runes.length,
  ]..sort();
  final unique = points.toSet().toList()..sort();
  return [
    for (var i = 0; i + 1 < unique.length; i++)
      String.fromCharCodes(runes.sublist(unique[i], unique[i + 1])),
  ];
}

void main() {
  for (final MapEntry(key: name, value: raw) in _corpus.entries) {
    final runeCount = raw.runes.length;
    scenario('очистка потока равна terminalDisplayText конкатенации при любом '
        'разбиении: $name', (s) async {
      final expected = terminalDisplayText(raw);
      final random = Random(name.hashCode);
      final splits = <List<int>>[
        const [],
        for (var cut = 1; cut < runeCount; cut++) [cut],
        [for (var cut = 1; cut < runeCount; cut++) cut],
        for (var i = 0; i < 12; i++)
          [
            for (var j = 0; j < 1 + random.nextInt(4); j++)
              random.nextInt(runeCount),
          ],
      ];

      var n = 0;
      for (final cuts in splits) {
        n++;
        final call = 'c$n';
        final job = 'j$n';
        s.startLocalJob(id: call, jobId: job);
        var offset = 0;
        final chunks = _split(raw, cuts);
        for (final chunk in chunks) {
          s.agent.output(
            toolCallId: call,
            jobId: job,
            offset: offset,
            text: chunk,
          );
          offset += utf8.encode(chunk).length;
          await s.settle();
          // Промежуточный текст не содержит запрещённых символов и обрывков
          // последовательностей, как бы ни легла граница (D20).
          expect(
            s.text(call).contains(_forbidden),
            isFalse,
            reason: 'разбиение $chunks: промежуточный текст «${s.text(call)}»',
          );
        }

        expect(
          s.output(call),
          BackgroundJobOutputView.available(
            text: expected,
            truncated: false,
            status: const TerminalStatusView.running(),
          ),
          reason: 'разбиение ${jsonEncode(chunks)}',
        );
      }
    });
  }

  scenario('граница уведомления: «10%\\r», «50%\\r100%\\n ESC]0;ti», '
      '«tle BEL done\\n» — последовательность удерживается и не мигает', (
    s,
  ) async {
    s.startLocalJob();
    const first = '10%\r';
    const second = '50%\r100%\n\u001b]0;ti';
    const third = 'tle\u0007done\n';

    s.agent.output(offset: 0, text: first);
    await s.settle();
    expect(s.text(), '10%');

    s.agent.output(offset: utf8.encode(first).length, text: second);
    await s.settle();
    expect(s.text(), '100%\n', reason: 'ESC ]0;ti ещё не завершена');

    s.agent.output(offset: utf8.encode(first + second).length, text: third);
    await s.settle();
    expect(s.text(), '100%\ndone\n');
    expect(s.text(), terminalDisplayText(first + second + third));
  });

  scenario('\\r в конце одного уведомления и \\n в начале следующего дают '
      'один перевод строки', (s) async {
    s.startLocalJob();

    s.agent.output(offset: 0, text: 'abc\r');
    s.agent.output(offset: 4, text: '\nnext\n');
    await s.settle();

    expect(s.text(), 'abc\nnext\n');
  });

  scenario('строка с токеном и OSC 52 в одном потоке: токен как есть, '
      'последовательности и U+202E нет, offset следующего уведомления '
      'принимается без пропуска, диагностика без текста', (s) async {
    s.startLocalJob();
    const osc52 = '\u001b]52;c;SGVsbG8=\u0007';
    const raw = '$secretLine\n$osc52\u202E';
    s.agent.logger.entries.clear();

    s.agent.output(offset: 0, text: raw);
    // Смещения считаются по исходным байтам, а не по очищенному тексту.
    s.agent.output(offset: utf8.encode(raw).length, text: 'next\n');
    await s.settle();

    expect(s.text(), '$secretLine\nnext\n');
    expect(
      (s.output() as BackgroundJobOutputViewAvailable).truncated,
      isFalse,
      reason: 'очистка не сдвигает offset',
    );
    for (final entry in s.agent.logger.entries) {
      expect('${entry.event}${entry.context}', isNot(contains('abc123')));
    }
  });

  scenario('токены не маскируются: SecretRedactor к выводу не применяется '
      '(Q13)', (s) async {
    s.startLocalJob();

    s.agent.output(offset: 0, text: 'token=sk-live-0123456789abcdef\n');
    await s.settle();

    expect(s.text(), 'token=sk-live-0123456789abcdef\n');
  });

  scenario('пропуск сбрасывает состояние очистки: остаток OSC после '
      'пропуска не склеивается с началом до него и не проглатывает текст', (
    s,
  ) async {
    s.startLocalJob();
    s.agent.output(offset: 0, text: 'a\u001b]52;c;SG');
    await s.settle();
    expect(s.text(), 'a');

    // Байты 14..99 потеряны; `VsbG8=` — середина прежней последовательности.
    s.agent.output(offset: 100, text: 'VsbG8=\u0007z\n');
    await s.settle();

    expect(
      s.output(),
      const BackgroundJobOutputView.available(
        text: 'VsbG8=z\n',
        truncated: true,
        status: TerminalStatusView.running(),
      ),
    );
  });
}
