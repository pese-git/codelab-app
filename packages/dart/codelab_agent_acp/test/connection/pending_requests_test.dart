import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_agent_acp/src/connection/pending_requests.dart';
import 'package:test/test.dart';

/// Учёт брошенных запросов в `PendingRequests` (красная фаза, change
/// `handle-late-terminal-create`, задача 1.1; spec «Поздний ответ на
/// terminal/create»; design.md D2, D4, D7).
///
/// Почему отдельный юнит-файл: гонки «ответ против таймаута», «таймаут против
/// отмены» и предел учёта проще и надёжнее проверять без сети и часов, на
/// самом реестре. Сценарии через соединение — `late_terminal_create_test.dart`.
void main() {
  final error = StateError('abandoned');

  JsonRpcResponse answer(JsonRpcId id) =>
      JsonRpcMessage.response(id: id, result: {'terminalId': 't-$id'})
          as JsonRpcResponse;

  group('abandon', () {
    test('ожидание завершается ошибкой, поздний ответ уходит в onLate '
        'и считается обработанным', () async {
      final pending = PendingRequests();
      final id = pending.nextId('term');
      final waiting = pending.expect(id);
      final late = <JsonRpcResponse>[];
      var evicted = 0;

      pending.abandon(id, error, onLate: late.add, onEvicted: () => evicted++);

      await expectLater(waiting, throwsA(same(error)));
      final response = answer(id);
      expect(pending.complete(response), isTrue);
      expect(late, [same(response)]);
      expect(evicted, 0);
    });

    test('повторный ответ с тем же id: false, onLate один раз', () {
      final pending = PendingRequests();
      final id = pending.nextId('term');
      pending.expect(id).ignore();
      var calls = 0;
      pending.abandon(id, error, onLate: (_) => calls++, onEvicted: () {});

      expect(pending.complete(answer(id)), isTrue);
      expect(pending.complete(answer(id)), isFalse);
      expect(calls, 1);
    });

    test('ответ пришёл раньше: abandon не заводит запись', () async {
      final pending = PendingRequests();
      final id = pending.nextId('term');
      final waiting = pending.expect(id);
      expect(pending.complete(answer(id)), isTrue);
      await waiting;
      var calls = 0;

      pending.abandon(id, error, onLate: (_) => calls++, onEvicted: () {});

      expect(pending.complete(answer(id)), isFalse);
      expect(calls, 0);
    });

    test('второй abandon того же id (таймаут и отмена) не заводит запись '
        'повторно', () {
      final pending = PendingRequests();
      final id = pending.nextId('term');
      pending.expect(id).ignore();
      var calls = 0;
      pending.abandon(id, error, onLate: (_) => calls++, onEvicted: () {});
      pending.abandon(id, error, onLate: (_) => calls += 10, onEvicted: () {});

      expect(pending.complete(answer(id)), isTrue);
      expect(pending.complete(answer(id)), isFalse);
      expect(calls, 1);
    });

    test('abandon id, снятого через fail, ничего не делает', () {
      final pending = PendingRequests();
      final id = pending.nextId('term');
      pending.expect(id).ignore();
      pending.fail(id, error);
      var calls = 0;

      pending.abandon(id, error, onLate: (_) => calls++, onEvicted: () {});

      expect(pending.complete(answer(id)), isFalse);
      expect(calls, 0);
    });
  });

  test('failAll очищает учёт: поздний ответ — false, без onLate и '
      'onEvicted', () {
    final pending = PendingRequests();
    final id = pending.nextId('term');
    pending.expect(id).ignore();
    var calls = 0;
    pending.abandon(
      id,
      error,
      onLate: (_) => calls++,
      onEvicted: () => calls += 100,
    );

    pending.failAll(error);

    expect(pending.complete(answer(id)), isFalse);
    expect(calls, 0);
  });

  test('предел: limit + 1 брошенных вытесняет самую старую запись', () {
    const limit = 3;
    final pending = PendingRequests(abandonedLimit: limit);
    final ids = <JsonRpcId>[];
    final late = <JsonRpcId>[];
    final evicted = <JsonRpcId>[];
    for (var i = 0; i <= limit; i++) {
      final id = pending.nextId('term');
      ids.add(id);
      pending.expect(id).ignore();
      pending.abandon(
        id,
        error,
        onLate: (response) => late.add(response.id),
        onEvicted: () => evicted.add(id),
      );
    }

    expect(evicted, [ids.first]);
    expect(pending.complete(answer(ids.first)), isFalse);
    for (final id in ids.skip(1)) {
      expect(pending.complete(answer(id)), isTrue);
    }
    expect(late, ids.skip(1).toList());
    expect(evicted, [ids.first]);
  });

  test('fail без изменений: поздний ответ — false', () async {
    final pending = PendingRequests();
    final id = pending.nextId('fs');
    final waiting = pending.expect(id);
    pending.fail(id, error);

    await expectLater(waiting, throwsA(same(error)));
    expect(pending.complete(answer(id)), isFalse);
  });

  test('предел по умолчанию — 64 записи', () {
    expect(PendingRequests().abandonedLimit, 64);
  });
}
