// Проверка 1.15 change `stream-background-job-output` (редакция 2026-12-14):
// проекция вывода фоновой задачи на фикстуре
// `acp/tool-exec-background-local-stream` — через
// `ToolCallView.backgroundOutput`, а не через публичное поле `SessionView`
// (D8, D17).
//
// Почему здесь, а не в `client_fixture_conformance_test.dart`:
// `conformance:client` живёт в `codelab_client_acp`, который не зависит от
// `codelab_client_core`, поэтому представление проверяется на том же
// драйвере `runClientFixture` (как `terminal_output_background_fixture_test`).
// Протокольная часть (доставка уведомлений ядром клиента, `kill`) остаётся
// в `_stateChecks` `codelab_client_acp`.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

const _fixtureId = 'acp/tool-exec-background-local-stream';

void main() {
  test('call_1: текст двух output, статус остановленной задачи и нет '
      'остановки после exit', () async {
    final fixture = loadFixtureCorpus().singleWhere((f) => f.id == _fixtureId);
    late ClientFixtureUser user;
    late ClientWorkspace workspace;
    final result = await runClientFixture<AcpClientApplication>(fixture, (env) {
      user = ClientFixtureUser(env);
      workspace = ClientWorkspace(
        backend: AcpClientBackend(user.app),
        resolvers: const [],
      );
      return user.app;
    }, onBeforeExpect: (step) => user.act(step));
    addTearDown(() async {
      await workspace.dispose();
      await user.app.dispose();
    });
    expect(result.skipped, isFalse, reason: result.skipReason);

    final view = workspace
        .session(const SessionId(standardFixtureSessionId))!
        .current;
    final calls = view.transcript.whereType<ToolCallItem>().where(
      (item) => item.toolCallId == const ToolCallId('call_1'),
    );
    expect(calls, hasLength(1));
    final details = calls.single.details!;
    expect(details.terminals, isEmpty);
    expect(
      details.backgroundOutput,
      isA<BackgroundJobOutputViewAvailable>()
          .having((v) => v.text, 'text', 'tick 1\ntick 2\n')
          .having((v) => v.truncated, 'truncated', isFalse)
          .having((v) => v.status, 'status', isA<TerminalStatusViewExited>()),
    );
    expect(details.canStopBackground, isFalse);
  });
}
