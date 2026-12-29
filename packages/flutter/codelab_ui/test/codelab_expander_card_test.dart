import 'package:codelab_ui/codelab_ui.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';

// Тест-страж слота `belowHeader` молекулы `CodeLabExpanderCard`
// (change show-terminal-output-in-tool-call): полоса под рядом шапки
// нажимается вместе с шапкой, видна без onToggle и не сдвигает значок,
// теги и шеврон с линии заголовка.
const _titleKey = Key('title');
const _leadingKey = Key('leading');
const _trailingKey = Key('trailing');
const _stripKey = Key('strip');

Widget _host({ValueChanged<bool>? onToggle, bool multiline = false}) {
  return FluentApp(
    home: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: 600,
        child: CodeLabExpanderCard(
          leading: const SizedBox.square(key: _leadingKey, dimension: 16),
          title: const SizedBox(key: _titleKey, height: 20),
          trailing: const SizedBox(key: _trailingKey, width: 40, height: 20),
          expanded: false,
          onToggle: onToggle,
          belowHeader: SizedBox(
            key: _stripKey,
            height: multiline ? 120 : 20,
            child: const Text('line 1\nline 2\nline 3'),
          ),
        ),
      ),
    ),
  );
}

double _centerY(WidgetTester tester, Finder finder) =>
    tester.getCenter(finder).dy;

void main() {
  testWidgets('tap on the belowHeader strip toggles expansion', (tester) async {
    final calls = <bool>[];
    await tester.pumpWidget(_host(onToggle: calls.add));

    await tester.tap(find.byKey(_stripKey));

    expect(calls, [true]);
  });

  testWidgets('belowHeader is visible without onToggle', (tester) async {
    await tester.pumpWidget(_host());

    expect(find.byKey(_stripKey), findsOneWidget);
    expect(find.byIcon(FluentIcons.chevron_down_small), findsNothing);
  });

  testWidgets('leading, trailing and chevron stay on the title line with a '
      'multiline belowHeader', (tester) async {
    await tester.pumpWidget(_host(onToggle: (_) {}, multiline: true));

    final titleY = _centerY(tester, find.byKey(_titleKey));
    final chevron = find.byIcon(FluentIcons.chevron_down_small);

    expect(chevron, findsOneWidget);
    expect(_centerY(tester, find.byKey(_leadingKey)), closeTo(titleY, 1));
    expect(_centerY(tester, find.byKey(_trailingKey)), closeTo(titleY, 1));
    expect(_centerY(tester, chevron), closeTo(titleY, 1));
    // Полоса лежит ниже ряда шапки, а не в нём.
    expect(
      tester.getTopLeft(find.byKey(_stripKey)).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.byKey(_titleKey)).dy),
    );
  });
}
