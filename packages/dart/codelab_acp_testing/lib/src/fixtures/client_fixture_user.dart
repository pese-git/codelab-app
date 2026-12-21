import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';

import '../fake_acp_transport.dart';
import 'client_conformance.dart';
import 'fixture.dart';

/// Пользователь клиента для прогона фикстур: выполняет действия, которые
/// порождают `c2a`-кадры фикстуры.
///
/// Почему: фикстура фиксирует кадры, но кадр клиента (`session/new`,
/// `session/prompt`, ответ на запрос разрешения) появляется только после
/// действия пользователя. Одинаковые действия нужны тестам ядра клиента и
/// тестам `codelab_client_core` (свойство проекции транскрипта, design D5 change
/// `extract-acp-client-kit`), поэтому драйвер общий.
///
/// Для чего: создаёт `AcpClientApplication` на портах окружения фикстуры и
/// по ожидаемому кадру вызывает нужный метод ядра клиента.
///
/// Как использовать:
///
/// ```dart
/// late ClientFixtureUser user;
/// final result = await runClientFixture(fixture, (env) {
///   user = ClientFixtureUser(env);
///   return user.app;
/// }, onBeforeExpect: (step) => user.act(step));
/// ```
///
/// Состояние сессии после прогона читается из [app]; итоги
/// `session/set_config_option` — из [configResults], ошибки хода — из
/// [promptErrors]. Закрывает [app] тест.
final class ClientFixtureUser {
  ClientFixtureUser(this.env)
    : app = AcpClientApplication(
        transport: FakeAcpTransport(),
        textFileReader: env.fileSystem,
        textFileWriter: env.fileSystem,
        terminalProcessRunner: env.terminal,
        // Хост, показывающий вывод фоновых задач, объявляет `background`;
        // фикстура задаёт это в `setup.clientCapabilities._meta.codelab`
        // (change `stream-background-job-output`, D8, D17).
        showBackgroundOutput: _declaresBackground(env.fixture),
      );

  static bool _declaresBackground(AcpFixture fixture) {
    final meta = fixture.setup.clientCapabilities?['_meta'];
    final codelab = meta is Map ? meta['codelab'] : null;
    return codelab is Map && codelab['background'] != null;
  }

  /// Итоги `_codelab/background/kill` по порядку: ответ агента или ошибка
  /// (исход сценария, а не сбой драйвера).
  final backgroundKillResults = <Object>[];

  final ClientFixtureEnvironment env;
  final AcpClientApplication app;

  /// Итоги вызовов `session/set_config_option` по порядку: ошибка или
  /// `null` при успехе.
  final configResults = <Object?>[];

  /// Ошибки `session/prompt`: ход, сорвавшийся у агента, клиент получает
  /// JSON-RPC ошибкой (agent-core §13.8) — это исход сценария, а не сбой
  /// действия пользователя.
  final promptErrors = <Object>[];

  /// Сырые результаты запроса журнала `_codelab/session/usage/ledger` по
  /// порядку (change `add-usage-ledger`, D9, задача 3.5) и его сбои.
  final usageLedgerResults = <UsageLedgerReply>[];
  final usageLedgerErrors = <Object>[];

  /// Итоги `_codelab/session/rename|archive|delete` по порядку (change
  /// `add-session-management-actions`, задача 9.1): `null` при успехе,
  /// иначе [SessionActionException] — отказ агента (`-32602`, `-32002`,
  /// `sessionBusy`) это исход сценария, а не сбой действия пользователя.
  final sessionActionResults = <SessionActionException?>[];

  /// Ошибки `session/load` по порядку: загрузка удалённой сессии даёт
  /// `-32002` (acp/session-delete) — исход сценария, а не сбой драйвера.
  final sessionLoadErrors = <Object>[];

  /// Страницы `session/list` по порядку (acp/session-archive,
  /// acp/session-delete): по ним тест сверяет `archived` и исчезновение
  /// удалённой строки.
  final sessionListPages = <SessionListPage>[];

  void act(ClientFixtureStep<AcpClientApplication> step) {
    final expected = step.expected;
    switch (expected['method']) {
      case 'initialize':
        step.track(app.connect(env.transport));
      case 'session/new':
        step.track(app.createSession(CreateSessionCommand(cwd: env.cwd)));
      case 'session/prompt':
        final params = expected['params']! as Map<String, Object?>;
        step.track(
          app
              .sendPrompt(
                SendPromptCommand(
                  sessionId: _session.id,
                  prompt: [
                    for (final block in params['prompt']! as List<Object?>)
                      ContentBlock.text(
                        text:
                            (block! as Map<String, Object?>)['text']! as String,
                      ),
                  ],
                ),
              )
              .then<void>((_) {}, onError: promptErrors.add),
        );
      case 'session/load':
        // id берётся из кадра: загружаемой сессии у клиента может ещё не быть
        // (acp/session-load-interrupted-turn начинается без session/new).
        final params = expected['params']! as Map<String, Object?>;
        step.track(
          app
              .loadSession(
                LoadSessionCommand(
                  sessionId: SessionId(params['sessionId']! as String),
                  cwd: env.cwd,
                ),
              )
              // Отказ агента (-32002 удалённой сессии) — исход сценария.
              .then<void>(
                (_) {},
                onError: (Object error) {
                  if (error is! AcpClientApplicationException) {
                    throw error;
                  }
                  sessionLoadErrors.add(error);
                },
              ),
        );
      case 'session/list':
        final params = expected['params']! as Map<String, Object?>;
        step.track(
          app
              .listSessions(cwd: params['cwd'] as String?)
              .then<void>(sessionListPages.add),
        );
      case '_codelab/session/rename':
        final params = expected['params']! as Map<String, Object?>;
        step.track(
          _sessionAction(
            app.requestRenameSession(
              sessionId: SessionId(params['sessionId']! as String),
              cwd: params['cwd']! as String,
              title: params['title']! as String,
            ),
          ),
        );
      case '_codelab/session/archive':
        final params = expected['params']! as Map<String, Object?>;
        step.track(
          _sessionAction(
            app.requestArchiveSession(
              sessionId: SessionId(params['sessionId']! as String),
              cwd: params['cwd']! as String,
              archived: params['archived']! as bool,
            ),
          ),
        );
      case '_codelab/session/delete':
        final params = expected['params']! as Map<String, Object?>;
        step.track(
          _sessionAction(
            app.requestDeleteSession(
              sessionId: SessionId(params['sessionId']! as String),
              cwd: params['cwd']! as String,
            ),
          ),
        );
      case '_codelab/session/usage/ledger':
        // Прямой вызов операции клиента (D9): сырой результат и поколение.
        final params = expected['params']! as Map<String, Object?>;
        step.track(
          app
              .requestUsageLedger(
                sessionId: _session.id,
                rebuild: params['rebuild'] == true,
              )
              .then<void>(
                usageLedgerResults.add,
                onError: usageLedgerErrors.add,
              ),
        );
      case '_codelab/background/kill':
        // Остановка из UI: `jobId` берётся из метки вызова, которую клиент
        // принял из кадров агента (D14), а не из кадра фикстуры.
        final params = expected['params']! as Map<String, Object?>;
        final sessionId = SessionId(params['sessionId']! as String);
        step.track(
          app
              .requestKillBackgroundJob(
                sessionId: sessionId,
                jobId: _backgroundJobId(sessionId),
              )
              .then<void>(
                backgroundKillResults.add,
                onError: backgroundKillResults.add,
              ),
        );
      case 'session/cancel':
        step.track(app.cancelTurn(CancelTurnCommand(sessionId: _session.id)));
      case 'session/set_config_option':
        final params = expected['params']! as Map<String, Object?>;
        step.track(
          app
              .setSessionConfigOption(
                SetSessionConfigOptionCommand(
                  sessionId: _session.id,
                  configId: SessionConfigId(params['configId']! as String),
                  value: SessionConfigValueId(params['value']! as String),
                ),
              )
              .then<void>(
                (_) => configResults.add(null),
                onError: (Object error) => configResults.add(error),
              ),
        );
      case null when _isPermissionAnswer(expected):
        final outcome =
            ((expected['result']! as Map)['outcome']! as Map<String, Object?>);
        final approval = _session.activeTurn!.approvals.values.singleWhere(
          (a) => !a.isResolved,
        );
        step.track(
          app.respondToPermission(
            outcome['outcome'] == 'selected'
                ? RespondToPermissionCommand.selected(
                    sessionId: _session.id,
                    approvalId: approval.id,
                    optionId: PermissionOptionId(
                      outcome['optionId']! as String,
                    ),
                  )
                : RespondToPermissionCommand.cancelled(
                    sessionId: _session.id,
                    approvalId: approval.id,
                  ),
          ),
        );
    }
  }

  /// Записывает итог запроса `sessionActions`: отказ агента не роняет прогон.
  Future<void> _sessionAction(Future<SessionActionReply> request) =>
      request.then<void>(
        (_) => sessionActionResults.add(null),
        onError: (Object error) {
          if (error is! SessionActionException) {
            throw error;
          }
          sessionActionResults.add(error);
        },
      );

  String _backgroundJobId(SessionId sessionId) {
    final session = app.sessions.singleWhere((s) => s.id == sessionId);
    for (final turn in session.turns) {
      for (final record in turn.toolCalls.values) {
        final job = record.backgroundMeta?['jobId'];
        if (job is String) {
          return job;
        }
      }
    }
    throw StateError('no background job in session ${sessionId.value}');
  }

  AcpSession get _session => app.sessions.single;

  bool _isPermissionAnswer(Map<String, Object?> frame) => switch (frame) {
    {'result': {'outcome': {'outcome': _}}} => true,
    _ => false,
  };
}
