// Красные тесты задачи 1.16a change `stream-background-job-output`: spec
// agent-workbench-ui «Вывод фоновой задачи агента и остановка в строке
// вызова», design.md D21. Действие остановки — на уровне строки вызова
// (`CodeLabToolCallRow.onStop`/`stopLabel`/`stopping`), нового атома нет.
//
// Границы: кит не решает, можно ли остановить задачу, и не знает ACP — он
// получает готовые подпись, колбэк и признак «ответа ещё нет».

import 'package:codelab_ui/codelab_ui.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';

CodeLabToolCallRow _row({
  String? stopLabel,
  VoidCallback? onStop,
  bool stopping = false,
  CodeLabToolCallStatus status = CodeLabToolCallStatus.succeeded,
  List<String> output = const ['done'],
}) => CodeLabToolCallRow(
  id: 'call_1',
  status: status,
  label: 'Run',
  detail: 'make serve',
  stopLabel: stopLabel,
  onStop: onStop,
  stopping: stopping,
  output: output,
);

Widget _tile(CodeLabToolCallRow row, {bool expanded = false}) => FluentApp(
  home: Center(
    child: SizedBox(
      width: 700,
      height: 400,
      child: CodeLabToolCallTile(
        row: row,
        expanded: expanded,
        onToggle: (_) {},
      ),
    ),
  ),
);

void main() {
  testWidgets('shows the Stop button with the given label', (tester) async {
    await tester.pumpWidget(_tile(_row(stopLabel: 'Stop', onStop: () {})));

    expect(find.byKey(CodeLabToolCallTile.stopButtonKey), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(CodeLabToolCallTile.stopButtonKey),
        matching: find.text('Stop'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('tap calls onStop once and does not toggle the row', (
    tester,
  ) async {
    var stops = 0;
    var toggles = 0;
    await tester.pumpWidget(
      FluentApp(
        home: Center(
          child: SizedBox(
            width: 700,
            height: 400,
            child: CodeLabToolCallTile(
              row: _row(stopLabel: 'Stop', onStop: () => stops++),
              expanded: false,
              onToggle: (_) => toggles++,
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(CodeLabToolCallTile.stopButtonKey));
    // Кнопка Fluent держит таймер нажатия: дожидаемся его.
    await tester.pumpAndSettle();

    expect(stops, 1);
    expect(toggles, 0);
  });

  testWidgets('is disabled while stopping', (tester) async {
    var stops = 0;
    await tester.pumpWidget(
      _tile(_row(stopLabel: 'Stop', onStop: () => stops++, stopping: true)),
    );

    expect(find.byKey(CodeLabToolCallTile.stopButtonKey), findsOneWidget);
    await tester.tap(find.byKey(CodeLabToolCallTile.stopButtonKey));
    await tester.pump();

    expect(stops, 0);
  });

  testWidgets('has no Stop button without the action', (tester) async {
    await tester.pumpWidget(_tile(_row()));

    expect(find.byKey(CodeLabToolCallTile.stopButtonKey), findsNothing);
    expect(find.text('Stop'), findsNothing);
  });

  testWidgets('keeps the button when the row is expanded', (tester) async {
    await tester.pumpWidget(
      _tile(_row(stopLabel: 'Stop', onStop: () {}), expanded: true),
    );

    expect(find.byKey(CodeLabToolCallTile.stopButtonKey), findsOneWidget);
  });
}
