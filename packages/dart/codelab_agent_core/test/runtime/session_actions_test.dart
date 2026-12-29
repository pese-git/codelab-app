import 'dart:async';
import 'dart:convert';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/session/tree.dart' show pathToLeaf;
import 'package:test/test.dart';

import '../host/core_harness.dart';
import '../permissions/fake_gate.dart';

/// `AgentRuntime.renameSession`, `archiveSession`, `deleteSession`: операции
/// над сессией по id без её загрузки (agent-runtime «Переименование,
/// архивирование и удаление сессии по id»; agent-sessions «Пользовательское
/// переименование сессии», «Признак архива сессии»; design.md change
/// `add-session-management-actions`, D1, D4, D5, D14; SES-4, SESM-6, DEL-2).
void main() {
  const cwd = '/proj';

  CoreHarness build(
    MemorySessionStore store, {
    List<Map<String, Object?>> steps = const [],
  }) => CoreHarness.build(
    baseEnv: MemoryExecutionEnv(cwd: cwd),
    narrow: noExec,
    gate: FakeGate(),
    sessions: store,
    steps: steps,
  );

  List<Map<String, Object?>> records(MemorySessionStore store, SessionId id) =>
      [
        for (final line in const LineSplitter().convert(store.textOf(id)!))
          jsonDecode(line) as Map<String, Object?>,
      ];

  /// Сессия, созданная и закрытая процессом: потом она «не загружена».
  Future<SessionId> unloaded(MemorySessionStore store) async {
    final first = build(store, steps: [textStep('Done.')]);
    final session = await first.core.runtime.createSession(
      SessionSpec(cwd: cwd),
    );
    await session.prompt(const [TextContent('Почини тест парсера')]);
    await first.core.runtime.dispose();
    return session.id;
  }

  for (final live in [false, true]) {
    test(
      'проверка исходной папки перед каждым изменением (live=$live)',
      () async {
        final store = MemorySessionStore();
        final id = await unloaded(store);
        final runtime = build(store).core.runtime;
        const other = '/other';
        final events = <AgentEvent>[];
        if (live) {
          final session = await runtime.loadSession(
            id,
            const SessionHostPorts(),
            cwd: other,
          );
          session.events.listen(events.add);
        }
        final before = store.textOf(id);
        final checks = <String>[];
        Future<bool> deny(String path) async {
          checks.add(path);
          return false;
        }

        for (final action in [
          () => runtime.renameSession(other, id, 'New', admitJournalCwd: deny),
          () => runtime.archiveSession(other, id, true, admitJournalCwd: deny),
          () => runtime.deleteSession(other, id, admitJournalCwd: deny),
        ]) {
          await expectLater(action(), throwsA(isA<SessionCwdNotAdmitted>()));
          expect(store.textOf(id), before);
        }
        expect(checks, [cwd, cwd, cwd]);
        await pumpEventQueue();
        expect(events, isEmpty);
        await runtime.renameSession(
          other,
          id,
          'Allowed',
          admitJournalCwd: (path) async => path == cwd,
        );
        expect(records(store, id).last['title'], 'Allowed');
        if (live) {
          await pumpEventQueue();
          expect(
            events.whereType<SessionTitleChanged>().single.title,
            'Allowed',
          );
        }
      },
    );
  }

  group('renameSession', () {
    test('не загруженная сессия: запись session_info source user, '
        'нормализованный заголовок, сессия не загружается '
        '(сценарий «Переименование не загруженной сессии»)', () async {
      final store = MemorySessionStore();
      final id = await unloaded(store);
      final h = build(store);

      await h.core.runtime.renameSession(cwd, id, '  Fix \n  parser  ');

      final last = records(store, id).last;
      expect(last['type'], 'session_info');
      expect(last['title'], 'Fix parser');
      expect(last['source'], 'user');
      expect(h.core.runtime.mcpStatus(id), isNull, reason: 'не загружена');
      expect(
        (await h.core.runtime.listSessions()).items.single.title,
        'Fix parser',
      );
      // Заголовок — пользовательские данные: в логи не попадает.
      final logged = h.logger.eventsOf('session.rename').single;
      expect(logged.fields, {'session_id': id.value, 'source': 'user'});
    });

    test('заголовок длиннее 80 символов обрезается по границе слова', () async {
      final store = MemorySessionStore();
      final id = await unloaded(store);
      final h = build(store);

      await h.core.runtime.renameSession(cwd, id, 'слово ' * 40);

      final title = records(store, id).last['title']! as String;
      expect(title.length, lessThanOrEqualTo(80));
      expect(title, endsWith('…'));
    });

    test('открытая сессия: SessionTitleChanged с source user и та же '
        'запись журнала', () async {
      final store = MemorySessionStore();
      final h = build(store);
      final session = await h.core.runtime.createSession(SessionSpec(cwd: cwd));
      final events = <AgentEvent>[];
      session.events.listen(events.add);

      await h.core.runtime.renameSession(cwd, session.id, 'Release prep');
      await pumpEventQueue();

      final changed = events.whereType<SessionTitleChanged>().single;
      expect(changed.title, 'Release prep');
      expect(changed.source, TitleSource.user);
      expect(records(store, session.id).last['source'], 'user');
    });

    test('во время хода: запись дописывается, ход не прерывается и слот не '
        'занимается; цепочка parentId остаётся линейной '
        '(сценарий «Переименование во время хода»)', () async {
      final store = MemorySessionStore();
      final h = build(
        store,
        steps: [
          {'waitForCancel': true},
        ],
      );
      final session = await h.core.runtime.createSession(SessionSpec(cwd: cwd));
      final turn = session.prompt(const [TextContent('Long task')]);
      await pumpEventQueue();

      await h.core.runtime.renameSession(cwd, session.id, 'Renamed live');

      expect(records(store, session.id).last['title'], 'Renamed live');
      await session.cancel();
      await turn;
      await pumpEventQueue();
      // Автоматический заголовок не затирает пользовательский (SESM-6).
      final infos = [
        for (final r in records(store, session.id))
          if (r['type'] == 'session_info') r,
      ];
      expect(infos.single['source'], 'user');
      final snapshot = await store.open(session.id);
      final path = pathToLeaf(snapshot);
      expect(
        path.whereType<SessionInfoRecord>().single.title,
        'Renamed live',
        reason: 'запись на активной ветке, а не на боковой',
      );
      expect(summarize(snapshot).title, 'Renamed live');
    });

    test(
      'после переименования первый ход не пишет автозаголовок '
      '(сценарий «Пользовательский заголовок переживает авто-заголовок»)',
      () async {
        final store = MemorySessionStore();
        final h = build(store, steps: [textStep('Done.')]);
        final session = await h.core.runtime.createSession(
          SessionSpec(cwd: cwd),
        );
        await h.core.runtime.renameSession(cwd, session.id, 'Release prep');

        await session.prompt(const [TextContent('Совсем другое слово')]);
        await pumpEventQueue();

        final infos = [
          for (final r in records(store, session.id))
            if (r['type'] == 'session_info') r,
        ];
        expect(infos.map((r) => r['source']), ['user']);
        expect(
          (await h.core.runtime.listSessions()).items.single.title,
          'Release prep',
        );
      },
    );

    test('повторное переименование переопределяет заголовок', () async {
      final store = MemorySessionStore();
      final id = await unloaded(store);
      final h = build(store);

      await h.core.runtime.renameSession(cwd, id, 'One');
      await h.core.runtime.renameSession(cwd, id, 'Two');

      expect((await h.core.runtime.listSessions()).items.single.title, 'Two');
    });

    test('два переименования одной не загруженной сессии подряд не '
        'раздваивают дерево журнала (SES-4)', () async {
      final store = MemorySessionStore();
      final id = await unloaded(store);
      final h = build(store);

      await Future.wait([
        h.core.runtime.renameSession(cwd, id, 'One'),
        h.core.runtime.archiveSession(cwd, id, true),
        h.core.runtime.renameSession(cwd, id, 'Two'),
      ]);

      final snapshot = await store.open(id);
      final path = pathToLeaf(snapshot);
      expect(path.length, snapshot.records.length, reason: 'одна ветка');
      expect(summarize(snapshot).title, 'Two');
      expect(summarize(snapshot).archived, isTrue);
    });

    test('пустой заголовок: типизированная ошибка, журнал не меняется '
        '(сценарий «Пустой заголовок отклоняется»)', () async {
      final store = MemorySessionStore();
      final id = await unloaded(store);
      final h = build(store);
      final before = store.textOf(id);

      await expectLater(
        h.core.runtime.renameSession(cwd, id, ' \n\t '),
        throwsA(isA<EmptySessionTitle>()),
      );

      expect(store.textOf(id), before);
    });

    test('неизвестная сессия — SessionNotFound', () async {
      final h = build(MemorySessionStore());

      await expectLater(
        h.core.runtime.renameSession(
          cwd,
          const SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0Z'),
          'Title',
        ),
        throwsA(isA<SessionNotFound>()),
      );
    });
  });

  group('archiveSession', () {
    test('не загруженная сессия: запись custom codelab.archived, list '
        'отдаёт archived '
        '(сценарий «Архивирование не загруженной сессии»)', () async {
      final store = MemorySessionStore();
      final id = await unloaded(store);
      final h = build(store);

      await h.core.runtime.archiveSession(cwd, id, true);

      final last = records(store, id).last;
      expect(last['type'], 'custom');
      expect(last['customType'], 'codelab.archived');
      expect(last['data'], {'archived': true});
      expect(h.core.runtime.mcpStatus(id), isNull);
      final listed = (await h.core.runtime.listSessions()).items.single;
      expect(listed.archived, isTrue);
      expect(h.logger.eventsOf('session.archive').single.fields, {
        'session_id': id.value,
        'archived': true,
      });
    });

    test('идемпотентна по значению, последняя запись выигрывает', () async {
      final store = MemorySessionStore();
      final id = await unloaded(store);
      final h = build(store);

      await h.core.runtime.archiveSession(cwd, id, true);
      await h.core.runtime.archiveSession(cwd, id, true);
      expect(
        (await h.core.runtime.listSessions()).items.single.archived,
        isTrue,
      );
      await h.core.runtime.archiveSession(cwd, id, false);

      expect(
        (await h.core.runtime.listSessions()).items.single.archived,
        isFalse,
      );
    });

    test('открытая сессия: событие SessionArchivedChanged; во время хода '
        'допустимо', () async {
      final store = MemorySessionStore();
      final h = build(
        store,
        steps: [
          {'waitForCancel': true},
        ],
      );
      final session = await h.core.runtime.createSession(SessionSpec(cwd: cwd));
      final events = <AgentEvent>[];
      session.events.listen(events.add);
      final turn = session.prompt(const [TextContent('Long task')]);
      await pumpEventQueue();

      await h.core.runtime.archiveSession(cwd, session.id, true);
      await pumpEventQueue();

      final changed = events.whereType<SessionArchivedChanged>().single;
      expect(changed.archived, isTrue);
      await session.cancel();
      await turn;
      expect(summarize(await store.open(session.id)).archived, isTrue);
    });

    test('неверный id и cwd отклоняются типизированной ошибкой до '
        'хранилища', () async {
      final h = build(MemorySessionStore());

      await expectLater(
        h.core.runtime.archiveSession(cwd, const SessionId('../../x'), true),
        throwsA(isA<InvalidSessionId>()),
      );
      await expectLater(
        h.core.runtime.archiveSession(
          'relative/dir',
          const SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0Z'),
          true,
        ),
        throwsA(isA<InvalidSessionCwd>()),
      );
    });
  });

  group('deleteSession', () {
    test(
      'не загруженная сессия: журнал стёрт, loadSession даёт '
      'SessionNotFound (сценарий «Удаление не загруженной сессии»)',
      () async {
        final store = MemorySessionStore();
        final id = await unloaded(store);
        final h = build(store);

        await h.core.runtime.deleteSession(cwd, id);

        expect(store.textOf(id), isNull);
        await expectLater(
          h.core.runtime.loadSession(id, const SessionHostPorts()),
          throwsA(isA<SessionNotFound>()),
        );
        expect(h.logger.eventsOf('session.delete').single.fields, {
          'session_id': id.value,
        });
      },
    );

    test('открытая простаивающая сессия: закрыта и снята с реестра до '
        'удаления, журнал не воссоздаётся '
        '(сценарий «Удаление открытой простаивающей сессии»)', () async {
      final store = MemorySessionStore();
      final h = build(store, steps: [textStep('Done.')]);
      final session = await h.core.runtime.createSession(SessionSpec(cwd: cwd));
      await session.prompt(const [TextContent('Hello there')]);
      final events = <AgentEvent>[];
      var done = false;
      session.events.listen(events.add, onDone: () => done = true);

      await h.core.runtime.deleteSession(cwd, session.id);
      await pumpEventQueue();

      expect(done, isTrue, reason: 'AgentSession закрыт');
      expect(store.textOf(session.id), isNull);
      expect(h.core.runtime.mcpStatus(session.id), isNull);
      await expectLater(
        h.core.runtime.loadSession(session.id, const SessionHostPorts()),
        throwsA(isA<SessionNotFound>()),
      );
      expect((await h.core.runtime.listSessions()).items, isEmpty);
    });

    test('занятая ходом сессия: SessionBusy, файлы не тронуты '
        '(сценарий «Удаление занятой сессии отклоняется»)', () async {
      final store = MemorySessionStore();
      final h = build(
        store,
        steps: [
          {'waitForCancel': true},
        ],
      );
      final session = await h.core.runtime.createSession(SessionSpec(cwd: cwd));
      final turn = session.prompt(const [TextContent('Long task')]);
      await pumpEventQueue();
      final before = store.textOf(session.id);

      await expectLater(
        h.core.runtime.deleteSession(cwd, session.id),
        throwsA(isA<SessionBusy>()),
      );

      expect(store.textOf(session.id), before);
      expect(h.logger.eventsOf('session.delete.refused').single.fields, {
        'session_id': session.id.value,
        'reason': 'sessionBusy',
      });
      await session.cancel();
      await turn;
    });

    test('неверный id отклоняется до хранилища '
        '(сценарий «Неверный id отклоняется до файловой системы»)', () async {
      final h = build(MemorySessionStore());

      await expectLater(
        h.core.runtime.deleteSession(cwd, const SessionId('not-a-ulid')),
        throwsA(isA<InvalidSessionId>()),
      );
    });

    test('неизвестная сессия — без ошибки', () async {
      final h = build(MemorySessionStore());

      await h.core.runtime.deleteSession(
        cwd,
        const SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0Z'),
      );
    });
  });

  // Гонка с `loadSession` (agent-runtime «Параллельный loadSession удаляемой
  // сессии не воскрешает её»; DEL-2): загрузка уже прошла `store.open`, но ещё
  // не попала в реестр, когда пришло удаление.
  group('гонка с loadSession', () {
    Future<(SessionId, _OpenGateStore)> seeded() async {
      final inner = MemorySessionStore();
      final id = await unloaded(inner);
      return (id, _OpenGateStore(inner));
    }

    test('удаление во время загрузки: итог — сессии нет, журнал не '
        'воссоздан, загруженная сессия закрыта', () async {
      final (id, store) = await seeded();
      final h = CoreHarness.build(
        baseEnv: MemoryExecutionEnv(cwd: cwd),
        narrow: noExec,
        gate: FakeGate(),
        sessions: store,
        steps: [textStep('Done.')],
      );
      store.holdOpen();
      final loading = h.core.runtime
          .loadSession(id, const SessionHostPorts())
          .then<Object?>((s) => s, onError: (Object e) => e);
      await store.opened;

      final deleting = h.core.runtime.deleteSession(cwd, id);
      store.releaseOpen();
      final loaded = await loading;
      await deleting;
      await pumpEventQueue();

      expect(store.inner.textOf(id), isNull, reason: 'журнал не воскрешён');
      expect(h.core.runtime.mcpStatus(id), isNull, reason: 'снята с реестра');
      if (loaded is AgentSession) {
        // Загрузка победила: сессия закрыта удалением, писать ей некуда.
        var done = false;
        loaded.events.listen((_) {}, onDone: () => done = true);
        await pumpEventQueue();
        expect(done, isTrue);
      } else {
        expect(loaded, isA<SessionNotFound>());
      }
      await expectLater(
        h.core.runtime.loadSession(id, const SessionHostPorts()),
        throwsA(isA<SessionNotFound>()),
      );
    });

    test('переименование не загруженной сессии во время загрузки не '
        'раздваивает дерево журнала', () async {
      final (id, store) = await seeded();
      final h = CoreHarness.build(
        baseEnv: MemoryExecutionEnv(cwd: cwd),
        narrow: noExec,
        gate: FakeGate(),
        sessions: store,
        steps: [textStep('Done.')],
      );
      store.holdOpen();
      final loading = h.core.runtime.loadSession(id, const SessionHostPorts());
      await store.opened;

      final renaming = h.core.runtime.renameSession(cwd, id, 'Fix parser');
      store.releaseOpen();
      final session = await loading;
      await renaming;
      await session.prompt(const [TextContent('Ещё слово')]);

      final snapshot = await store.inner.open(id);
      expect(
        pathToLeaf(snapshot).length,
        snapshot.records.length,
        reason: 'одна ветка',
      );
      expect(summarize(snapshot).title, 'Fix parser');
    });
  });
}

/// Хранилище, удерживающее `open`, пока тест не отпустит его: «загрузка уже
/// читает журнал, а операция по id уже пришла» без пауз по времени.
final class _OpenGateStore implements SessionStore {
  _OpenGateStore(this.inner);

  final MemorySessionStore inner;
  Completer<void>? _gate;
  final _reached = Completer<void>();

  void holdOpen() => _gate = Completer<void>();

  void releaseOpen() => _gate!.complete();

  /// Первый удержанный `open` дошёл до ворот.
  Future<void> get opened => _reached.future;

  @override
  Future<SessionHeader> readHeader(SessionId id) => inner.readHeader(id);

  @override
  Future<SessionSnapshot> open(SessionId id) async {
    final snapshot = await inner.open(id);
    if (_gate case final gate? when !gate.isCompleted) {
      if (!_reached.isCompleted) {
        _reached.complete();
      }
      await gate.future;
    }
    return snapshot;
  }

  @override
  Future<void> create(SessionHeader header) => inner.create(header);

  @override
  Future<String> createChild(SessionHeader header) => inner.createChild(header);

  @override
  Future<SessionSnapshot> openChild(
    String journal, {
    required SessionId rootSessionId,
  }) => inner.openChild(journal, rootSessionId: rootSessionId);

  @override
  Future<SessionSnapshot> openChildReadOnly(
    String journal, {
    required SessionId rootSessionId,
  }) => inner.openChildReadOnly(journal, rootSessionId: rootSessionId);

  @override
  Future<void> append(
    SessionId id,
    SessionRecord record, {
    bool durable = false,
  }) => inner.append(id, record, durable: durable);

  @override
  Future<void> flush(SessionId id) => inner.flush(id);

  @override
  Future<SessionPage> list({String? cwd, String? cursor, int pageSize = 50}) =>
      inner.list(cwd: cwd, cursor: cursor, pageSize: pageSize);

  @override
  Future<void> close(SessionId id) => inner.close(id);

  @override
  Future<void> delete(SessionId id) => inner.delete(id);
}
