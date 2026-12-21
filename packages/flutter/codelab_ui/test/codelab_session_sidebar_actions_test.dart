// Закрепление, меню действий, архив и признак «непрочитано» в сайдбаре сессий
// (задачи 2.1, 2.3, 2.5, 8.4 change `add-session-management-actions`; spec
// agent-workbench-ui «Контекстное меню сессии», «Закрепление сессий»,
// «Архивные сессии», «Непрочитанные фоновые сессии»; design.md D4, D9, D21).
//
// Виджет только рисует размеченные хостом строки и сообщает выбор пользователя:
// порядок, разбиение на основной список и «Archived» и доступность пунктов
// (`canRename`/`canArchive`/`canDelete`) решает хост, поэтому здесь проверяется
// отображение и вызовы колбэков, а не политика.

import 'package:codelab_ui/codelab_ui.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

CodeLabSessionListItem _item(
  String id, {
  String? title,
  bool pinned = false,
  bool archived = false,
  bool unread = false,
  bool canRename = true,
  bool canArchive = true,
  bool canDelete = true,
}) => CodeLabSessionListItem(
  id: id,
  title: title ?? 'Session $id',
  status: CodeLabSessionStatus.idle,
  pinned: pinned,
  archived: archived,
  unread: unread,
  canRename: canRename,
  canArchive: canArchive,
  canDelete: canDelete,
);

Widget _host({
  List<CodeLabSessionListItem> sessions = const [],
  List<CodeLabSessionListItem> archived = const [],
  required List<String> calls,
  String? activeSessionId,
}) => FluentApp(
  home: Center(
    child: SizedBox(
      width: 320,
      height: 560,
      child: CodeLabSessionSidebar(
        projects: [
          CodeLabSidebarProject(
            path: '/work/a',
            name: 'alpha',
            current: true,
            sessions: sessions,
            archivedSessions: archived,
          ),
        ],
        activeSessionId: activeSessionId,
        onSessionSelected: (id) => calls.add('select:$id'),
        onSessionRename: (id) => calls.add('rename:$id'),
        onSessionPinChanged: (id, pinned) => calls.add('pin:$id:$pinned'),
        onSessionArchiveChanged: (id, value) => calls.add('archive:$id:$value'),
        onSessionDelete: (id) => calls.add('delete:$id'),
      ),
    ),
  ),
);

Finder _actionsOf(String id) => find.descendant(
  of: find.byKey(CodeLabSessionSidebar.sessionKey(id)),
  matching: find.byKey(CodeLabSessionSidebar.rowActionsKey),
);

void main() {
  // Фокус кнопки `…` не должен теряться, когда соседи по строке меняются:
  // бейдж статуса хода («Running») исчезает по окончании хода. Без ключа
  // обёртки Flutter сопоставляет её с прежним отступом `SizedBox(width: 6)` и
  // пересоздаёт кнопку, а клавиатурный фокус уходит из строки (после отмены
  // хода фокус не возвращался в композер — `fix-approval-focus`).
  testWidgets('the focus of the row menu button survives the status badge '
      'going away', (tester) async {
    CodeLabSessionListItem running() => CodeLabSessionListItem(
      id: 'a',
      title: 'Session a',
      status: CodeLabSessionStatus.running,
      canRename: true,
      canArchive: true,
      canDelete: true,
    );

    await tester.pumpWidget(_host(calls: [], sessions: [running()]));
    final button = _actionsOf('a').evaluate().single;
    final focusNode = FocusManager.instance.rootScope.descendants.firstWhere((
      node,
    ) {
      var inside = false;
      node.context?.visitAncestorElements((element) {
        if (identical(element, button)) inside = true;
        return !inside;
      });
      return inside && node.canRequestFocus;
    });
    focusNode.requestFocus();
    await tester.pump();
    expect(focusNode.hasPrimaryFocus, isTrue);

    await tester.pumpWidget(_host(calls: [], sessions: [_item('a')]));

    expect(
      focusNode.hasPrimaryFocus,
      isTrue,
      reason: 'кнопка меню не пересоздана, фокус остался на ней',
    );
  });

  testWidgets('a pinned row carries session-row-pinned, others do not', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(calls: [], sessions: [_item('a', pinned: true), _item('b')]),
    );

    expect(
      find.descendant(
        of: find.byKey(CodeLabSessionSidebar.sessionKey('a')),
        matching: find.byKey(CodeLabSessionSidebar.rowPinnedKey),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(CodeLabSessionSidebar.sessionKey('b')),
        matching: find.byKey(CodeLabSessionSidebar.rowPinnedKey),
      ),
      findsNothing,
    );
  });

  testWidgets('rows keep the order given by the host (pinned first)', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        calls: [],
        sessions: [_item('b', pinned: true), _item('a'), _item('c')],
      ),
    );

    final tops = [
      for (final id in ['b', 'a', 'c'])
        tester.getTopLeft(find.byKey(CodeLabSessionSidebar.sessionKey(id))).dy,
    ];
    expect(tops, [...tops]..sort());
  });

  testWidgets('an unread row carries session-row-unread', (tester) async {
    await tester.pumpWidget(
      _host(calls: [], sessions: [_item('a', unread: true), _item('b')]),
    );

    expect(
      find.descendant(
        of: find.byKey(CodeLabSessionSidebar.sessionKey('a')),
        matching: find.byKey(CodeLabSessionSidebar.rowUnreadKey),
      ),
      findsOneWidget,
    );
    expect(find.byKey(CodeLabSessionSidebar.rowUnreadKey), findsOneWidget);
  });

  testWidgets('the row menu opens and Pin reports the choice without '
      'selecting the row', (tester) async {
    final calls = <String>[];
    await tester.pumpWidget(
      _host(calls: calls, sessions: [_item('a'), _item('b')]),
    );

    await tester.tap(_actionsOf('b'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(CodeLabSessionSidebar.actionPinKey));
    await tester.pumpAndSettle();

    expect(calls, ['pin:b:true']);
  });

  testWidgets('a pinned row offers Unpin', (tester) async {
    final calls = <String>[];
    await tester.pumpWidget(
      _host(calls: calls, sessions: [_item('a', pinned: true)]),
    );

    await tester.tap(_actionsOf('a'));
    await tester.pumpAndSettle();

    expect(find.text('Unpin'), findsOneWidget);
    await tester.tap(find.byKey(CodeLabSessionSidebar.actionPinKey));
    await tester.pumpAndSettle();
    expect(calls, ['pin:a:false']);
  });

  testWidgets('Rename, Archive and Delete report the session id', (
    tester,
  ) async {
    final calls = <String>[];
    await tester.pumpWidget(
      _host(calls: calls, sessions: [_item('a')], activeSessionId: 'other'),
    );

    for (final key in [
      CodeLabSessionSidebar.actionRenameKey,
      CodeLabSessionSidebar.actionArchiveKey,
      CodeLabSessionSidebar.actionDeleteKey,
    ]) {
      await tester.tap(_actionsOf('a'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(key));
      await tester.pumpAndSettle();
    }

    expect(calls, ['rename:a', 'archive:a:true', 'delete:a']);
  });

  testWidgets('items follow the row flags: Rename and Delete hidden, Pin and '
      'Archive stay', (tester) async {
    await tester.pumpWidget(
      _host(
        calls: [],
        sessions: [_item('a', canRename: false, canDelete: false)],
      ),
    );

    await tester.tap(_actionsOf('a'));
    await tester.pumpAndSettle();

    expect(find.byKey(CodeLabSessionSidebar.actionRenameKey), findsNothing);
    expect(find.byKey(CodeLabSessionSidebar.actionDeleteKey), findsNothing);
    expect(find.byKey(CodeLabSessionSidebar.actionPinKey), findsOneWidget);
    expect(find.byKey(CodeLabSessionSidebar.actionArchiveKey), findsOneWidget);
  });

  testWidgets('Archive hidden when the row cannot archive (no Ready)', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(calls: [], sessions: [_item('a', canArchive: false)]),
    );

    await tester.tap(_actionsOf('a'));
    await tester.pumpAndSettle();

    expect(find.byKey(CodeLabSessionSidebar.actionArchiveKey), findsNothing);
    expect(find.byKey(CodeLabSessionSidebar.actionPinKey), findsOneWidget);
  });

  testWidgets('the menu opens from the keyboard and does not select the row', (
    tester,
  ) async {
    final calls = <String>[];
    await tester.pumpWidget(_host(calls: calls, sessions: [_item('a')]));

    // Фокус кнопки `…`: ближайший `Focus` над её иконкой, а не строки.
    Focus.of(
      tester.element(
        find.descendant(of: _actionsOf('a'), matching: find.byType(Icon)),
      ),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(find.byKey(CodeLabSessionSidebar.actionPinKey), findsOneWidget);
    expect(calls, isEmpty);
  });

  testWidgets('a secondary click on the row opens the same menu', (
    tester,
  ) async {
    final calls = <String>[];
    await tester.pumpWidget(_host(calls: calls, sessions: [_item('a')]));

    await tester.tap(
      find.byKey(CodeLabSessionSidebar.sessionKey('a')),
      buttons: kSecondaryButton,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(CodeLabSessionSidebar.actionPinKey), findsOneWidget);
    expect(calls, isEmpty);
  });

  testWidgets('archived sessions live in the Archived view with Unarchive', (
    tester,
  ) async {
    final calls = <String>[];
    await tester.pumpWidget(
      _host(
        calls: calls,
        sessions: [_item('a')],
        archived: [_item('z', archived: true)],
      ),
    );

    // Основной список архивной строки не показывает.
    expect(find.byKey(CodeLabSessionSidebar.sessionKey('z')), findsNothing);
    expect(find.byKey(CodeLabSessionSidebar.archivedViewKey), findsNothing);

    await tester.tap(find.byKey(CodeLabSessionSidebar.archivedToggleKey));
    await tester.pumpAndSettle();

    expect(find.byKey(CodeLabSessionSidebar.archivedViewKey), findsOneWidget);
    expect(find.byKey(CodeLabSessionSidebar.sessionKey('z')), findsOneWidget);
    expect(find.byKey(CodeLabSessionSidebar.sessionKey('a')), findsNothing);

    await tester.tap(_actionsOf('z'));
    await tester.pumpAndSettle();
    expect(find.text('Unarchive'), findsOneWidget);
    await tester.tap(find.byKey(CodeLabSessionSidebar.actionArchiveKey));
    await tester.pumpAndSettle();
    expect(calls, ['archive:z:false']);
  });

  testWidgets('no archived sessions: no Archived entry', (tester) async {
    await tester.pumpWidget(_host(calls: [], sessions: [_item('a')]));

    expect(find.byKey(CodeLabSessionSidebar.archivedToggleKey), findsNothing);
  });

  testWidgets('selecting a row still reports onSessionSelected', (
    tester,
  ) async {
    final calls = <String>[];
    await tester.pumpWidget(_host(calls: calls, sessions: [_item('a')]));

    await tester.tap(find.byKey(CodeLabSessionSidebar.sessionKey('a')));
    await tester.pumpAndSettle();

    expect(calls, ['select:a']);
  });
}
