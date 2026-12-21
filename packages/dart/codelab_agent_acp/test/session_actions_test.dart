import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show JsonRpcNotification, JsonRpcResponse;
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/server_harness.dart';

/// Расширения `_codelab/session/rename`, `_codelab/session/archive` и
/// `_codelab/session/delete` и согласование `sessionActions` (agent-acp-server
/// «Расширения _codelab/session/rename, _codelab/session/archive и
/// _codelab/session/delete»; design.md change `add-session-management-actions`,
/// D2, D3, D5 «Коды ошибок», D14, D16, D17; задача 6.4).
///
/// Почему отдельный файл: три метода работают по `sessionId` без загрузки
/// сессии, и общая тема — согласование, матрица кодов ошибок и выдача
/// `archived`, а не одна из команд `session/*`.
void main() {
  ServerHarness? h;

  tearDown(() async => h?.dispose());

  const ulid = '01JB8Q2W6R9T3M5K7N1P4X8Z0C';
  const otherUlid = '01JB8Q2W6R9T3M5K7N1P4X8Z0D';
  const cwd = '/work/demo';

  const actionsClient = <String, Object?>{
    'fs': {'readTextFile': true, 'writeTextFile': true},
    'terminal': true,
    '_meta': {
      'codelab': {
        'sessionActions': {'version': 1},
      },
    },
  };

  Map<String, Object?>? codelabBlock(Map<String, Object?> result) {
    final caps = result['agentCapabilities']! as Map<String, Object?>;
    final meta = caps['_meta'] as Map<String, Object?>?;
    return meta?['codelab'] as Map<String, Object?>?;
  }

  /// Журнал не загруженной сессии: только заголовок.
  Future<void> seed(String id, {String at = cwd}) => h!.store.create(
    SessionHeader(
      id: SessionId(id),
      cwd: at,
      created: DateTime.utc(2026, 10, 25, 10),
      agent: const AgentInfo(name: 'codelab-agent', version: '0.1.0'),
    ),
  );

  Future<void> start({
    bool consent = true,
    Map<HostCapability, CapabilityState> narrow = const {},
    List<Map<String, Object?>> steps = const [],
    JournalStore? store,
  }) async {
    h = await ServerHarness.start(
      narrow: narrow,
      steps: steps,
      sessions: store,
    );
    await h!.initialize(clientCapabilities: consent ? actionsClient : null);
  }

  Future<JsonRpcResponse> call(String method, Map<String, Object?> params) =>
      h!.client.request(method, params);

  Future<JsonRpcResponse> rename(String id, String title, {String at = cwd}) =>
      call('_codelab/session/rename', {
        'sessionId': id,
        'cwd': at,
        'title': title,
      });

  Future<JsonRpcResponse> archive(
    String id,
    bool archived, {
    String at = cwd,
  }) => call('_codelab/session/archive', {
    'sessionId': id,
    'cwd': at,
    'archived': archived,
  });

  Future<JsonRpcResponse> delete(String id, {String at = cwd}) =>
      call('_codelab/session/delete', {'sessionId': id, 'cwd': at});

  Future<List<Map<String, Object?>>> listed() async {
    final response = await call('session/list', {'cwd': cwd});
    return [
      for (final item in response.resultMap['sessions']! as List)
        item! as Map<String, Object?>,
    ];
  }

  List<String> journalLines(String id) => [
    for (final line in h!.store.inner.textOf(SessionId(id))!.trim().split('\n'))
      line,
  ];

  group('согласование sessionActions', () {
    test('клиент объявил version 1, у агента персистентность: ключ в '
        'agentCapabilities._meta.codelab, остальные ключи на месте '
        '(сценарий «Расширение согласовано»)', () async {
      h = await ServerHarness.start();

      final response = await h!.initialize(clientCapabilities: actionsClient);

      final block = codelabBlock(response.resultMap)!;
      expect(block['sessionActions'], {'version': 1});
      // Базовый блок расширений не меняется: добавлен только ключ.
      expect(block.keys, containsAll(['tasks', 'usage', 'usageLedger']));
    });

    test('без объявления клиента блока нет, а методы отвечают -32601 '
        '(сценарий «Расширение не согласовано»)', () async {
      h = await ServerHarness.start();
      final response = await h!.initialize();
      await seed(ulid);

      expect(codelabBlock(response.resultMap), isNull);
      for (final answer in [
        await rename(ulid, 'Release prep'),
        await archive(ulid, true),
        await delete(ulid),
      ]) {
        expect(answer.errorCode, -32601);
      }
      expect(h!.store.inner.textOf(SessionId(ulid)), isNotNull);
    });

    test(
      'version не равная целому 1 не согласует расширение: 2, "1", 1.0',
      () async {
        for (final version in <Object?>[2, '1', 1.0]) {
          h = await ServerHarness.start();
          final response = await h!.initialize(
            clientCapabilities: {
              'terminal': true,
              '_meta': {
                'codelab': {
                  'sessionActions': {'version': version},
                },
              },
            },
          );

          expect(
            codelabBlock(response.resultMap)?['sessionActions'],
            isNull,
            reason: 'version: $version',
          );
          expect(
            (await rename(ulid, 'x')).errorCode,
            -32601,
            reason: 'version: $version',
          );
          await h!.dispose();
        }
        h = null;
      },
    );

    test('без sessionPersistence ключа нет и методы дают -32601 '
        '(сценарий «Без персистентности расширение не объявляется»; D3, '
        'D17)', () async {
      h = await ServerHarness.start(
        narrow: {
          HostCapability.sessionPersistence: const CapabilityOff('нет журнала'),
        },
      );
      final response = await h!.initialize(clientCapabilities: actionsClient);

      expect(codelabBlock(response.resultMap)?['sessionActions'], isNull);
      for (final answer in [
        await rename(ulid, 'x'),
        await archive(ulid, true),
        await delete(ulid),
      ]) {
        expect(answer.errorCode, -32601);
      }
    });

    test('до initialize методы отвечают -32601, а не -32600', () async {
      h = await ServerHarness.start();

      expect((await rename(ulid, 'x')).errorCode, -32601);
    });
  });

  group('rename', () {
    test('по id без загрузки: пустой результат, session_info source user, '
        'список отдаёт заголовок (сценарий «Переименование через '
        'расширение без загрузки»; D16)', () async {
      await start();
      await seed(ulid);

      final response = await rename(ulid, '  Release \n prep ');

      expect(response.error, isNull);
      expect(response.result, <String, Object?>{});
      expect(h!.core.runtime.mcpStatus(SessionId(ulid)), isNull);
      expect(journalLines(ulid).last, contains('"source":"user"'));
      expect((await listed()).single['title'], 'Release prep');
    });

    test('cwd — не ключ поиска: другой абсолютный cwd находит сессию по '
        'id (D5, Q6)', () async {
      await start();
      await seed(ulid);

      final response = await rename(ulid, 'Release prep', at: '/elsewhere');

      expect(response.error, isNull);
      expect((await listed()).single['title'], 'Release prep');
    });

    test('матрица D5: не ULID, не абсолютный cwd, пустой title, не строки '
        '→ -32602; журнал не меняется', () async {
      await start();
      await seed(ulid);
      final before = journalLines(ulid);

      for (final answer in [
        await rename('../x', 'T'),
        await rename('short', 'T'),
        await rename(ulid, 'T', at: 'relative'),
        await rename(ulid, '   '),
        await call('_codelab/session/rename', {
          'sessionId': ulid,
          'cwd': cwd,
          'title': 42,
        }),
        await call('_codelab/session/rename', {'sessionId': ulid, 'cwd': cwd}),
        await call('_codelab/session/rename', {
          'sessionId': 7,
          'cwd': cwd,
          'title': 'T',
        }),
      ]) {
        expect(answer.errorCode, -32602, reason: '${answer.error?.message}');
      }
      expect(journalLines(ulid), before);
    });

    test('несуществующая сессия с валидным ULID: -32002, журнал не '
        'создаётся (сценарий «Переименование несуществующей сессии даёт '
        '-32002»)', () async {
      await start();

      final response = await rename(otherUlid, 'T');

      expect(response.errorCode, -32002);
      expect(h!.store.inner.textOf(SessionId(otherUlid)), isNull);
    });

    test('отказ хранилища: -32603 без текста исключения', () async {
      await start();
      await seed(ulid);
      h!.store.appendFailure = StateError('disk secret-path-leak');

      final response = await rename(ulid, 'T');

      expect(response.errorCode, -32603);
      expect(response.error!.message, isNot(contains('secret-path-leak')));
    });
  });

  group('archive', () {
    test('по id без загрузки: пустой результат, список несёт archived в '
        '_meta.codelab, latest-wins (сценарий «Архивирование через '
        'расширение и выдача в списке»)', () async {
      await start();
      await seed(ulid);

      final first = await archive(ulid, true);
      final archived = await listed();
      final second = await archive(ulid, false);
      final restored = await listed();

      expect(first.error, isNull);
      expect(first.result, <String, Object?>{});
      expect(h!.core.runtime.mcpStatus(SessionId(ulid)), isNull);
      expect(archived.single['_meta'], {
        'codelab': {'archived': true},
      });
      expect(second.result, <String, Object?>{});
      expect(restored.single['_meta'], {
        'codelab': {'archived': false},
      });
    });

    test(
      'без согласования session/list не несёт _meta: ответ прежний '
      '(сценарий «session/list без согласования не несёт archived»)',
      () async {
        await start(consent: false);
        await seed(ulid);
        // Запись архива ядро делает напрямую: клиент без согласия метод не
        // вызывает.
        await h!.core.runtime.archiveSession(cwd, SessionId(ulid), true);

        final items = await listed();

        expect(items.single.containsKey('_meta'), isFalse);
      },
    );

    test('матрица D5: не ULID, не абсолютный cwd, не bool → -32602, '
        'несуществующая → -32002', () async {
      await start();

      expect((await archive('nope', true)).errorCode, -32602);
      expect((await archive(ulid, true, at: 'rel')).errorCode, -32602);
      expect(
        (await call('_codelab/session/archive', {
          'sessionId': ulid,
          'cwd': cwd,
          'archived': 'yes',
        })).errorCode,
        -32602,
      );
      expect((await archive(otherUlid, true)).errorCode, -32002);
    });

    test('открытая сессия: session_info_update с _meta.codelab.archived '
        'клиенту с согласием', () async {
      await start();
      final sessionId = await h!.newSession();

      await archive(sessionId, true);

      final frame = (await h!.client.next()) as JsonRpcNotification;
      final update = (frame.params! as Map)['update'] as Map;
      expect(update['sessionUpdate'], 'session_info_update');
      expect(update['_meta'], {
        'codelab': {'archived': true},
      });
      expect(update['updatedAt'], isA<String>());
      // Явный `title: null` стёр бы заголовок у совместимого клиента (ACP,
      // «session_info_update»): ключа в кадре быть не должно.
      expect(update.containsKey('title'), isFalse);
    });

    test('открытая сессия, клиент без согласия: кадра session_info_update '
        'нет', () async {
      await start(consent: false);
      final sessionId = await h!.newSession();

      await h!.core.runtime.archiveSession(cwd, SessionId(sessionId), true);
      await pumpEventQueue();

      expect(await h!.client.drain(), isEmpty);
    });
  });

  group('delete', () {
    test(
      'по id без загрузки: пустой результат, сессии нет ни в списке, '
      'ни в load; повтор и неизвестная — пустой результат (сценарии '
      '«Удаление через расширение», «Повторное удаление безопасно»)',
      () async {
        await start();
        await seed(ulid);

        final first = await delete(ulid);
        final load = await call('session/load', {
          'sessionId': ulid,
          'cwd': cwd,
          'mcpServers': <Object?>[],
        });

        expect(first.error, isNull);
        expect(first.result, <String, Object?>{});
        expect(await listed(), isEmpty);
        expect(load.errorCode, -32002);
        expect((await delete(ulid)).result, <String, Object?>{});
        expect((await delete(otherUlid)).result, <String, Object?>{});
      },
    );

    test('открытая простаивающая сессия: мост снимается, session/load даёт '
        '-32002, а не оживляет закрытую сессию', () async {
      await start();
      final sessionId = await h!.newSession();

      final response = await delete(sessionId);
      final load = await call('session/load', {
        'sessionId': sessionId,
        'cwd': cwd,
        'mcpServers': <Object?>[],
      });

      expect(response.result, <String, Object?>{});
      expect(load.errorCode, -32002);
    });

    test('занятая сессия: -32602 с data.codelab.reason sessionBusy, журнал '
        'не меняется (сценарий «Удаление занятой сессии»)', () async {
      await start(
        steps: [
          {'waitForCancel': true},
        ],
      );
      final sessionId = await h!.newSession();
      final turn = h!.prompt(sessionId, 'Hi');
      await pumpEventQueue();
      final before = journalLines(sessionId);

      final response = await delete(sessionId);

      expect(response.errorCode, -32602);
      expect(response.error!.data, {
        'codelab': {'reason': 'sessionBusy'},
      });
      expect(journalLines(sessionId), before);
      await h!.client.request('session/cancel', {'sessionId': sessionId});
      expect((await turn).resultMap, {'stopReason': 'cancelled'});
    });

    test('матрица D5: не ULID, не абсолютный cwd → -32602', () async {
      await start();

      expect((await delete('../x')).errorCode, -32602);
      expect((await delete(ulid, at: 'rel')).errorCode, -32602);
    });

    test('отказ хранилища: -32603', () async {
      final store = JournalStore();
      await start(store: store);
      await seed(ulid);
      // Сбой самого хранилища при удалении: открытой сессии нет, поэтому
      // append не вызывается; сбой даёт `delete` внешней обёртки.
      h!.store.deleteFailure = StateError('disk secret-path-leak');

      final response = await delete(ulid);

      expect(response.errorCode, -32603);
      expect(response.error!.message, isNot(contains('secret-path-leak')));
    });
  });
}
