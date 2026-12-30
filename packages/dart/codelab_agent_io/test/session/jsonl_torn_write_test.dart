import 'dart:convert';
import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart';
import 'package:test/test.dart';

import 'journal_helpers.dart';

/// Запись после частично удавшейся записи (design.md change
/// `drop-torn-journal-line`).
///
/// Как устроен сбой: при нехватке места ОС успевает записать часть строки, и
/// `writeString` возвращает ошибку. Тест получает то же состояние без полного
/// диска: функция сброса отрезает конец только что записанной строки и бросает
/// ошибку, пока задан [cut].
void main() {
  const id = '01JB8Q2W6R9T3M5K7N1P4X8Z0A';
  final session = SessionId(id);

  late String root;
  late JsonlSessionStore store;
  late RecordingLogger logger;
  int? cut;

  setUp(() async {
    root = tempRoot('torn_write', addTearDown);
    cut = null;
    logger = RecordingLogger();
    store = storeAt(
      root,
      logger: logger,
      sync: (file) async {
        if (cut case final bytes?) {
          await file.truncate(await file.length() - bytes);
          throw const FileSystemException('no space left on device');
        }
      },
    );
    await store.create(headerOf(id));
    await store.append(session, userRecord('aaaaaaaa', null, 'one'));
  });

  Future<void> fail(String record, {required int bytes}) async {
    cut = bytes;
    await expectLater(
      store.append(
        session,
        userRecord(record, 'aaaaaaaa', 'lost'),
        durable: true,
      ),
      throwsA(isA<FileSystemException>()),
    );
    cut = null;
  }

  List<Object?> idsInFile() => [
    for (final line in journalFile(root, id).readAsLinesSync().skip(1))
      (jsonDecode(line) as Map<String, Object?>)['id'],
  ];

  Future<void> expectClean(List<String> ids) async {
    expect(idsInFile(), ids);
    final snapshot = await store.open(session);
    expect([for (final r in snapshot.records) r.id], ids);
    expect(snapshot.repair.quarantinedLines, 0);
    expect(
      File('${journalFile(root, id).path}.corrupt').existsSync(),
      isFalse,
      reason: 'the fragment does not go to the quarantine (D3)',
    );
  }

  test('a record written after a torn line survives open', () async {
    await fail('bbbbbbbb', bytes: 20);

    await store.append(session, userRecord('cccccccc', 'aaaaaaaa', 'two'));
    await store.append(session, userRecord('dddddddd', 'cccccccc', 'three'));

    await expectClean(['aaaaaaaa', 'cccccccc', 'dddddddd']);
    final fields = logger.eventsOf('session.torn_line.dropped').single.fields;
    expect(fields.keys, unorderedEquals(['session_id', 'bytes']));
    expect(fields['session_id'], id);
    expect(fields['bytes'], greaterThan(0));
  });

  test('a line torn right before its line break is dropped too', () async {
    await fail('bbbbbbbb', bytes: 1);

    await store.append(session, userRecord('cccccccc', 'aaaaaaaa', 'two'));

    await expectClean(['aaaaaaaa', 'cccccccc']);
  });

  test('two failures in a row leave no fragments', () async {
    await fail('bbbbbbbb', bytes: 20);
    await fail('cccccccc', bytes: 30);

    await store.append(session, userRecord('dddddddd', 'aaaaaaaa', 'two'));

    await expectClean(['aaaaaaaa', 'dddddddd']);
  });

  test('a failure after the whole line keeps the line', () async {
    await fail('bbbbbbbb', bytes: 0);

    await store.append(session, userRecord('cccccccc', 'aaaaaaaa', 'two'));

    await expectClean(['aaaaaaaa', 'bbbbbbbb', 'cccccccc']);
    expect(logger.eventsOf('session.torn_line.dropped'), isEmpty);
  });

  test('while the fragment cannot be dropped nothing is written; the next '
      'write tries again', () async {
    await fail('bbbbbbbb', bytes: 20);
    final file = journalFile(root, id);
    final before = bytesOf(file);
    Process.runSync('chmod', ['a-w', file.path]);

    await expectLater(
      store.append(session, userRecord('cccccccc', 'aaaaaaaa', 'two')),
      throwsA(isA<FileSystemException>()),
    );
    expect(bytesOf(file), before);

    Process.runSync('chmod', ['u+w', file.path]);
    await store.append(session, userRecord('dddddddd', 'aaaaaaaa', 'three'));
    await expectClean(['aaaaaaaa', 'dddddddd']);
  }, skip: Platform.isWindows ? 'chmod is POSIX only' : false);

  test('a journal of a subagent drops the fragment too', () async {
    const childId = '01JB8Q2W6R9T3M5K7N1P4X8Z0B';
    final child = SessionId(childId);
    final journal = await store.createChild(
      SessionHeader(
        id: child,
        cwd: '/work/demo',
        created: t0,
        agent: const AgentInfo(name: 'codelab-agent', version: '0.1.0'),
        parent: SessionParent(
          sessionId: session,
          rootSessionId: session,
          toolCallId: 'call_1',
          subagentId: 'sub_1',
          agent: 'explore',
          depth: 1,
        ),
      ),
    );
    cut = 20;
    await expectLater(
      store.append(child, userRecord('eeeeeeee', null, 'lost'), durable: true),
      throwsA(isA<FileSystemException>()),
    );
    cut = null;

    await store.append(child, userRecord('ffffffff', null, 'kept'));

    final snapshot = await store.openChild(journal, rootSessionId: session);
    expect([for (final r in snapshot.records) r.id], ['ffffffff']);
    expect(snapshot.repair.quarantinedLines, 0);
  });

  test('another store of the process drops the fragment too', () async {
    await fail('bbbbbbbb', bytes: 20);

    await storeAt(
      root,
    ).append(session, userRecord('cccccccc', 'aaaaaaaa', 'two'));

    await expectClean(['aaaaaaaa', 'cccccccc']);
  });

  test(
    'a journal replaced by a link to the outside is not truncated',
    () async {
      await fail('bbbbbbbb', bytes: 20);
      final outside = File('${tempRoot('torn_outside', addTearDown)}/notes.txt')
        ..writeAsStringSync('no line break here');
      final path = journalFile(root, id).path;
      File(path).deleteSync();
      Link(path).createSync(outside.path);

      await expectLater(
        store.append(session, userRecord('cccccccc', 'aaaaaaaa', 'two')),
        throwsA(isA<FileSystemException>()),
      );

      expect(outside.readAsStringSync(), 'no line break here');
    },
    skip: Platform.isWindows ? 'links need extra rights' : false,
  );

  test('a torn line without a later write is quarantined by open', () async {
    await fail('bbbbbbbb', bytes: 20);

    final snapshot = await store.open(session);

    expect([for (final r in snapshot.records) r.id], ['aaaaaaaa']);
    expect(snapshot.repair.quarantinedLines, 1);
  });
}
