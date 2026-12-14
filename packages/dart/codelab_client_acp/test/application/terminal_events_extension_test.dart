// Расширение `terminalEvents` на стороне клиента: объявление и согласование
// (задача 2.1 change `stream-background-job-output`; spec acp-protocol-client
// «Объявление terminalEvents»: «Объявление клиента с терминалом», «Клиент без
// терминала», «Ответ агента не той версии»; design.md D4).
//
// Красные тесты: `CodelabExtensions.terminalEvents` и ключ в `initialize`
// появятся в задаче 2.2 (сейчас они заглушки). Порядок событий задан
// `FakeAcpTransport`, без таймеров.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

AgentCapabilities _agent(Object? terminalEvents) => AgentCapabilities(
  meta: {
    'codelab': {'terminalEvents': ?terminalEvents},
  },
);

void main() {
  late FakeAcpTransport transport;
  late AcpClientApplication client;

  /// Подключает клиента; [withTerminal] — есть ли исполнитель `terminal/*`.
  Future<ClientConnectionReady> connect({
    required bool withTerminal,
    AgentCapabilities capabilities = const AgentCapabilities(),
  }) async {
    transport = FakeAcpTransport()..initializeAgentCapabilities = capabilities;
    client = AcpClientApplication(
      transport: FakeAcpTransport(),
      terminalProcessRunner: withTerminal ? FakeTerminalProcessRunner() : null,
    );
    addTearDown(client.dispose);
    await client.connect(transport);
    return client.connectionState as ClientConnectionReady;
  }

  Map<String, Object?> sentCapabilities() {
    final init = transport.sentMessages.whereType<JsonRpcRequest>().firstWhere(
      (m) => m.method == initializeMethod,
    );
    return (init.params! as Map)['clientCapabilities']! as Map<String, Object?>;
  }

  Map<String, Object?> sentCodelabMeta() =>
      (sentCapabilities()['_meta']! as Map)['codelab']! as Map<String, Object?>;

  group('Объявление клиента', () {
    test('с терминалом: terminal true и terminalEvents version 1 вместе с '
        'прежними ключами, корневых полей не прибавляется', () async {
      await connect(withTerminal: true);

      expect(sentCapabilities()['terminal'], isTrue);
      final codelab = sentCodelabMeta();
      expect(codelab['terminalEvents'], {'version': 1});
      final previous =
          codelabClientExtensionsMeta['codelab']! as Map<String, Object?>;
      for (final entry in previous.entries) {
        expect(codelab[entry.key], entry.value, reason: entry.key);
      }
      expect(sentCapabilities().keys.toSet(), {'fs', 'terminal', '_meta'});
    });

    test('без терминала: terminal false и ключа terminalEvents нет', () async {
      await connect(withTerminal: false);

      expect(sentCapabilities()['terminal'], isFalse);
      expect(sentCodelabMeta(), isNot(contains('terminalEvents')));
    });

    test('общая константа codelabClientExtensionsMeta ключа terminalEvents '
        'не содержит: он зависит от terminal, а не от хоста', () {
      final codelab =
          codelabClientExtensionsMeta['codelab']! as Map<String, Object?>;

      expect(codelab, isNot(contains('terminalEvents')));
    });

    test('codelabClientExtensionsMetaFor: ключ только при terminal', () {
      final withTerminal =
          codelabClientExtensionsMetaFor(
                showBackgroundOutput: false,
                terminal: true,
              )['codelab']!
              as Map<String, Object?>;
      final without =
          codelabClientExtensionsMetaFor(
                showBackgroundOutput: false,
                terminal: false,
              )['codelab']!
              as Map<String, Object?>;

      expect(withTerminal['terminalEvents'], {'version': 1});
      expect(without, isNot(contains('terminalEvents')));
    });

    test('terminalEvents не зависит от флага background: оба ключа '
        'объявляются независимо', () {
      final both =
          codelabClientExtensionsMetaFor(
                showBackgroundOutput: true,
                terminal: true,
              )['codelab']!
              as Map<String, Object?>;

      expect(both['terminalEvents'], {'version': 1});
      expect(both['background'], {'version': 1});
    });
  });

  group('Согласование по ответу агента', () {
    for (final (name, value, expected) in <(String, Object?, bool)>[
      ('целая версия 1', {'version': 1}, true),
      ('версия 2', {'version': 2}, false),
      ('строковая версия', {'version': '1'}, false),
      ('без версии', <String, Object?>{}, false),
      ('не объект', true, false),
    ]) {
      test('ответ агента с $name: согласование $expected, initialize '
          'успешен', () async {
        final ready = await connect(
          withTerminal: true,
          capabilities: _agent(value),
        );

        expect(client.connectionState, isA<ClientConnectionReady>());
        expect(ready.codelabExtensions.terminalEvents, expected);
      });
    }

    test('ключа в ответе агента нет: не согласован', () async {
      final ready = await connect(withTerminal: true);

      expect(ready.codelabExtensions.terminalEvents, isFalse);
    });

    test('CodelabExtensions.parse: version 1 согласует, остальные ключи '
        'не затрагиваются', () {
      final parsed = CodelabExtensions.parse({
        'codelab': {
          'terminalEvents': {'version': 1},
          'usage': {'version': 1},
        },
      });

      expect(parsed.terminalEvents, isTrue);
      expect(parsed.usage, isTrue);
      expect(parsed.background, isFalse);
      expect(CodelabExtensions.parse(null).terminalEvents, isFalse);
    });
  });
}
