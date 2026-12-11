// Красные тесты задачи 5.1 change `show-terminal-output-in-tool-call`: spec
// agent-workbench-ui «Вывод терминала в строке вызова», design.md D9.
// Вынесены в отдельный файл, чтобы отсутствующий пока API
// (`CodeLabToolCallRow.terminals`, `CodeLabToolCallTerminal`,
// `CodeLabToolCallTile.terminalOutputKey`) не ломал компиляцию соседних
// тестов; при реализации (задача 5.2) файл можно оставить как есть.
//
// Границы: кит не разбирает ACP и не локализует. Заголовок состояния
// («Running», «Exited with code 2», «Output unavailable»), пометку обрезки и
// строки текста собирает маппер app и передаёт готовыми; кит решает только,
// что показывать в свёрнутом и раскрытом виде и как вести прокрутку.

import 'package:codelab_ui/codelab_ui.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';

/// Строки с уникальными метками, чтобы `textContaining` не путал соседние.
List<String> _lines(int count, {String prefix = 'out'}) => [
  for (var i = 1; i <= count; i++) '$prefix #${i.toString().padLeft(3, '0')}',
];

String _mark(int i, {String prefix = 'out'}) =>
    '$prefix #${i.toString().padLeft(3, '0')}';

CodeLabToolCallRow _row({
  List<CodeLabToolCallTerminal> terminals = const [],
  CodeLabToolCallStatus status = CodeLabToolCallStatus.running,
}) => CodeLabToolCallRow(
  id: 'call_1',
  status: status,
  label: 'Run',
  detail: 'make build',
  terminals: terminals,
);

CodeLabToolCallTerminal _terminal({
  String title = 'Running',
  String? note,
  List<String> lines = const [],
  bool running = true,
}) => CodeLabToolCallTerminal(
  title: title,
  note: note,
  lines: lines,
  running: running,
);

Widget _tile(
  CodeLabToolCallRow row, {
  bool expanded = false,
  ValueChanged<bool>? onToggle,
  double width = 700,
}) => FluentApp(
  home: Center(
    child: SizedBox(
      width: width,
      height: 800,
      child: SingleChildScrollView(
        child: CodeLabToolCallTile(
          row: row,
          expanded: expanded,
          onToggle: onToggle ?? (_) {},
        ),
      ),
    ),
  ),
);

Finder get _block => find.byKey(CodeLabToolCallTile.terminalOutputKey);

ScrollPosition _position(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(of: _block, matching: find.byType(Scrollable)),
    )
    .position;

/// Высота блока вывода при [count] строках: один и тот же виджет, поэтому
/// высоту строки не нужно угадывать из темы.
Future<double> _blockHeight(WidgetTester tester, int count) async {
  await tester.pumpWidget(
    _tile(_row(terminals: [_terminal(lines: _lines(count))]), expanded: true),
  );
  return tester.getSize(_block).height;
}

void main() {
  test('CodeLabToolCallTerminal compares by value', () {
    expect(
      _terminal(note: 'n', lines: const ['a']),
      _terminal(note: 'n', lines: const ['a']),
    );
    expect(
      _terminal(lines: const ['a']).hashCode,
      _terminal(lines: const ['a']).hashCode,
    );
    expect(_terminal(lines: const ['a']), isNot(_terminal(lines: const ['b'])));
    expect(_terminal(running: true), isNot(_terminal(running: false)));
  });

  test('isExpandable accounts for terminals', () {
    expect(_row().isExpandable, isFalse);
    expect(_row(terminals: [_terminal()]).isExpandable, isTrue);
  });

  group('collapsed row', () {
    testWidgets('running terminal shows title and the last three lines', (
      tester,
    ) async {
      await tester.pumpWidget(
        _tile(_row(terminals: [_terminal(lines: _lines(10))])),
      );

      expect(find.text('Running'), findsWidgets);
      expect(find.textContaining(_mark(10)), findsOneWidget);
      expect(find.textContaining(_mark(9)), findsOneWidget);
      expect(find.textContaining(_mark(8)), findsOneWidget);
      expect(find.textContaining(_mark(7)), findsNothing);
      expect(find.textContaining(_mark(1)), findsNothing);
    });

    testWidgets('fewer than three lines are all shown', (tester) async {
      await tester.pumpWidget(
        _tile(_row(terminals: [_terminal(lines: _lines(2))])),
      );

      expect(find.textContaining(_mark(1)), findsOneWidget);
      expect(find.textContaining(_mark(2)), findsOneWidget);
    });

    testWidgets('long tail line does not make the tile taller', (tester) async {
      // Высоту сравниваем у всей плитки, а не у одного `Text`: хвост может
      // быть и одним виджетом, и тремя; важно, что каждая строка — одна.
      Future<double> tileHeight(List<String> lines) async {
        await tester.pumpWidget(
          _tile(_row(terminals: [_terminal(lines: lines)]), width: 300),
        );
        return tester.getSize(find.byType(CodeLabToolCallTile)).height;
      }

      final shortLines = await tileHeight(['short', 'short too']);
      final longLine = await tileHeight(['short', 'long ${'x ' * 100}']);

      expect(longLine, shortLines);
    });

    testWidgets('status, tag and chevron stay on the title line', (
      tester,
    ) async {
      // Смещение центра от верха плитки: у строки с хвостом оно такое же, как
      // у строки без терминала, а не уходит к середине всей плитки.
      Future<List<double>> centers(CodeLabToolCallRow row) async {
        await tester.pumpWidget(_tile(row));
        final top = tester.getTopLeft(find.byType(CodeLabToolCallTile)).dy;
        return [
          for (final finder in [
            find.byKey(CodeLabToolCallTile.statusTagKey),
            find.byIcon(FluentIcons.chevron_down_small),
          ])
            tester.getCenter(finder).dy - top,
        ];
      }

      final plain = await centers(
        _row(
          terminals: [_terminal(title: 'Exited', running: false)],
          status: CodeLabToolCallStatus.succeeded,
        ),
      );
      final withTail = await centers(
        _row(
          terminals: [_terminal(lines: _lines(3))],
          status: CodeLabToolCallStatus.succeeded,
        ),
      );

      expect(withTail[0], closeTo(plain[0], 1));
      expect(withTail[1], closeTo(plain[1], 1));
    });

    testWidgets('running terminal of a Done call keeps its tail (D10)', (
      tester,
    ) async {
      await tester.pumpWidget(
        _tile(
          _row(
            status: CodeLabToolCallStatus.succeeded,
            terminals: [_terminal(lines: _lines(5))],
          ),
        ),
      );

      expect(find.text('Done'), findsOneWidget);
      expect(find.textContaining(_mark(5)), findsOneWidget);
      expect(find.textContaining(_mark(3)), findsOneWidget);
      expect(find.textContaining(_mark(2)), findsNothing);
    });

    testWidgets('exited terminal shows nothing but the row is expandable', (
      tester,
    ) async {
      final toggles = <bool>[];
      await tester.pumpWidget(
        _tile(
          _row(
            status: CodeLabToolCallStatus.failed,
            terminals: [
              _terminal(
                title: 'Exited with code 2',
                lines: _lines(5),
                running: false,
              ),
            ],
          ),
          onToggle: toggles.add,
        ),
      );

      expect(find.text('Exited with code 2'), findsNothing);
      expect(find.textContaining(_mark(5)), findsNothing);

      await tester.tap(find.byKey(CodeLabToolCallTile.headerKey));
      await tester.pump();
      expect(toggles, [true]);
    });
  });

  group('expanded row', () {
    testWidgets('shows title, truncation note and the text', (tester) async {
      await tester.pumpWidget(
        _tile(
          _row(
            terminals: [
              _terminal(
                title: 'Exited with code 2',
                note: 'Earlier output omitted',
                lines: _lines(3),
                running: false,
              ),
            ],
          ),
          expanded: true,
        ),
      );

      expect(find.text('Exited with code 2'), findsOneWidget);
      expect(find.text('Earlier output omitted'), findsOneWidget);
      expect(find.textContaining(_mark(1)), findsOneWidget);
      expect(find.textContaining(_mark(3)), findsOneWidget);
      expect(_block, findsOneWidget);
    });

    testWidgets('no note when the output is not truncated', (tester) async {
      await tester.pumpWidget(
        _tile(_row(terminals: [_terminal(lines: _lines(3))]), expanded: true),
      );

      expect(find.text('Earlier output omitted'), findsNothing);
    });

    testWidgets('unavailable output shows only its title', (tester) async {
      await tester.pumpWidget(
        _tile(
          _row(
            status: CodeLabToolCallStatus.succeeded,
            terminals: [_terminal(title: 'Output unavailable', running: false)],
          ),
          expanded: true,
        ),
      );

      expect(find.text('Output unavailable'), findsOneWidget);
      expect(find.text('Running'), findsNothing);
    });

    testWidgets('gap before a block does not depend on equal neighbours', (
      tester,
    ) async {
      Future<double> secondOffset(String first, String second) async {
        await tester.pumpWidget(
          _tile(
            _row(
              status: CodeLabToolCallStatus.succeeded,
              terminals: [
                _terminal(title: first, running: false),
                _terminal(title: second, running: false),
              ],
            ),
            expanded: true,
          ),
        );
        return tester.getTopLeft(find.text(second).last).dy -
            tester.getTopLeft(find.text(first).first).dy;
      }

      final different = await secondOffset(
        'Output unavailable',
        'Output unavailable!',
      );
      final equal = await secondOffset(
        'Output unavailable',
        'Output unavailable',
      );

      // Сравнение по значению терял отступ у второго одинакового блока.
      expect(equal, different);
    });

    testWidgets('one block per terminal, in list order', (tester) async {
      await tester.pumpWidget(
        _tile(
          _row(
            terminals: [
              _terminal(
                title: 'First',
                lines: _lines(1, prefix: 'a'),
              ),
              _terminal(
                title: 'Second',
                lines: _lines(1, prefix: 'b'),
              ),
            ],
          ),
          expanded: true,
        ),
      );

      expect(find.text('First'), findsOneWidget);
      expect(find.text('Second'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('First')).dy,
        lessThan(tester.getTopLeft(find.text('Second')).dy),
      );
    });

    testWidgets('block is at most 16 lines high and scrolls', (tester) async {
      final one = await _blockHeight(tester, 1);
      final sixteen = await _blockHeight(tester, 16);
      final many = await _blockHeight(tester, 200);

      expect(sixteen, greaterThan(one));
      // Допуск на отступы блока: не больше одной строки сверху.
      expect(many, lessThanOrEqualTo(sixteen + one));
      expect(_position(tester).maxScrollExtent, greaterThan(0));
    });

    testWidgets('block height follows the system text scale (D9)', (
      tester,
    ) async {
      Future<double> scaledHeight(int count) async {
        await tester.pumpWidget(
          FluentApp(
            home: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(1.5)),
                child: Center(
                  child: SizedBox(
                    width: 700,
                    height: 800,
                    child: SingleChildScrollView(
                      child: CodeLabToolCallTile(
                        row: _row(terminals: [_terminal(lines: _lines(count))]),
                        expanded: true,
                        onToggle: (_) {},
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        return tester.getSize(_block).height;
      }

      final one = await scaledHeight(1);
      final sixteen = await scaledHeight(16);
      final many = await scaledHeight(200);

      // Строка уже масштабирована, поэтому предел — 16 масштабированных строк,
      // а не 16 строк без масштаба (иначе при 1.5 видно ~10 строк).
      expect(sixteen, closeTo(one * 16, 2));
      expect(many, closeTo(one * 16, 2));
    });

    testWidgets('short text does not scroll', (tester) async {
      await tester.pumpWidget(
        _tile(_row(terminals: [_terminal(lines: _lines(3))]), expanded: true),
      );

      expect(_position(tester).maxScrollExtent, 0);
    });
  });

  group('scroll pinned to the end', () {
    Widget expandedWith(int count) => _tile(
      _row(terminals: [_terminal(lines: _lines(count))]),
      expanded: true,
    );

    testWidgets('starts at the end and follows new text', (tester) async {
      await tester.pumpWidget(expandedWith(60));
      expect(_position(tester).pixels, _position(tester).maxScrollExtent);

      // Тот же виджет с большим текстом: `State` строки сохраняется.
      await tester.pumpWidget(expandedWith(90));
      await tester.pump();
      expect(_position(tester).maxScrollExtent, greaterThan(0));
      expect(_position(tester).pixels, _position(tester).maxScrollExtent);
    });

    testWidgets('manual scroll up is not reset by new text', (tester) async {
      await tester.pumpWidget(expandedWith(60));
      await tester.drag(_block, const Offset(0, 300));
      await tester.pump();
      final before = _position(tester).pixels;
      expect(before, lessThan(_position(tester).maxScrollExtent));

      await tester.pumpWidget(expandedWith(90));
      await tester.pump();

      expect(_position(tester).pixels, before);
      expect(
        _position(tester).pixels,
        lessThan(_position(tester).maxScrollExtent),
      );
    });

    testWidgets('scrolling back to the end follows the text again', (
      tester,
    ) async {
      await tester.pumpWidget(expandedWith(60));
      await tester.drag(_block, const Offset(0, 300));
      await tester.pump();
      _position(tester).jumpTo(_position(tester).maxScrollExtent);
      await tester.pump();

      await tester.pumpWidget(expandedWith(90));
      await tester.pump();

      expect(_position(tester).pixels, _position(tester).maxScrollExtent);
    });
  });
}
