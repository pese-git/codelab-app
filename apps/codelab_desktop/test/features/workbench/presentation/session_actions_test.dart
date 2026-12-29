// Меню строки, диалоги переименования и удаления в собранном приложении
// (задачи 8.1–8.4 change `add-session-management-actions`; spec
// agent-workbench-ui «Контекстное меню сессии», «Переименование сессии в
// сайдбаре», «Удаление сессии из сайдбара», «Архивные сессии»; design.md D14,
// D21).
//
// Сквозная проверка в дереве `CodeLabApp` с фейковым транспортом: исполнение
// наблюдается на проводе (`_codelab/session/*` в `sentMessages`), а не по
// состоянию виджетов; виджеты только показывают исход и сообщают выбор.

import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_desktop/app/codelab_app_widget.dart';
import 'package:codelab_desktop/features/workbench/application/shell_cubit.dart';
import 'package:codelab_desktop/l10n/app_localizations_en.dart';
import 'package:codelab_ui/codelab_ui.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/start_agent.dart';
import '../../../support/test_app_scope.dart';

const _withActions = AgentCapabilities(
  loadSession: true,
  sessionCapabilities: SessionCapabilities(list: SessionListCapabilities()),
  meta: {
    'codelab': {
      'sessionActions': {'version': 1},
    },
  },
);

const _withoutActions = AgentCapabilities(
  loadSession: true,
  sessionCapabilities: SessionCapabilities(list: SessionListCapabilities()),
);

// Сессия проекта '/workspace': сайдбар показывает её под выбранным проектом.
const _page = ListSessionsResponse(
  sessions: [
    SessionInfo(sessionId: SessionId('s-old'), cwd: '/workspace', title: 'Old'),
  ],
);

void main() {
  late FakeAcpTransport agent;
  late CodeLabShellCubit cubit;
  final en = AppLocalizationsEn();

  setUp(() {
    final view = TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .views
        .single;
    view.physicalSize = const Size(1440, 1000);
    view.devicePixelRatio = 1.0;
    addTearDown(view.resetPhysicalSize);
    addTearDown(view.resetDevicePixelRatio);
  });

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
  }

  Future<void> pumpConnected(
    WidgetTester tester, {
    AgentCapabilities capabilities = _withActions,
  }) async {
    agent = FakeAcpTransport()..initializeAgentCapabilities = capabilities;
    final binding = CodeLabTestBinding(
      project: '/workspace',
      transport: FakeAcpTransport(),
      stdioTransportFactory: (_) => agent,
    );
    await tester.pumpWidget(
      binding.bootstrap(child: const CodeLabApp(startOnLaunch: false)),
    );
    await tester.pump();
    cubit = binding.scope.resolve<CodeLabShellCubit>();
    final starting = cubit.startWith();
    await settle(tester);
    final list = agent.sentMessages.whereType<JsonRpcRequest>().singleWhere(
      (r) => r.method == sessionListMethod,
    );
    agent.emitInbound(
      JsonRpcMessage.response(id: list.id, result: _page.toJson()),
    );
    await tester.runAsync(() => starting);
    await tester.pump();
  }

  Future<void> tearDownApp(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox.shrink());
    await closeCodeLabRootScopeInTest();
  }

  Future<void> createSession(WidgetTester tester, String id) async {
    agent.drainSentMessages();
    unawaited(cubit.createSession());
    await settle(tester);
    final request = agent.sentMessages.whereType<JsonRpcRequest>().singleWhere(
      (r) => r.method == sessionNewMethod,
    );
    agent.emitInbound(
      JsonRpcMessage.response(id: request.id, result: {'sessionId': id}),
    );
    await settle(tester);
    await tester.pump();
  }

  Iterable<JsonRpcRequest> sent(String method) => agent.sentMessages
      .whereType<JsonRpcRequest>()
      .where((r) => r.method == method);

  Future<void> openMenu(WidgetTester tester, String id) async {
    await tester.tap(
      find.descendant(
        of: find.byKey(CodeLabSessionSidebar.sessionKey(id)),
        matching: find.byKey(CodeLabSessionSidebar.rowActionsKey),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<JsonRpcRequest> awaitRequest(
    WidgetTester tester,
    String method,
  ) async {
    await settle(tester);
    return sent(method).last;
  }

  void reply(JsonRpcRequest request) => agent.emitInbound(
    JsonRpcMessage.response(id: request.id, result: const <String, Object?>{}),
  );

  void replyError(
    JsonRpcRequest request, {
    String? reason,
    int code = -32603,
  }) => agent.emitInbound(
    JsonRpcMessage.response(
      id: request.id,
      error: JsonRpcError(
        code: code,
        message: 'internal /secret/path',
        data: reason == null
            ? null
            : {
                'codelab': {'reason': reason},
              },
      ),
    ),
  );

  testWidgets('the menu of a not-loaded row does not change the active '
      'session or open its transcript', (tester) async {
    await pumpConnected(tester);
    await createSession(tester, 's-new');
    expect(cubit.state.activeSessionId, 's-new');

    await openMenu(tester, 's-old');
    expect(find.byKey(CodeLabSessionSidebar.actionRenameKey), findsOneWidget);
    expect(find.byKey(CodeLabSessionSidebar.actionDeleteKey), findsOneWidget);
    await tester.tap(find.byKey(CodeLabSessionSidebar.actionPinKey));
    await tester.pumpAndSettle();
    await settle(tester);

    expect(cubit.state.activeSessionId, 's-new');
    expect(sent(sessionLoadMethod), isEmpty);
    await tearDownApp(tester);
  });

  testWidgets('without sessionActions Rename and Delete are hidden, Pin and '
      'Archive stay', (tester) async {
    await pumpConnected(tester, capabilities: _withoutActions);

    await openMenu(tester, 's-old');

    expect(find.byKey(CodeLabSessionSidebar.actionRenameKey), findsNothing);
    expect(find.byKey(CodeLabSessionSidebar.actionDeleteKey), findsNothing);
    expect(find.byKey(CodeLabSessionSidebar.actionPinKey), findsOneWidget);
    expect(find.byKey(CodeLabSessionSidebar.actionArchiveKey), findsOneWidget);
    await tearDownApp(tester);
  });

  group('rename', () {
    Future<void> openRename(WidgetTester tester) async {
      await openMenu(tester, 's-old');
      await tester.tap(find.byKey(CodeLabSessionSidebar.actionRenameKey));
      await tester.pumpAndSettle();
    }

    testWidgets('renames a not-loaded session by id without a load', (
      tester,
    ) async {
      await pumpConnected(tester);
      await openRename(tester);

      final field = find.byKey(const ValueKey('session-rename-field'));
      expect(field, findsOneWidget);
      expect(
        tester.widget<TextBox>(field).controller!.text,
        'Old',
        reason: 'the field starts with the current title',
      );
      await tester.enterText(field, 'Release prep');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('session-rename-confirm')));
      await tester.pump();

      final request = await awaitRequest(tester, '_codelab/session/rename');
      expect(request.params, {
        'sessionId': 's-old',
        'cwd': '/workspace',
        'title': 'Release prep',
      });
      reply(request);
      await settle(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('session-rename-field')), findsNothing);
      expect(find.text('Release prep'), findsWidgets);
      expect(sent(sessionLoadMethod), isEmpty);
      expect(cubit.state.activeSessionId, isNull);
      await tearDownApp(tester);
    });

    testWidgets('an empty title cannot be confirmed', (tester) async {
      await pumpConnected(tester);
      await openRename(tester);

      await tester.enterText(
        find.byKey(const ValueKey('session-rename-field')),
        '   ',
      );
      await tester.pump();

      final confirm = tester.widget<FilledButton>(
        find.byKey(const ValueKey('session-rename-confirm')),
      );
      expect(confirm.onPressed, isNull);
      expect(sent('_codelab/session/rename'), isEmpty);
      await tearDownApp(tester);
    });

    testWidgets('a failure shows session-rename-failed without the error '
        'text and keeps the dialog', (tester) async {
      await pumpConnected(tester);
      await openRename(tester);
      await tester.enterText(
        find.byKey(const ValueKey('session-rename-field')),
        'Nope',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('session-rename-confirm')));
      await tester.pump();

      replyError(await awaitRequest(tester, '_codelab/session/rename'));
      await settle(tester);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('session-rename-failed')),
        findsOneWidget,
      );
      expect(find.text(en.sessionRenameFailed), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      expect(
        find.byKey(const ValueKey('session-rename-field')),
        findsOneWidget,
      );
      await tearDownApp(tester);
    });
  });

  group('delete', () {
    Future<void> openDelete(WidgetTester tester) async {
      await openMenu(tester, 's-old');
      await tester.tap(find.byKey(CodeLabSessionSidebar.actionDeleteKey));
      await tester.pumpAndSettle();
    }

    testWidgets('the dialog names the session; confirming deletes it', (
      tester,
    ) async {
      await pumpConnected(tester);
      await openDelete(tester);

      expect(find.byKey(const ValueKey('session-delete-dialog')), findsOne);
      expect(find.textContaining('Old'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('session-delete-confirm')));
      await tester.pump();

      final request = await awaitRequest(tester, '_codelab/session/delete');
      expect(request.params, {'sessionId': 's-old', 'cwd': '/workspace'});
      reply(request);
      await settle(tester);
      await tester.pumpAndSettle();

      expect(
        find.byKey(CodeLabSessionSidebar.sessionKey('s-old')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('session-delete-dialog')), findsNothing);
      await tearDownApp(tester);
    });

    // Пункт меню закрывает меню асинхронно (`maybePop` перед `onPressed`), а
    // диалог открывается синхронно: отложенный `pop` не должен закрыть диалог,
    // оставив меню на экране.
    testWidgets('the row menu is closed once the dialog opens', (tester) async {
      await pumpConnected(tester);
      await openDelete(tester);

      expect(find.byKey(const ValueKey('session-delete-dialog')), findsOne);
      expect(
        find.byKey(CodeLabSessionSidebar.actionDeleteKey),
        findsNothing,
        reason: 'меню строки закрыто',
      );
      await tearDownApp(tester);
    });

    testWidgets('Enter does not confirm: focus is on Cancel', (tester) async {
      await pumpConnected(tester);
      await openDelete(tester);

      // Фокус по умолчанию — внутри Cancel (а не просто «Enter ничего не
      // делает»).
      final focused = FocusManager.instance.primaryFocus;
      expect(focused, isNotNull);
      final cancel = find.byKey(const ValueKey('session-delete-cancel'));
      expect(
        find.descendant(
          of: cancel,
          matching: find.byWidgetPredicate(
            (w) => w is Focus && w.focusNode == focused,
          ),
        ),
        findsWidgets,
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await settle(tester);

      expect(sent('_codelab/session/delete'), isEmpty);
      expect(
        find.byKey(CodeLabSessionSidebar.sessionKey('s-old')),
        findsOneWidget,
      );
      await tearDownApp(tester);
    });

    testWidgets('a busy session shows session-delete-busy and stays', (
      tester,
    ) async {
      await pumpConnected(tester);
      await openDelete(tester);
      await tester.tap(find.byKey(const ValueKey('session-delete-confirm')));
      await tester.pump();

      replyError(
        await awaitRequest(tester, '_codelab/session/delete'),
        code: -32602,
        reason: 'sessionBusy',
      );
      await settle(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('session-delete-busy')), findsOneWidget);
      expect(find.text(en.sessionDeleteBusy), findsOneWidget);
      expect(
        find.byKey(CodeLabSessionSidebar.sessionKey('s-old')),
        findsOneWidget,
      );
      await tearDownApp(tester);
    });

    testWidgets('another failure shows session-delete-failed without the '
        'error text', (tester) async {
      await pumpConnected(tester);
      await openDelete(tester);
      await tester.tap(find.byKey(const ValueKey('session-delete-confirm')));
      await tester.pump();

      replyError(await awaitRequest(tester, '_codelab/session/delete'));
      await settle(tester);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('session-delete-failed')),
        findsOneWidget,
      );
      expect(find.textContaining('secret'), findsNothing);
      await tearDownApp(tester);
    });

    testWidgets('deleting the active session shows the start screen', (
      tester,
    ) async {
      await pumpConnected(tester);
      await createSession(tester, 's-new');
      await openMenu(tester, 's-new');
      await tester.tap(find.byKey(CodeLabSessionSidebar.actionDeleteKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('session-delete-confirm')));
      await tester.pump();

      reply(await awaitRequest(tester, '_codelab/session/delete'));
      await settle(tester);
      await tester.pumpAndSettle();

      expect(cubit.state.activeSessionId, isNull);
      expect(find.text(en.workbenchTranscriptEmptyNoSession), findsOneWidget);
      await tearDownApp(tester);
    });
  });

  group('archive', () {
    testWidgets('Archive moves the row to Archived, Unarchive returns it', (
      tester,
    ) async {
      await pumpConnected(tester, capabilities: _withoutActions);

      await openMenu(tester, 's-old');
      await tester.tap(find.byKey(CodeLabSessionSidebar.actionArchiveKey));
      await tester.pumpAndSettle();
      await settle(tester);
      await tester.pumpAndSettle();

      expect(
        find.byKey(CodeLabSessionSidebar.sessionKey('s-old')),
        findsNothing,
      );
      expect(find.byKey(CodeLabSessionSidebar.archivedToggleKey), findsOne);
      expect(sent('_codelab/session/archive'), isEmpty);

      await tester.tap(find.byKey(CodeLabSessionSidebar.archivedToggleKey));
      await tester.pumpAndSettle();
      expect(find.byKey(CodeLabSessionSidebar.archivedViewKey), findsOne);
      await openMenu(tester, 's-old');
      await tester.tap(find.byKey(CodeLabSessionSidebar.actionArchiveKey));
      await tester.pumpAndSettle();
      await settle(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(CodeLabSessionSidebar.archivedToggleKey), findsNothing);
      expect(
        find.byKey(CodeLabSessionSidebar.sessionKey('s-old')),
        findsOneWidget,
      );
      await tearDownApp(tester);
    });

    testWidgets('archiving the active session shows the start screen', (
      tester,
    ) async {
      await pumpConnected(tester, capabilities: _withoutActions);
      await createSession(tester, 's-new');
      await openMenu(tester, 's-new');

      await tester.tap(find.byKey(CodeLabSessionSidebar.actionArchiveKey));
      await tester.pumpAndSettle();
      await settle(tester);
      await tester.pumpAndSettle();

      expect(cubit.state.activeSessionId, isNull);
      expect(find.text(en.workbenchTranscriptEmptyNoSession), findsOneWidget);
      await tearDownApp(tester);
    });
  });
}
