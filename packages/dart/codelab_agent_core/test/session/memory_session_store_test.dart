import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'journal_lines.dart';
import 'session_store_contract.dart';

void main() {
  group('contract', () {
    sessionStoreContract(() async => MemorySessionStore());
  });

  test('the text of a journal is one JSON record per line', () async {
    final store = MemorySessionStore();
    const id = SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C');
    await store.create(
      SessionHeader(
        id: id,
        cwd: '/work/demo',
        created: DateTime.utc(2026, 10, 21, 8),
        agent: const AgentInfo(name: 'codelab-agent', version: '0.1.0'),
      ),
    );

    expect(store.textOf(id), '${header()}\n');
  });

  test('putText seeds a journal, open repairs it in memory', () async {
    final store = MemorySessionStore();
    const id = SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C');
    final whole = journal([header(), user('a', null), answer('b', 'a')]);
    store.putText(id, whole.substring(0, whole.length - 10));

    final snapshot = await store.open(id);

    expect(snapshot.records.map((r) => r.id), ['a']);
    expect(snapshot.repair.quarantinedLines, 1);
    expect(store.textOf(id), journal([header(), user('a', null)]));
  });

  // Почему: `append` склеивал весь текст журнала заново (`'$text$line\n'`),
  // и наполнение длинной сессии шло за O(N²): 200 ходов по 40 шагов —
  // около 19 с. Линейно — около 2× на удвоение, квадратично — около 4×.
  test('append costs about the same per record in a long journal', () async {
    const id = SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C');
    final at = DateTime.utc(2026, 11, 17);
    final text = 'x' * 500;

    Future<Duration> fill(int n, {required bool child}) async {
      final store = MemorySessionStore();
      final header = SessionHeader(
        id: id,
        cwd: '/work/demo',
        created: at,
        agent: const AgentInfo(name: 'codelab-agent', version: '0.1.0'),
        parent: child
            ? const SessionParent(
                sessionId: SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0D'),
                rootSessionId: SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0D'),
                toolCallId: 'call_1',
                subagentId: 'sub_k3f9a1c2',
                agent: 'explore',
                depth: 1,
              )
            : null,
      );
      if (child) {
        await store.createChild(header);
      } else {
        await store.create(header);
      }
      final watch = Stopwatch()..start();
      for (var i = 0; i < n; i++) {
        await store.append(
          id,
          MessageRecord(
            id: 'r$i',
            parentId: i == 0 ? null : 'r${i - 1}',
            timestamp: at,
            message: UserMessage([TextContent(text)], timestamp: at),
          ),
        );
      }
      watch.stop();
      return watch.elapsed;
    }

    // Минимум из трёх замеров: одиночная пауза GC не роняет тест.
    Future<Duration> best(int n, {required bool child}) async {
      Duration? best;
      for (var run = 0; run < 3; run++) {
        final elapsed = await fill(n, child: child);
        if (best == null || elapsed < best) {
          best = elapsed;
        }
      }
      return best!;
    }

    const n = 3000;
    for (final child in [false, true]) {
      await fill(n, child: child); // прогрев JIT
      final single = await best(n, child: child);
      final twice = await best(2 * n, child: child);
      expect(
        twice.inMicroseconds,
        lessThan(3 * single.inMicroseconds + 50000),
        reason: 'child=$child N=$n: $single, 2N: $twice',
      );
    }
  });
}
