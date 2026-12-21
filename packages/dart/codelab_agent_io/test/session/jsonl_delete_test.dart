import 'dart:convert';
import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import 'journal_helpers.dart';

/// `JsonlSessionStore.delete`: набор файлов DEL-1 и containment дочерних
/// журналов DEL-3 (agent-sessions «Удаление журнала сессии»; design.md change
/// `add-session-management-actions`, D5; приоритет 1 корневого `AGENTS.md`).
///
/// Общий контракт порта (`delete` в `session_store_contract.dart`) идёт в
/// `jsonl_session_store_test.dart`; здесь — раскладка файлов, которую знает
/// только файловое хранилище.
void main() {
  late String root;

  setUp(() => root = tempRoot('jsonl_delete_', addTearDown));

  const rootId = '01JB8Q2W6R9T3M5K7N1P4X8Z0R';
  const keepId = '01JB8Q2W6R9T3M5K7N1P4X8Z0K';
  const childId = '01JB8Q3A1D2E3F4G5H6J7K8M9N';
  const grandId = '01JB8Q3A1D2E3F4G5H6J7K8M9P';

  SessionHeader childHeader(String id, String parentSession, int depth) =>
      SessionHeader(
        id: SessionId(id),
        cwd: '/work/demo',
        created: t0,
        agent: const AgentInfo(name: 'codelab-agent', version: '0.1.0'),
        parent: SessionParent(
          sessionId: SessionId(parentSession),
          rootSessionId: const SessionId(rootId),
          toolCallId: 'call_3',
          subagentId: 'sub_$depth',
          agent: 'explore',
          depth: depth,
        ),
      );

  SubagentRecord subagentRecord(String journal) => SubagentRecord(
    id: 'ssssssss',
    parentId: 'aaaaaaaa',
    timestamp: t0,
    subagentId: 'sub_1',
    toolCallId: 'call_3',
    agent: 'explore',
    description: 'look',
    childSessionId: childId,
    journal: journal,
    status: 'completed',
  );

  /// Все файлы и каталоги под [root], относительные пути.
  List<String> everything() => [
    for (final e in Directory(root).listSync(recursive: true))
      e.path.substring(root.length + 1),
  ];

  test('сценарий «Контрактный набор удаления»: журнал, карантин, usage.json, '
      'дети любой глубины и запись index.json — ничего не осталось', () async {
    final store = storeAt(root);
    await store.create(headerOf(rootId));
    await store.create(headerOf(keepId));
    await store.append(SessionId(rootId), userRecord('aaaaaaaa', null, 'one'));
    final address = await store.createChild(childHeader(childId, rootId, 1));
    await store.createChild(childHeader(grandId, childId, 2));
    await store.append(SessionId(rootId), subagentRecord(address));
    final journal = journalFile(root, rootId);
    final stem = journal.path.substring(
      0,
      journal.path.length - '.jsonl'.length,
    );
    File('${journal.path}.corrupt').writeAsStringSync('{"line":3}\n');
    File('$stem/usage.json').writeAsStringSync('{}');
    File('$stem/usage.json.tmp').writeAsStringSync('{}');
    File(
      '$stem/subagents/${t0.year}_x_$childId.jsonl.corrupt',
    ).writeAsStringSync('{}\n');
    await store.list(); // наполняет index.json

    await store.delete(const SessionId(rootId));

    expect(everything().where((p) => p.contains(rootId)), isEmpty);
    expect(everything().where((p) => p.contains(childId)), isEmpty);
    expect(everything().where((p) => p.contains(grandId)), isEmpty);
    final index =
        jsonDecode(File('$root/index.json').readAsStringSync())
            as Map<String, Object?>;
    final keys = (index['sessions']! as Map).keys.cast<String>();
    expect(keys.where((k) => k.contains(rootId)), isEmpty);
    expect(keys.where((k) => k.contains(keepId)), hasLength(1));
    await expectLater(
      store.open(const SessionId(rootId)),
      throwsA(isA<SessionNotFound>()),
    );
    expect((await store.list()).items.map((s) => s.id.value), [keepId]);
    expect(journalFile(root, keepId).existsSync(), isTrue);
  });

  test('после удаления у свежего экземпляра хранилища сессии тоже нет, а '
      'удаление повторно безопасно', () async {
    final store = storeAt(root);
    await store.create(headerOf(rootId));
    await store.delete(const SessionId(rootId));

    final fresh = storeAt(root);
    await fresh.delete(const SessionId(rootId));

    await expectLater(
      fresh.open(const SessionId(rootId)),
      throwsA(isA<SessionNotFound>()),
    );
  });

  test('сценарий «Вредоносный путь дочернего журнала не удаляется»: поле '
      'journal за корнем не разыменовывается, предупреждение в журнале '
      'логов', () async {
    final outside = Directory.systemTemp.createTempSync('jsonl_outside_');
    addTearDown(() => outside.deleteSync(recursive: true));
    final victim = File('${outside.path}/victim.jsonl')
      ..writeAsStringSync('keep me\n');
    final logger = RecordingLogger();
    final store = storeAt(root, logger: logger);
    await store.create(headerOf(rootId));
    await store.createChild(childHeader(childId, rootId, 1));
    await store.append(
      const SessionId(rootId),
      subagentRecord('../../../${outside.path}/victim.jsonl'),
    );

    await store.delete(const SessionId(rootId));

    expect(victim.readAsStringSync(), 'keep me\n');
    expect(everything().where((p) => p.contains(childId)), isEmpty);
    expect(logger.eventsOf('session.delete.child_skipped'), hasLength(1));
    // В лог не уходит ни путь, ни поле journal целиком.
    expect(
      logger.records.map((r) => '${r.fields}').join(),
      isNot(contains('victim')),
    );
  });

  test('ссылка внутри каталога данных не уводит удаление за корень', () async {
    final outside = Directory.systemTemp.createTempSync('jsonl_outside_');
    addTearDown(() => outside.deleteSync(recursive: true));
    final guard = File('${outside.path}/guard.txt')..writeAsStringSync('x');
    final store = storeAt(root);
    await store.create(headerOf(rootId));
    final journal = journalFile(root, rootId);
    final stem = journal.path.substring(
      0,
      journal.path.length - '.jsonl'.length,
    );
    Directory(stem).createSync();
    Link('$stem/subagents').createSync(outside.path);

    await store.delete(const SessionId(rootId));

    expect(guard.existsSync(), isTrue);
    expect(Directory(stem).existsSync(), isFalse);
  });

  test('неизвестный id — операция без эффекта: путь живого дочернего журнала '
      'в кеше не стирается', () async {
    final store = storeAt(root);
    await store.create(headerOf(rootId));
    await store.createChild(childHeader(childId, rootId, 1));

    // У дочернего id нет собственного журнала в корне: для `delete` он
    // «неизвестен» и не должен снимать регистрацию живого потомка.
    await store.delete(const SessionId(childId));

    await store.append(
      const SessionId(childId),
      userRecord('aaaaaaaa', null, 'still writable'),
    );
  });

  test('сбой посреди удаления оставляет основной журнал: повторный delete '
      'дочищает остатки', () async {
    final store = storeAt(root);
    await store.create(headerOf(rootId));
    final journal = journalFile(root, rootId);
    final stem = journal.path.substring(
      0,
      journal.path.length - '.jsonl'.length,
    );
    File('$stem/usage.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
    // Каталог на месте карантина: `File.delete` на нём бросает, как и любой
    // сбой файловой системы посреди удаления.
    final blocker = Directory('${journal.path}.corrupt')..createSync();
    File('${blocker.path}/keep').writeAsStringSync('x');

    await expectLater(
      store.delete(const SessionId(rootId)),
      throwsA(isA<FileSystemException>()),
    );

    // Основной журнал — маркер сессии для `_find` — остаётся последним.
    expect(journal.existsSync(), isTrue);
    expect(Directory(stem).existsSync(), isFalse);

    blocker.deleteSync(recursive: true);
    await storeAt(root).delete(const SessionId(rootId));

    expect(everything().where((p) => p.contains(rootId)), isEmpty);
  });
}
