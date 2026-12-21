// Красные тесты задачи 1.7 change `add-session-management-actions`: проводка
// `SessionOrganizationStore` в composition root app (design.md D19; spec
// acp-client-kit «Организация сессий клиента»).
//
// Почему обычный `test()`: файл настоящий, а в fake-async зоне `testWidgets`
// файловый ввод-вывод зависал бы (так же устроены тесты профилей и недавних
// проектов). Путь файла выводится из окружения шва
// `createCodeLabRootScope(environment:)`, `~/.codelab` разработчика не
// трогается.

import 'dart:io';

import 'package:cherrypick/cherrypick.dart' show Scope;
import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' show SessionId;
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_core/codelab_client_core.dart'
    show
        ClientWorkspace,
        InMemorySessionOrganizationStore,
        SessionOrganizationStore;
import 'package:codelab_client_io/codelab_client_io.dart'
    show JsonFileSessionOrganizationStore;
import 'package:codelab_desktop/app/app_scope.dart';
import 'package:codelab_desktop/app/connection_environment.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../features/workbench/application/shell_cubit_characterization/harness.dart';
import '../support/test_app_scope.dart';

void main() {
  late Directory home;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    home = await Directory.systemTemp.createTemp('codelab_scope_org_');
    addTearDown(() => home.delete(recursive: true));
  });

  Scope scopeWith({
    required Map<String, String> environment,
    SessionOrganizationStore? sessionOrganizationStore,
  }) {
    final scope = createCodeLabRootScope(
      transportFactory: FakeAcpTransport.new,
      environment: environment,
      directoryExists: (_) async => true,
      logDirectoryPath: home.path,
      sessionOrganizationStore: sessionOrganizationStore,
    );
    addTearDown(closeCodeLabRootScopeInTest);
    return scope;
  }

  test('the environment knows the session_organization.json path of the '
      'CODELAB_HOME and has none for an invalid home (D19)', () {
    final ok = ConnectionEnvironment.of({'CODELAB_HOME': home.path});
    expect(
      ok.sessionOrganizationPath,
      '${home.path}/session_organization.json',
    );

    final bad = ConnectionEnvironment.of({
      'CODELAB_HOME': '~bob/cl',
      'HOME': home.path,
    });
    expect(bad.sessionOrganizationPath, isNull);
    expect(bad.homeProblem, isNotEmpty);
  });

  test('a valid CODELAB_HOME: the store is the file shared with the CLI', () {
    final scope = scopeWith(environment: {'CODELAB_HOME': home.path});

    final store = scope.resolve<SessionOrganizationStore>();

    expect(store, isA<JsonFileSessionOrganizationStore>());
    expect(
      (store as JsonFileSessionOrganizationStore).path,
      '${home.path}/session_organization.json',
    );
  });

  test('an invalid CODELAB_HOME: organization lives in memory, no file is '
      'created', () {
    final scope = scopeWith(
      environment: {'CODELAB_HOME': '~bob/cl', 'HOME': home.path},
    );

    expect(
      scope.resolve<SessionOrganizationStore>(),
      isA<InMemorySessionOrganizationStore>(),
    );
    expect(Directory('${home.path}/cl').existsSync(), isFalse);
  });

  test('the seam sessionOrganizationStore: replaces the binding', () {
    final seam = InMemorySessionOrganizationStore();
    final scope = scopeWith(
      environment: {'CODELAB_HOME': home.path},
      sessionOrganizationStore: seam,
    );

    expect(identical(scope.resolve<SessionOrganizationStore>(), seam), isTrue);
  });

  test('the store reaches ClientWorkspace: a pin is written to it', () async {
    final seam = InMemorySessionOrganizationStore();
    final h = ShellHarness(sessionOrganizationStore: seam);
    await h.connect();
    await h.createSession('s-1');
    final workspace = h.binding.scope.resolve<ClientWorkspace>();

    await workspace.setSessionPinned(const SessionId('s-1'), true);

    final identity = workspace.current.profile!.id;
    final entries = await seam.load(identity);
    expect(entries.map((e) => (e.sessionId.value, e.pinned)), [('s-1', true)]);
  });
}
