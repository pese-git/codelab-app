// Раннер терминалов профиля (change `show-embedded-exec-output`, задача 2.5;
// spec `acp-client-kit` «Раннер терминалов профиля», design.md D6).
//
// Почему: встроенный агент должен исполнять `terminal/create` раннером моста
// (ENV-6), и kit не вправе подставить ему раннер приложения с окружением
// приложения ни по ошибке проводки, ни по умолчанию. Внешние профили
// остаются на раннере приложения.
//
// Красный до задачи 2.6: нет `TerminalRunnerSource`, поэтому файл не
// компилируется. Порядок событий задают `transport.sent` и ответы теста, без
// `Future.delayed`.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

const _embedded = EmbeddedProfile(
  id: 'embedded',
  label: 'Embedded',
  hostProfile: 'default',
);
const _stdio = StdioProfile(id: 'agent', label: 'Agent', command: 'agent');

/// Резолвер без `TerminalRunnerSource`: существующие резолверы не ломаются
/// (D6, проверка по `is`). Транспорты отдаёт по очереди.
base class _PlainResolver implements TransportResolver {
  _PlainResolver(this.transports);

  final List<FakeAcpTransport> transports;
  var _next = 0;

  @override
  bool supports(ConnectionProfile profile) => true;

  @override
  Future<AcpTransport> open(
    ConnectionProfile profile, {
    required String projectDirectory,
  }) async => transports[_next++];
}

/// Резолвер, отдающий раннер профиля.
final class _SourceResolver extends _PlainResolver
    implements TerminalRunnerSource {
  _SourceResolver(super.transports, this.runner);

  final TerminalProcessRunner? runner;

  @override
  TerminalProcessRunner? terminalRunnerFor(ConnectionProfile profile) => runner;
}

/// Источник раннера, чей `terminalRunnerFor` бросает исключение.
final class _ThrowingSourceResolver extends _PlainResolver
    implements TerminalRunnerSource {
  _ThrowingSourceResolver(super.transports);

  var throwing = false;

  @override
  TerminalProcessRunner? terminalRunnerFor(ConnectionProfile profile) {
    if (throwing) {
      throw StateError('source failed');
    }
    return null;
  }
}

enum _Via { connect, reconnect }

void main() {
  for (final via in _Via.values) {
    group('через ${via.name}', () {
      late FakeTerminalProcessRunner appRunner;
      late AcpClientApplication application;

      setUp(() {
        appRunner = FakeTerminalProcessRunner();
        application = AcpClientApplication(
          transport: FakeAcpTransport(),
          terminalProcessRunner: appRunner,
        );
        addTearDown(application.dispose);
      });

      /// Подключает [profile] (при `reconnect` — сначала обычным connect, затем
      /// переподключает) и возвращает транспорт актуального соединения.
      Future<(ClientWorkspace, FakeAcpTransport)> open(
        ConnectionProfile profile,
        _PlainResolver Function(List<FakeAcpTransport>) makeResolver,
      ) async {
        final transports = [FakeAcpTransport(), FakeAcpTransport()];
        final workspace = ClientWorkspace(
          backend: AcpClientBackend(application),
          resolvers: [makeResolver(transports)],
        );
        addTearDown(workspace.dispose);
        await workspace.restoreProject();
        await workspace.connect(profile, projectDirectory: '/work');
        if (via == _Via.connect) {
          return (workspace, transports.first);
        }
        await workspace.reconnect();
        return (workspace, transports.last);
      }

      bool terminalCapability(FakeAcpTransport transport) {
        final request = transport.sentMessages
            .whereType<JsonRpcRequest>()
            .lastWhere((r) => r.method == initializeMethod);
        return InitializeRequest.fromJson(
          request.params,
        ).clientCapabilities.terminal;
      }

      /// Создаёт сессию и шлёт `terminal/create`; возвращает ответ клиента.
      Future<JsonRpcResponse> createTerminal(
        ClientWorkspace workspace,
        FakeAcpTransport transport,
      ) async {
        final newRequest = transport.sent
            .where((m) => m is JsonRpcRequest && m.method == sessionNewMethod)
            .cast<JsonRpcRequest>()
            .first;
        final handle = workspace.newSession();
        transport.emitInbound(
          JsonRpcMessage.response(
            id: (await newRequest).id,
            result: {'sessionId': 's-1'},
          ),
        );
        await handle;

        final response = transport.sent
            .where(
              (m) =>
                  m is JsonRpcResponse && m.id == const JsonRpcId.integer(91),
            )
            .cast<JsonRpcResponse>()
            .first;
        transport.emitInbound(
          JsonRpcMessage.request(
            id: const JsonRpcId.integer(91),
            method: terminalCreateMethod,
            params: const CreateTerminalRequest(
              sessionId: SessionId('s-1'),
              command: 'cmd',
            ).toJson(),
          ),
        );
        return response;
      }

      test('встроенный профиль с раннером моста: terminal: true, '
          'terminal/create исполняет раннер моста', () async {
        final bridge = FakeTerminalProcessRunner();
        final (workspace, transport) = await open(
          _embedded,
          (t) => _SourceResolver(t, bridge),
        );

        expect(terminalCapability(transport), isTrue);
        final response = await createTerminal(workspace, transport);

        expect(response.error, isNull);
        expect(bridge.started, hasLength(1));
        expect(appRunner.started, isEmpty);
      });

      test('встроенный профиль без раннера: terminal: false, раннер '
          'приложения не вызывается', () async {
        final (workspace, transport) = await open(
          _embedded,
          _PlainResolver.new,
        );

        expect(terminalCapability(transport), isFalse);
        final response = await createTerminal(workspace, transport);

        expect(response.error, isNotNull);
        expect(appRunner.started, isEmpty);
      });

      test('встроенный профиль: резолвер реализует TerminalRunnerSource, но '
          'раннера не дал (null) — тоже terminal: false', () async {
        final (workspace, transport) = await open(
          _embedded,
          (t) => _SourceResolver(t, null),
        );

        expect(terminalCapability(transport), isFalse);
        await createTerminal(workspace, transport);
        expect(appRunner.started, isEmpty);
      });

      test('внешний профиль: раннер приложения, terminal: true', () async {
        final (workspace, transport) = await open(_stdio, _PlainResolver.new);

        expect(terminalCapability(transport), isTrue);
        final response = await createTerminal(workspace, transport);

        expect(response.error, isNull);
        expect(appRunner.started, hasLength(1));
      });
    });
  }

  // Сбой источника раннера — ошибка подключения, а не потерянное исключение
  // (§9, §12; ревью итерации 1, находка по `_terminalChoice` вне `try`).
  group('сбой источника раннера', () {
    late AcpClientApplication application;
    late _ThrowingSourceResolver resolver;
    late ClientWorkspace workspace;
    late List<FakeAcpTransport> transports;

    setUp(() async {
      application = AcpClientApplication(transport: FakeAcpTransport());
      addTearDown(application.dispose);
      transports = [FakeAcpTransport(), FakeAcpTransport()];
      resolver = _ThrowingSourceResolver(transports);
      workspace = ClientWorkspace(
        backend: AcpClientBackend(application),
        resolvers: [resolver],
      );
      addTearDown(workspace.dispose);
      await workspace.restoreProject();
    });

    test(
      'connect: исключение выходит наружу и публикуется как failed',
      () async {
        resolver.throwing = true;

        await expectLater(
          workspace.connect(_embedded, projectDirectory: '/work'),
          throwsA(isA<StateError>()),
        );

        expect(workspace.current.connection, isA<ConnectionFailed>());
      },
    );

    test(
      'reconnect: исключение выходит наружу и публикуется как failed',
      () async {
        await workspace.connect(_embedded, projectDirectory: '/work');
        resolver.throwing = true;

        await expectLater(workspace.reconnect(), throwsA(isA<StateError>()));

        expect(workspace.current.connection, isA<ConnectionFailed>());
      },
    );
  });
}
