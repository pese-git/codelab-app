import 'dart:io';

import 'package:codelab_desktop/app/app_scope.dart';
import 'package:codelab_desktop/app/connection_environment.dart';
import 'package:codelab_embedded/codelab_embedded.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../integration_test/support/e2e_agent.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('D3: only the five external transports carry embedded skip reasons', () {
    const expected = {
      'home-modes': null,
      'home-provider': null,
      'home-mcp-add': null,
      'home-mcp-disable': null,
      'home-onboarding': null,
      'home-skills': null,
      'home-skill-disable': null,
      'ws-env': 'ws-process',
      'ws-store': 'ws-process',
      'ws-readonly': 'ws-process',
      'ws-reconnect': 'ws-process',
      'stdio-mcp': 'stdio-process',
    };
    expect(
      DesktopScenario.values.map((s) => s.id),
      unorderedEquals(expected.keys),
    );
    for (final scenario in DesktopScenario.values) {
      final prefix = '[desktop:${scenario.id}] example';
      for (final kind in E2eAgentKind.values) {
        final reason = kind == E2eAgentKind.embedded
            ? expected[scenario.id]
            : null;
        expect(
          scenario.title('example', kind: kind),
          reason == null ? prefix : '$prefix [skipped: $reason]',
          reason: '$scenario / $kind',
        );
      }
    }
  });

  for (final kind in [E2eAgentKind.dart, E2eAgentKind.embedded]) {
    test('D2: $kind uses an isolated real home across restarts', () async {
      final project = await Directory.systemTemp.createTemp('desktop_project_');
      addTearDown(() => project.delete(recursive: true));
      final e2e = E2eAgent.forTesting(
        kind,
        environment: {
          'CODELAB_HOME': project.path,
          'CODELAB_CONFIG': '${project.path}/outside.yaml',
          'CODELAB_SECRET_OUTSIDE': 'outside',
          'HOME': project.path,
        },
      );
      final home = File(e2e.profilesPath).parent;
      expect(home.path, isNot(project.path));
      for (var attempt = 0; attempt < 2; attempt++) {
        final root = e2e.bootstrap(localHome: true) as CodeLabBootstrap;
        final scope = root.scope!;
        try {
          final vars = scope.resolve<ConnectionEnvironment>().variables;
          expect(vars['CODELAB_HOME'], home.path);
          expect(vars['HOME'], isNot(project.path));
          expect(vars, isNot(contains('CODELAB_CONFIG')));
          expect(vars, isNot(contains('CODELAB_SECRET_OUTSIDE')));
          final open = scope.resolve<EmbeddedAgentOpener>();
          Future<EmbeddedAgent> connect() =>
              open(cwd: project.path, hostProfile: 'embedded-app-desktop');
          if (attempt == 0) {
            await expectLater(
              connect(),
              throwsA(isA<EmbeddedAgentConfigException>()),
            );
            await File('${home.path}/config.yaml').writeAsString('''
agent:
  default_model: local/m
providers:
  local:
    kind: openai-compatible
    base_url: http://127.0.0.1:9/v1
    models:
      m:
        context_window: 32000
''');
          }
          final agent = await connect();
          await agent.dispose();
        } finally {
          await closeCodeLabRootScope();
        }
      }
      if (kind == E2eAgentKind.embedded) {
        // Штатный открыватель не должен стать неявным запасным вариантом.
        final root = e2e.bootstrap() as CodeLabBootstrap;
        addTearDown(closeCodeLabRootScope);
        final open = root.scope!.resolve<EmbeddedAgentOpener>();
        await expectLater(
          () => open(cwd: project.path, hostProfile: 'embedded-app-desktop'),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('launch'),
            ),
          ),
        );
      }
    });
  }
}
