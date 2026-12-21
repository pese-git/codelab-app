// Строка «Keep the computer awake while a session is working» на странице
// «General» (задача 3.3 change `add-session-management-actions`; spec
// app-settings «Запрет сна во время активной сессии на странице General»,
// «Страница «General»: состав и порядок»; design.md D6).
//
// Страница идёт через настоящее дерево app; порт блокировщика — двойник, а
// настройка хранится в `shared_preferences` (мок).

import 'package:codelab_desktop/app/codelab_app_widget.dart';
import 'package:codelab_desktop/app/navigation/navigation_cubit.dart';
import 'package:codelab_desktop/app/navigation/settings_page.dart';
import 'package:codelab_desktop/core/platform/keep_awake_preferences.dart';
import 'package:codelab_desktop/features/workbench/application/keep_awake_controller.dart';
import 'package:codelab_desktop/l10n/app_localizations_en.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/fake_system_sleep_blocker.dart';
import '../../../support/test_app_scope.dart';

/// Порт хранения, у которого запись можно сломать и починить.
final class _FlakyPreferences implements KeepAwakePreferences {
  bool failSave = true;
  final saves = <bool>[];

  @override
  Future<bool> load() async => true;

  @override
  Future<void> save(bool enabled) async {
    if (failSave) throw StateError('/secret/disk');
    saves.add(enabled);
  }
}

void main() {
  final en = AppLocalizationsEn();
  const rowKey = 'settings-general-keep-awake';
  const retryKey = 'settings-general-keep-awake-retry';

  Finder key(String value) => find.byKey(ValueKey(value));
  Finder toggle() =>
      find.descendant(of: key(rowKey), matching: find.byType(ToggleSwitch));

  late CodeLabTestBinding binding;

  Future<void> openGeneral(
    WidgetTester tester, {
    FakeSystemSleepBlocker? blocker,
    KeepAwakePreferences? preferences,
    Map<String, Object> prefs = const {},
  }) async {
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    binding = CodeLabTestBinding(
      project: '/workspace',
      settingsPages: const SettingsPages(
        available: {SettingsPage.connection, SettingsPage.general},
      ),
      preferences: prefs,
      systemSleepBlocker: blocker ?? FakeSystemSleepBlocker(),
      keepAwakePreferences: preferences,
    );
    await tester.pumpWidget(
      binding.bootstrap(child: const CodeLabApp(startOnLaunch: false)),
    );
    await binding.scope.resolve<NavigationCubit>().openSettings(
      page: SettingsPage.general,
      source: SettingsOpenSource.sidebar,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the row sits in «Startup and files» after Reopen and before '
      'No telemetry; on by default with the caption', (tester) async {
    await openGeneral(tester);

    expect(key(rowKey), findsOneWidget);
    expect(find.text(en.settingsGeneralKeepAwakeTitle), findsOneWidget);
    expect(find.text(en.settingsGeneralKeepAwakeDescription), findsOneWidget);
    expect(tester.widget<ToggleSwitch>(toggle()).checked, isTrue);
    expect(tester.widget<ToggleSwitch>(toggle()).onChanged, isNotNull);
    final tops = [
      for (final k in [
        'settings-general-language',
        'settings-general-reopen-last-project',
        rowKey,
        'settings-general-no-telemetry',
        'settings-general-about',
      ])
        tester.getTopLeft(key(k)).dy,
    ];
    expect(tops, [...tops]..sort());
  });

  testWidgets('a stored false shows the switch off', (tester) async {
    await openGeneral(tester, prefs: {kKeepAwakeKey: false});

    expect(tester.widget<ToggleSwitch>(toggle()).checked, isFalse);
  });

  testWidgets('switching off writes the value at once and applies it to the '
      'controller', (tester) async {
    await openGeneral(tester);

    await tester.tap(toggle());
    await tester.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kKeepAwakeKey), isFalse);
    expect(binding.scope.resolve<KeepAwakeController>().enabled, isFalse);

    await tester.tap(toggle());
    await tester.pumpAndSettle();
    expect(prefs.containsKey(kKeepAwakeKey), isFalse);
    expect(binding.scope.resolve<KeepAwakeController>().enabled, isTrue);
  });

  testWidgets('a save failure keeps the switch, shows the text and Retry; '
      'Retry writes', (tester) async {
    final flaky = _FlakyPreferences();
    await openGeneral(tester, preferences: flaky);

    await tester.tap(toggle());
    await tester.pumpAndSettle();

    expect(tester.widget<ToggleSwitch>(toggle()).checked, isFalse);
    expect(find.text(en.settingsGeneralKeepAwakeSaveFailed), findsOneWidget);
    expect(find.textContaining('secret'), findsNothing);

    flaky.failSave = false;
    await tester.tap(key(retryKey));
    await tester.pumpAndSettle();

    expect(flaky.saves, [false]);
    expect(key(retryKey), findsNothing);
  });

  testWidgets('an unsupported platform: the row stays, the switch is '
      'disabled with the explanation', (tester) async {
    await openGeneral(
      tester,
      blocker: FakeSystemSleepBlocker(isSupported: false),
    );

    expect(key(rowKey), findsOneWidget);
    expect(tester.widget<ToggleSwitch>(toggle()).onChanged, isNull);
    expect(find.text(en.settingsGeneralKeepAwakeUnsupported), findsOneWidget);
  });
}
