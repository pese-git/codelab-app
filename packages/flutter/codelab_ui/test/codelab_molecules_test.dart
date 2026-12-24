import 'package:codelab_ui/codelab_ui.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/approval_focus.dart';

void main() {
  test('exports molecules through the public package API', () {
    expect(CodeLabApprovalOption, isA<Type>());
    expect(CodeLabApprovalOptionGroup, isA<Type>());
    expect(CodeLabCommandAction, isA<Type>());
    expect(CodeLabConnectionStatus.connected, isA<CodeLabConnectionStatus>());
    expect(CodeLabConnectionStatusRow, isA<Type>());
    expect(CodeLabPromptComposer, isA<Type>());
    expect(CodeLabToolCallStatus.running, isA<CodeLabToolCallStatus>());
    expect(CodeLabToolCallSummary, isA<Type>());
    expect(CodeLabViewMode.normal, isA<CodeLabViewMode>());
  });

  test('filters command actions by slash command, label, and description', () {
    expect(CodeLabCommandAction.defaults, hasLength(6));
    expect(
      CodeLabCommandAction.defaults.map((action) => action.slashCommand),
      containsAll([
        '/new',
        '/plan',
        '/permissions',
        '/logs',
        '/compact',
        '/reconnect',
      ]),
    );

    expect(
      CodeLabCommandAction.filter(
        CodeLabCommandAction.defaults,
        '/per',
      ).single.slashCommand,
      '/permissions',
    );
    expect(
      CodeLabCommandAction.filter(
        CodeLabCommandAction.defaults,
        'diagnostic',
      ).single.slashCommand,
      '/logs',
    );
  });

  testWidgets('submits prompt text and clears the composer', (tester) async {
    String? submittedPrompt;

    await tester.pumpWidget(
      FluentApp(
        home: CodeLabPromptComposer(
          initialPrompt: '  inspect protocol logs  ',
          onSubmit: (prompt) => submittedPrompt = prompt,
        ),
      ),
    );

    await tester.tap(find.text('Send'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(submittedPrompt, 'inspect protocol logs');
    expect(find.text('inspect protocol logs'), findsNothing);
  });

  testWidgets('submits prompt with desktop shortcut', (tester) async {
    String? submittedPrompt;

    await tester.pumpWidget(
      FluentApp(
        home: CodeLabPromptComposer(
          initialPrompt: 'keyboard submit',
          onSubmit: (prompt) => submittedPrompt = prompt,
        ),
      ),
    );

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump(const Duration(milliseconds: 100));

    expect(submittedPrompt, 'keyboard submit');
  });

  testWidgets('disables submit while the prompt is empty', (tester) async {
    var submitted = false;

    await tester.pumpWidget(
      FluentApp(home: CodeLabPromptComposer(onSubmit: (_) => submitted = true)),
    );

    await tester.tap(find.text('Send'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(submitted, isFalse);
  });

  testWidgets('isSubmitting only shows the loading spinner — it never disables '
      'typing or submitting, since the caller must still be able to queue a '
      'message while a turn is already running (add-prompt-queue/design.md, '
      'Goals)', (tester) async {
    String? submittedPrompt;

    await tester.pumpWidget(
      FluentApp(
        home: CodeLabPromptComposer(
          initialPrompt: 'run',
          isSubmitting: true,
          onSubmit: (prompt) => submittedPrompt = prompt,
        ),
      ),
    );

    expect(find.byType(ProgressRing), findsOneWidget);
    expect(tester.widget<TextBox>(find.byType(TextBox)).enabled, isTrue);

    await tester.enterText(find.byType(EditableText), 'queue me too');
    await tester.tap(find.text('Send'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(submittedPrompt, 'queue me too');
  });

  testWidgets('invokes cancel callback when cancel is available', (
    tester,
  ) async {
    var cancelled = false;

    await tester.pumpWidget(
      FluentApp(
        home: CodeLabPromptComposer(
          initialPrompt: 'long task',
          canCancel: true,
          onSubmit: (_) {},
          onCancel: () => cancelled = true,
        ),
      ),
    );

    await tester.tap(find.text('Cancel'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(cancelled, isTrue);
  });

  testWidgets('invokes cancel shortcut when cancel is available', (
    tester,
  ) async {
    var cancelled = false;

    await tester.pumpWidget(
      FluentApp(
        home: CodeLabPromptComposer(
          initialPrompt: 'long task',
          canCancel: true,
          onSubmit: (_) {},
          onCancel: () => cancelled = true,
        ),
      ),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 100));

    expect(cancelled, isTrue);
  });

  testWidgets('slash at the start of the composer opens the inline palette', (
    tester,
  ) async {
    await tester.pumpWidget(
      FluentApp(
        home: CodeLabPromptComposer(
          onSubmit: (_) {},
          commandActions: CodeLabCommandAction.defaults,
          onCommandSelected: (_) {},
        ),
      ),
    );

    await tester.enterText(find.byType(EditableText), '/');
    await tester.pump();

    expect(find.byType(CodeLabCommandPaletteSurface), findsOneWidget);
    expect(find.text('/new'), findsOneWidget);
  });

  testWidgets('slash inside an existing word does not open the palette', (
    tester,
  ) async {
    await tester.pumpWidget(
      FluentApp(
        home: CodeLabPromptComposer(
          onSubmit: (_) {},
          commandActions: CodeLabCommandAction.defaults,
          onCommandSelected: (_) {},
        ),
      ),
    );

    await tester.enterText(find.byType(EditableText), 'path');
    await tester.pump();
    await tester.enterText(find.byType(EditableText), 'path/');
    await tester.pump();

    expect(find.byType(CodeLabCommandPaletteSurface), findsNothing);
  });

  testWidgets('continuing to type filters the inline command list', (
    tester,
  ) async {
    await tester.pumpWidget(
      FluentApp(
        home: CodeLabPromptComposer(
          onSubmit: (_) {},
          commandActions: CodeLabCommandAction.defaults,
          onCommandSelected: (_) {},
        ),
      ),
    );

    await tester.enterText(find.byType(EditableText), '/lo');
    await tester.pump();

    expect(find.text('/logs'), findsOneWidget);
    expect(find.text('/new'), findsNothing);
    expect(find.text('/reconnect'), findsNothing);
  });

  testWidgets(
    'Send routes exact client commands locally and leaves prompts intact',
    (tester) async {
      final commands = <String>[];
      final prompts = <String>[];
      await tester.pumpWidget(
        FluentApp(
          home: CodeLabPromptComposer(
            onSubmit: prompts.add,
            commandActions: CodeLabCommandAction.defaults,
            onCommandSelected: (action) => commands.add(action.id),
          ),
        ),
      );
      for (final text in [
        '/reconnect',
        'explain /reconnect',
        '/reconnect later',
      ]) {
        await tester.enterText(find.byType(EditableText), text);
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('composer-send-button')));
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 200));
      expect(commands, ['reconnect']);
      expect(prompts, ['explain /reconnect', '/reconnect later']);
    },
  );

  testWidgets(
    'Enter selects the highlighted inline command instead of inserting a '
    'newline',
    (tester) async {
      CodeLabCommandAction? selected;

      await tester.pumpWidget(
        FluentApp(
          home: CodeLabPromptComposer(
            onSubmit: (_) {},
            commandActions: CodeLabCommandAction.defaults,
            onCommandSelected: (action) => selected = action,
          ),
        ),
      );

      await tester.enterText(find.byType(EditableText), '/ne');
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(selected?.id, 'new');
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        isEmpty,
      );
      expect(find.byType(CodeLabCommandPaletteSurface), findsNothing);
    },
  );

  testWidgets(
    'Enter on a highlighted unavailable command in the inline palette does '
    'nothing',
    (tester) async {
      CodeLabCommandAction? selected;

      await tester.pumpWidget(
        FluentApp(
          home: CodeLabPromptComposer(
            onSubmit: (_) {},
            commandActions: CodeLabCommandAction.defaults,
            onCommandSelected: (action) => selected = action,
          ),
        ),
      );

      await tester.enterText(find.byType(EditableText), '/pl');
      await tester.pump();

      // `/plan` is the only match for "pl" and it's unavailable.
      expect(
        CodeLabCommandAction.filter(
          CodeLabCommandAction.defaults,
          '/pl',
        ).single.id,
        'plan',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(selected, isNull);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        '/pl',
      );
      expect(find.byType(CodeLabCommandPaletteSurface), findsOneWidget);
    },
  );

  // change `composer-enter-to-send` (D1–D4, D7): Enter отправляет prompt.
  group('Enter в композере', () {
    // Пробный `Focus` над композером видит только то, что композер не
    // поглотил (`ignored`): так проверяется, поглощено ли событие.
    Widget host({
      required void Function(String) onSubmit,
      List<LogicalKeyboardKey>? seen,
      bool shortcutsEnabled = true,
      bool withCommands = false,
      ValueChanged<CodeLabCommandAction>? onCommand,
    }) => FluentApp(
      home: Focus(
        canRequestFocus: false,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent) seen?.add(event.logicalKey);
          return KeyEventResult.ignored;
        },
        child: CodeLabPromptComposer(
          onSubmit: onSubmit,
          shortcutsEnabled: shortcutsEnabled,
          commandActions: withCommands
              ? CodeLabCommandAction.defaults
              : const [],
          onCommandSelected: withCommands ? (onCommand ?? (_) {}) : null,
        ),
      ),
    );

    String textOf(WidgetTester tester) =>
        tester.widget<EditableText>(find.byType(EditableText)).controller.text;

    for (final (name, key) in [
      ('Enter', LogicalKeyboardKey.enter),
      ('numpad Enter', LogicalKeyboardKey.numpadEnter),
    ]) {
      testWidgets('$name отправляет prompt и очищает поле', (tester) async {
        String? submitted;
        final seen = <LogicalKeyboardKey>[];
        await tester.pumpWidget(
          host(onSubmit: (p) => submitted = p, seen: seen, withCommands: true),
        );
        await tester.enterText(find.byType(EditableText), 'hello');
        await tester.pump();

        await tester.sendKeyEvent(key);
        await tester.pump();

        expect(submitted, 'hello');
        expect(textOf(tester), isEmpty);
        expect(seen, isEmpty, reason: 'событие поглощено композером');
      });

      testWidgets('$name при открытой палитре выбирает команду, а не '
          'отправляет', (tester) async {
        String? submitted;
        CodeLabCommandAction? selected;
        final seen = <LogicalKeyboardKey>[];
        await tester.pumpWidget(
          host(
            onSubmit: (p) => submitted = p,
            seen: seen,
            withCommands: true,
            onCommand: (a) => selected = a,
          ),
        );
        await tester.enterText(find.byType(EditableText), '/ne');
        await tester.pump();
        expect(find.byType(CodeLabCommandPaletteSurface), findsOneWidget);

        await tester.sendKeyEvent(key);
        await tester.pump();

        expect(selected?.id, 'new');
        expect(submitted, isNull, reason: 'prompt "/ne" не отправляется');
        expect(textOf(tester), isEmpty);
        expect(seen, isEmpty, reason: 'перенос строки не вставляется');
      });
    }

    testWidgets('автоповтор Enter при открытой палитре выбирает команду '
        'один раз и не отправляет prompt', (tester) async {
      const deploy = CodeLabCommandAction(
        id: 'agent-deploy',
        label: 'deploy',
        slashCommand: '/deploy',
        description: 'Deploy the app',
        icon: FluentIcons.robot,
        source: CodeLabCommandSource.agent,
      );
      var submits = 0;
      var selections = 0;
      final seen = <LogicalKeyboardKey>[];
      await tester.pumpWidget(
        FluentApp(
          home: Focus(
            canRequestFocus: false,
            onKeyEvent: (_, event) {
              if (event is! KeyUpEvent) seen.add(event.logicalKey);
              return KeyEventResult.ignored;
            },
            child: CodeLabPromptComposer(
              onSubmit: (_) => submits++,
              commandActions: const [deploy],
              onCommandSelected: (_) => selections++,
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(EditableText), '/dep');
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(selections, 1);
      expect(submits, 0, reason: 'повтор не шлёт команду без аргументов');
      expect(seen, isEmpty, reason: 'и down, и повтор поглощены');
    });

    testWidgets('автоповтор Enter после выбора команды (палитра закрыта, в '
        'поле «/deploy ») не отправляет черновик', (tester) async {
      var submits = 0;
      await tester.pumpWidget(host(onSubmit: (_) => submits++));
      await tester.enterText(find.byType(EditableText), '/deploy ');
      await tester.pump();
      // Палитра закрыта пробелом; первый Enter уже «выполнил действие»
      // (в приложении это выбор команды), остаётся только удержание.
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(submits, 0);
      expect(textOf(tester), '/deploy ');
    });

    testWidgets('Enter с фокусом на кнопке Cancel вызывает onCancel, а не '
        'отправляет prompt', (tester) async {
      // Оракул (ревью, п.2): `Focus(onKeyEvent)` обёрнут вокруг всего тела.
      // Без гейта по primary-фокусу Enter на кнопке уходил в `_submit`
      // (баг подтверждён), поэтому обработчик действует только в поле.
      var submits = 0;
      var cancels = 0;
      await tester.pumpWidget(
        FluentApp(
          home: CodeLabPromptComposer(
            onSubmit: (_) => submits++,
            onCancel: () => cancels++,
            canCancel: true,
          ),
        ),
      );
      await tester.enterText(find.byType(EditableText), 'hello');
      await tester.pump();
      // Фокус узла самой кнопки (Focus внутри неё), а не ближайшего предка.
      final buttonFocus = tester.widget<Focus>(
        find
            .descendant(
              of: find.byKey(const ValueKey('composer-cancel-button')),
              matching: find.byType(Focus),
            )
            .first,
      );
      (buttonFocus.focusNode ??
              Focus.of(
                tester.element(
                  find
                      .descendant(
                        of: find.byKey(
                          const ValueKey('composer-cancel-button'),
                        ),
                        matching: find.byType(Focus),
                      )
                      .first,
                ),
              ))
          .requestFocus();
      await tester.pump();
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isFalse,
        reason: 'фокус действительно ушёл с поля на кнопку',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      // Fluent-кнопка держит таймер подсветки нажатия.
      await tester.pumpAndSettle();

      expect(
        FocusManager.instance.primaryFocus?.context?.widget,
        isNot(isA<EditableText>()),
      );
      expect(submits, 0, reason: 'Enter на кнопке не отправляет prompt');
      expect(cancels, 1);
    });

    testWidgets('Shift+Enter не отправляет prompt и не очищает поле', (
      tester,
    ) async {
      String? submitted;
      final seen = <LogicalKeyboardKey>[];
      await tester.pumpWidget(
        host(onSubmit: (p) => submitted = p, seen: seen, withCommands: true),
      );
      await tester.enterText(find.byType(EditableText), 'hello');
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      expect(submitted, isNull);
      expect(textOf(tester), 'hello');
      // Событие не поглощено — перенос строки вставит само поле (реальную
      // вставку виджет-тест не наблюдает, проверяется вручную, 5.1).
      expect(seen, contains(LogicalKeyboardKey.enter));
    });

    testWidgets('Enter на пустом тексте ничего не отправляет, но событие '
        'поглощается', (tester) async {
      var submits = 0;
      final seen = <LogicalKeyboardKey>[];
      await tester.pumpWidget(host(onSubmit: (_) => submits++, seen: seen));
      await tester.enterText(find.byType(EditableText), '   ');
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(submits, 0);
      expect(seen, isEmpty, reason: 'иначе поле вставило бы пустую строку');
    });

    testWidgets('Enter при IME-композиции не отправляет и не поглощается', (
      tester,
    ) async {
      var submits = 0;
      final seen = <LogicalKeyboardKey>[];
      await tester.pumpWidget(host(onSubmit: (_) => submits++, seen: seen));
      await tester.showKeyboard(find.byType(EditableText));
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'ni',
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange(start: 0, end: 2),
        ),
      );
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(submits, 0);
      expect(seen, contains(LogicalKeyboardKey.enter));
    });

    testWidgets('Cmd/Ctrl+Enter по-прежнему отправляет', (tester) async {
      String? submitted;
      await tester.pumpWidget(host(onSubmit: (p) => submitted = p));
      await tester.enterText(find.byType(EditableText), 'both');
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();

      expect(submitted, 'both');
    });

    testWidgets('при shortcutsEnabled: false Enter не отправляет', (
      tester,
    ) async {
      var submits = 0;
      await tester.pumpWidget(
        host(onSubmit: (_) => submits++, shortcutsEnabled: false),
      );
      await tester.enterText(find.byType(EditableText), 'hello');
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
      await tester.pump();

      expect(submits, 0);
    });
  });

  testWidgets('selecting a command from the inline palette clears the '
      'trigger fragment', (tester) async {
    CodeLabCommandAction? selected;

    await tester.pumpWidget(
      FluentApp(
        // The inline palette floats above the composer via an
        // `OverlayPortal`, so — like the real main pane, where the
        // composer sits at the bottom of the screen with content above
        // it — this needs room above the composer for the tap target to
        // land on-screen.
        home: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            CodeLabPromptComposer(
              onSubmit: (_) {},
              commandActions: CodeLabCommandAction.defaults,
              onCommandSelected: (action) => selected = action,
            ),
          ],
        ),
      ),
    );

    await tester.enterText(find.byType(EditableText), '/ne');
    await tester.pump();

    await tester.tap(find.text('/new'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(selected?.id, 'new');
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      isEmpty,
    );
    expect(find.byType(CodeLabCommandPaletteSurface), findsNothing);
  });

  testWidgets('deleting the triggering slash closes the inline palette without '
      'executing a command', (tester) async {
    CodeLabCommandAction? selected;

    await tester.pumpWidget(
      FluentApp(
        home: CodeLabPromptComposer(
          onSubmit: (_) {},
          commandActions: CodeLabCommandAction.defaults,
          onCommandSelected: (action) => selected = action,
        ),
      ),
    );

    await tester.enterText(find.byType(EditableText), '/ne');
    await tester.pump();
    expect(find.byType(CodeLabCommandPaletteSurface), findsOneWidget);

    await tester.enterText(find.byType(EditableText), '/n');
    await tester.pump();
    expect(find.byType(CodeLabCommandPaletteSurface), findsOneWidget);

    await tester.enterText(find.byType(EditableText), '');
    await tester.pump();

    expect(find.byType(CodeLabCommandPaletteSurface), findsNothing);
    expect(selected, isNull);
  });

  testWidgets(
    "shows a selected agent command's input hint as a suffix until the "
    'user types past it',
    (tester) async {
      const deploy = CodeLabCommandAction(
        id: 'agent-deploy',
        label: 'deploy',
        slashCommand: '/deploy',
        description: 'Deploy the app',
        icon: FluentIcons.robot,
        source: CodeLabCommandSource.agent,
        hint: 'target environment',
      );

      await tester.pumpWidget(
        FluentApp(
          home: CodeLabPromptComposer(
            onSubmit: (_) {},
            commandActions: [deploy],
            onCommandSelected: (_) {},
          ),
        ),
      );

      expect(find.text('target environment'), findsNothing);

      await tester.enterText(find.byType(EditableText), '/deploy ');
      await tester.pump();

      expect(find.text('target environment'), findsOneWidget);

      await tester.enterText(find.byType(EditableText), '/deploy prod');
      await tester.pump();

      expect(find.text('target environment'), findsNothing);
    },
  );

  testWidgets('does not render a config options row when the list is empty', (
    tester,
  ) async {
    await tester.pumpWidget(
      FluentApp(home: CodeLabPromptComposer(onSubmit: (_) {})),
    );

    expect(
      find.byKey(const ValueKey('composer-config-options-row')),
      findsNothing,
    );
  });

  testWidgets(
    'renders one chip per config option in the declared order with its '
    'current value',
    (tester) async {
      const modelOption = CodeLabConfigOption(
        id: 'model',
        name: 'Model',
        currentValue: 'gpt-5',
        values: [
          CodeLabConfigOptionValue(value: 'gpt-5', name: 'GPT-5'),
          CodeLabConfigOptionValue(value: 'gpt-4', name: 'GPT-4'),
        ],
      );
      const modeOption = CodeLabConfigOption(
        id: 'mode',
        name: 'Session Mode',
        currentValue: 'ask',
        values: [CodeLabConfigOptionValue(value: 'ask', name: 'Ask')],
      );

      await tester.pumpWidget(
        FluentApp(
          home: CodeLabPromptComposer(
            onSubmit: (_) {},
            configOptions: const [modelOption, modeOption],
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('composer-config-options-row')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('composer-config-option-model')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('composer-config-option-mode')),
        findsOneWidget,
      );
      expect(find.text('GPT-5'), findsOneWidget);
      expect(find.text('Ask'), findsOneWidget);

      final modelChip = tester.getTopLeft(
        find.byKey(const ValueKey('composer-config-option-model')),
      );
      final modeChip = tester.getTopLeft(
        find.byKey(const ValueKey('composer-config-option-mode')),
      );
      expect(modelChip.dx, lessThan(modeChip.dx));
    },
  );

  testWidgets('selecting a value from a config option chip calls '
      'onConfigOptionSelected with the configId and chosen value', (
    tester,
  ) async {
    String? selectedConfigId;
    String? selectedValue;
    const modelOption = CodeLabConfigOption(
      id: 'model',
      name: 'Model',
      currentValue: 'gpt-5',
      values: [
        CodeLabConfigOptionValue(value: 'gpt-5', name: 'GPT-5'),
        CodeLabConfigOptionValue(value: 'gpt-4', name: 'GPT-4'),
      ],
    );

    await tester.pumpWidget(
      FluentApp(
        home: CodeLabPromptComposer(
          onSubmit: (_) {},
          configOptions: const [modelOption],
          onConfigOptionSelected: (configId, value) {
            selectedConfigId = configId;
            selectedValue = value;
          },
        ),
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('composer-config-option-model')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('GPT-4'));
    await tester.pumpAndSettle();

    expect(selectedConfigId, 'model');
    expect(selectedValue, 'gpt-4');
  });

  testWidgets(
    'replaces the config options row entirely when a new list is provided',
    (tester) async {
      const modelOption = CodeLabConfigOption(
        id: 'model',
        name: 'Model',
        currentValue: 'gpt-5',
        values: [CodeLabConfigOptionValue(value: 'gpt-5', name: 'GPT-5')],
      );
      const modeOption = CodeLabConfigOption(
        id: 'mode',
        name: 'Session Mode',
        currentValue: 'ask',
        values: [CodeLabConfigOptionValue(value: 'ask', name: 'Ask')],
      );

      await tester.pumpWidget(
        FluentApp(
          home: CodeLabPromptComposer(
            onSubmit: (_) {},
            configOptions: const [modelOption],
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('composer-config-option-model')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('composer-config-option-mode')),
        findsNothing,
      );

      await tester.pumpWidget(
        FluentApp(
          home: CodeLabPromptComposer(
            onSubmit: (_) {},
            configOptions: const [modeOption],
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('composer-config-option-model')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('composer-config-option-mode')),
        findsOneWidget,
      );
    },
  );

  testWidgets('renders compact tool call status details', (tester) async {
    await tester.pumpWidget(
      const FluentApp(
        home: CodeLabToolCallSummary(
          name: 'edit',
          target: 'lib/main.dart',
          status: CodeLabToolCallStatus.failed,
          detail: 'permission denied',
        ),
      ),
    );

    expect(find.text('Failed'), findsOneWidget);
    expect(find.text('edit - lib/main.dart'), findsOneWidget);
    expect(find.text('permission denied'), findsOneWidget);
  });

  testWidgets('renders summary tool calls without target or detail', (
    tester,
  ) async {
    await tester.pumpWidget(
      const FluentApp(
        home: CodeLabToolCallSummary(
          name: 'edit',
          target: 'lib/main.dart',
          status: CodeLabToolCallStatus.running,
          detail: 'permission pending',
          viewMode: CodeLabViewMode.summary,
        ),
      ),
    );

    expect(find.text('Running'), findsOneWidget);
    expect(find.text('edit'), findsOneWidget);
    expect(find.text('edit - lib/main.dart'), findsNothing);
    expect(find.text('permission pending'), findsNothing);
  });

  testWidgets('renders verbose tool calls with target and detail rows', (
    tester,
  ) async {
    await tester.pumpWidget(
      const FluentApp(
        home: CodeLabToolCallSummary(
          name: 'edit',
          target: 'lib/main.dart',
          status: CodeLabToolCallStatus.succeeded,
          detail: 'applied patch',
          viewMode: CodeLabViewMode.verbose,
        ),
      ),
    );

    expect(find.text('Done'), findsOneWidget);
    expect(find.text('edit'), findsOneWidget);
    expect(find.text('lib/main.dart'), findsOneWidget);
    expect(find.text('applied patch'), findsOneWidget);
  });

  testWidgets('renders connection status with transport and profile labels', (
    tester,
  ) async {
    await tester.pumpWidget(
      const FluentApp(
        home: CodeLabConnectionStatusRow(
          status: CodeLabConnectionStatus.connected,
          transportLabel: 'stdio',
          profileLabel: 'Codelab Agent',
          detail: 'ready',
        ),
      ),
    );

    expect(find.text('Connected'), findsOneWidget);
    expect(find.text('stdio'), findsOneWidget);
    expect(find.text('Codelab Agent'), findsOneWidget);
    expect(find.text('ready'), findsOneWidget);
  });

  testWidgets('selects approval option by id', (tester) async {
    String? selected;

    await tester.pumpWidget(
      FluentApp(
        home: CodeLabApprovalOptionGroup(
          selectedOptionId: 'allow_once',
          onSelected: (optionId) => selected = optionId,
          options: const [
            CodeLabApprovalOption(
              id: 'allow_once',
              label: 'Allow once',
              kind: CodeLabApprovalOptionKind.allowOnce,
              description: 'Run once for this prompt turn.',
              tone: CodeLabTone.warning,
            ),
            CodeLabApprovalOption(
              id: 'reject',
              label: 'Reject',
              kind: CodeLabApprovalOptionKind.rejectOnce,
              description: 'Deny the request.',
              tone: CodeLabTone.danger,
            ),
          ],
        ),
      ),
    );

    await tester.tap(find.text('Reject'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(selected, 'reject');
    expect(find.text('Review'), findsOneWidget);
    expect(find.text('Risk'), findsOneWidget);
  });

  testWidgets(
    'binds no keyboard shortcut of its own (D14): the former Ctrl keys select nothing',
    (tester) async {
      final selected = <String>[];

      await tester.pumpWidget(
        FluentApp(
          home: CodeLabApprovalOptionGroup(
            onSelected: selected.add,
            options: const [
              CodeLabApprovalOption(
                id: 'allow_once',
                label: 'Allow once',
                kind: CodeLabApprovalOptionKind.allowOnce,
              ),
              CodeLabApprovalOption(
                id: 'allow_always',
                label: 'Allow always',
                kind: CodeLabApprovalOptionKind.allowAlways,
              ),
              CodeLabApprovalOption(
                id: 'reject_once',
                label: 'Reject once',
                kind: CodeLabApprovalOptionKind.rejectOnce,
              ),
              CodeLabApprovalOption(
                id: 'reject_always',
                label: 'Reject always',
                kind: CodeLabApprovalOptionKind.rejectAlways,
              ),
            ],
          ),
        ),
      );

      // Группа не берёт фокус сама (change `fix-approval-focus`, D1):
      // пользователь доводит его до первой кнопки клавишей Tab.
      await tabTo(
        tester,
        find.byKey(approvalOptionKey(CodeLabApprovalOptionKind.allowOnce)),
      );

      Future<void> pressWithModifiers(
        LogicalKeyboardKey trigger, {
        bool alt = false,
      }) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        if (alt) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        }
        await tester.sendKeyEvent(trigger);
        if (alt) {
          await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        }
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump(const Duration(milliseconds: 100));
      }

      await pressWithModifiers(LogicalKeyboardKey.enter);
      await pressWithModifiers(LogicalKeyboardKey.enter, alt: true);
      await pressWithModifiers(LogicalKeyboardKey.backspace);
      await pressWithModifiers(LogicalKeyboardKey.backspace, alt: true);

      // Итерация 7 (D14): локальных клавиш у группы нет; ответ с клавиатуры
      // даёт только рабочее место.
      expect(selected, isEmpty);
    },
  );

  // Подписи вариантов — свободный текст агента, поэтому кнопку находят по
  // ключу вида: подписи Dart-агента здесь намеренно не совпадают с видом.
  testWidgets('keys each option button by its kind', (tester) async {
    final selected = <String>[];

    await tester.pumpWidget(
      FluentApp(
        home: CodeLabApprovalOptionGroup(
          onSelected: selected.add,
          options: const [
            CodeLabApprovalOption(
              id: 'a1',
              label: 'Allow once',
              kind: CodeLabApprovalOptionKind.allowOnce,
            ),
            CodeLabApprovalOption(
              id: 'a2',
              label: 'Always allow echo *',
              kind: CodeLabApprovalOptionKind.allowAlways,
            ),
            CodeLabApprovalOption(
              id: 'r1',
              label: 'Reject',
              kind: CodeLabApprovalOptionKind.rejectOnce,
            ),
            CodeLabApprovalOption(
              id: 'r2',
              label: 'Always reject echo *',
              kind: CodeLabApprovalOptionKind.rejectAlways,
            ),
          ],
        ),
      ),
    );

    for (final kind in CodeLabApprovalOptionKind.values) {
      expect(find.byKey(approvalOptionKey(kind)), findsOneWidget);
    }
    expect(
      find.byKey(const ValueKey('approval-option-allow_always')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(approvalOptionKey(CodeLabApprovalOptionKind.rejectAlways)),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(selected, ['r2']);
  });

  testWidgets('a non-English label without allow/reject words still gets the '
      'shortcut its kind implies', (tester) async {
    // Вариант выбирается по `kind`, а не по подписи агента (spec «Approval
    // options are rendered and bound to shortcuts by kind»); после итерации 7
    // `CodeLabApprovalShortcuts` даёт только вариант по виду и подсказку.
    const options = [
      CodeLabApprovalOption(
        id: 'opt_1',
        label: 'Разрешить',
        kind: CodeLabApprovalOptionKind.allowOnce,
      ),
      CodeLabApprovalOption(
        id: 'opt_2',
        label: 'Отклонить',
        kind: CodeLabApprovalOptionKind.rejectOnce,
      ),
    ];
    final shortcuts = CodeLabApprovalShortcuts(options);

    expect(shortcuts.allowOnceId, 'opt_1');
    expect(shortcuts.rejectOnceId, 'opt_2');
    expect(shortcuts.labelFor('opt_1'), '⌘Y');
    expect(shortcuts.labelFor('opt_2'), '⌥⌘Z');
    expect(shortcuts.spokenFor('opt_2'), 'Option+Cmd+Z');
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  group('CodeLabConnectionBanner', () {
    Widget host(CodeLabConnectionBannerStatus status) => FluentApp(
      home: ScaffoldPage(
        content: CodeLabConnectionBanner(
          status: status,
          message: 'agent process exited',
          onReconnect: () {},
          onConfigureConnection: () {},
        ),
      ),
    );

    testWidgets('a lost connection shows its reason, Reconnect and settings, '
        'and cannot be dismissed', (tester) async {
      var reconnected = false;
      await tester.pumpWidget(
        FluentApp(
          home: ScaffoldPage(
            content: CodeLabConnectionBanner(
              status: CodeLabConnectionBannerStatus.lost,
              message: 'agent process exited',
              onReconnect: () => reconnected = true,
              onConfigureConnection: () {},
            ),
          ),
        ),
      );

      expect(find.text('Connection to the agent lost'), findsOneWidget);
      expect(find.text('agent process exited'), findsOneWidget);
      expect(find.text('Connection settings'), findsOneWidget);
      expect(find.byIcon(FluentIcons.chrome_close), findsNothing);

      await tester.tap(find.text('Reconnect'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(reconnected, isTrue);
    });

    testWidgets('a failed attempt offers Reconnect again', (tester) async {
      await tester.pumpWidget(host(CodeLabConnectionBannerStatus.failed));

      expect(find.text('Could not connect to the agent'), findsOneWidget);
      expect(find.text('Reconnect'), findsOneWidget);
    });

    testWidgets('an extra action sits before the standard ones (the host '
        'decides what it does; change add-provider-setup-ui, D26)', (
      tester,
    ) async {
      var pressed = 0;
      await tester.pumpWidget(
        FluentApp(
          home: ScaffoldPage(
            content: CodeLabConnectionBanner(
              status: CodeLabConnectionBannerStatus.failed,
              message: 'No model provider is configured.',
              onReconnect: () {},
              extraAction: CodeLabButton(
                key: const ValueKey('extra'),
                label: 'Add provider',
                emphasis: CodeLabButtonEmphasis.primary,
                onPressed: () => pressed++,
              ),
            ),
          ),
        ),
      );

      expect(find.text('Add provider'), findsOneWidget);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('extra'))).dx,
        lessThan(tester.getTopLeft(find.text('Reconnect')).dx),
      );
      await tester.tap(find.byKey(const ValueKey('extra')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(pressed, 1);
      // Основная кнопка одна: «Reconnect» с extra-действием не accent.
      final primaries = tester
          .widgetList<CodeLabButton>(find.byType(CodeLabButton))
          .where((b) => b.emphasis == CodeLabButtonEmphasis.primary);
      expect(primaries.map((b) => b.label), ['Add provider']);
    });

    testWidgets('reconnecting shows progress without actions', (tester) async {
      await tester.pumpWidget(host(CodeLabConnectionBannerStatus.reconnecting));

      expect(find.text('Reconnecting…'), findsOneWidget);
      expect(find.byType(ProgressRing), findsOneWidget);
      expect(find.text('Reconnect'), findsNothing);
      expect(find.text('Connection settings'), findsNothing);
    });
  });

  testWidgets('CodeLabTextDisclosure is collapsed until tapped', (
    tester,
  ) async {
    await tester.pumpWidget(
      const FluentApp(
        home: CodeLabTextDisclosure(label: 'Details', text: 'raw error'),
      ),
    );

    expect(find.text('raw error'), findsNothing);
    await tester.tap(find.text('Details'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('raw error'), findsOneWidget);
  });

  group('inline palette with a given search (change '
      'add-command-palette-agent-commands, D5)', () {
    const compact = CodeLabCommandAction(
      id: 'agent-compact',
      label: 'compact',
      slashCommand: '/compact',
      description: 'Compact the conversation',
      icon: FluentIcons.robot,
      source: CodeLabCommandSource.agent,
    );
    final newSession = CodeLabCommandAction.defaults.firstWhere(
      (a) => a.id == 'new',
    );

    Future<CodeLabCommandAction?> pickWithEnter(
      WidgetTester tester,
      String text,
      CodeLabCommandSearch search,
    ) async {
      CodeLabCommandAction? selected;
      await tester.pumpWidget(
        FluentApp(
          home: CodeLabPromptComposer(
            onSubmit: (_) {},
            commandActions: [...CodeLabCommandAction.defaults, compact],
            search: search,
            onCommandSelected: (action) => selected = action,
          ),
        ),
      );
      await tester.enterText(find.byType(EditableText), text);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      return selected;
    }

    testWidgets('the search result is what Enter picks', (tester) async {
      final selected = await pickWithEnter(
        tester,
        '/cpt',
        (query) => query == '/cpt' ? [compact] : const [],
      );

      expect(selected, compact);
    });

    testWidgets('Enter picks the first row shown: client section before '
        'agent section', (tester) async {
      final selected = await pickWithEnter(
        tester,
        '/n',
        (_) => [compact, newSession],
      );

      expect(selected, newSession);
    });
  });

  testWidgets('a new draftRevision re-applies the same initialPrompt after '
      'the user changed the text (change add-command-palette-agent-commands)', (
    tester,
  ) async {
    Widget composer(int revision) => FluentApp(
      home: CodeLabPromptComposer(
        onSubmit: (_) {},
        initialPrompt: '/compact ',
        draftRevision: revision,
      ),
    );
    String text() =>
        tester.widget<EditableText>(find.byType(EditableText)).controller.text;

    await tester.pumpWidget(composer(1));
    await tester.enterText(find.byType(EditableText), '');
    await tester.pumpWidget(composer(1));
    expect(text(), isEmpty);

    await tester.pumpWidget(composer(2));
    expect(text(), '/compact ');
  });
}
