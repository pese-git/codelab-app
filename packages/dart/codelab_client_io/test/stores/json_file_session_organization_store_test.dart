// Тесты JSON-хранилища организации сессий (задача 1.5 `[client]` change
// `add-session-management-actions`; spec acp-client-kit «Организация сессий
// клиента», сценарий «Закрепление переживает перезапуск»).
//
// Красные: нет `JsonFileSessionOrganizationStore`.

import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:codelab_client_io/codelab_client_io.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String path;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('session_org_');
    path = '${tmp.path}/nested/session_organization.json';
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  final pinned = SessionOrganizationEntry(
    identity: 'agent',
    sessionId: const SessionId('s-1'),
    pinned: true,
    snapshot: SessionRowSnapshot(
      title: 'Fix tests',
      cwd: '/work',
      updatedAt: DateTime.utc(2026, 10, 26, 10),
    ),
  );
  const hidden = SessionOrganizationEntry(
    identity: 'agent',
    sessionId: SessionId('s-2'),
    archivedLocal: true,
  );

  test('no file means no entries', () async {
    expect(await JsonFileSessionOrganizationStore(path).load('agent'), isEmpty);
  });

  test('pin, archivedLocal and snapshot survive a restart', () async {
    final first = JsonFileSessionOrganizationStore(path);
    await first.put(pinned);
    await first.put(hidden);

    final restarted = JsonFileSessionOrganizationStore(path);

    expect(await restarted.load('agent'), [pinned, hidden]);
  });

  test('put replaces the record with the same key; identities are '
      'separate; remove is idempotent', () async {
    final store = JsonFileSessionOrganizationStore(path);
    await store.put(pinned);
    await store.put(pinned.copyWith(archivedLocal: true));
    await store.put(
      const SessionOrganizationEntry(
        identity: 'other',
        sessionId: SessionId('s-1'),
        pinned: true,
      ),
    );

    expect(await store.load('agent'), [pinned.copyWith(archivedLocal: true)]);
    expect(await store.load('other'), hasLength(1));

    await store.remove('agent', const SessionId('s-1'));
    await store.remove('agent', const SessionId('s-1'));
    expect(await store.load('agent'), isEmpty);
    expect(await store.load('other'), hasLength(1));
  });

  test('parallel puts from one instance are not lost and leave no '
      'temporary files', () async {
    final store = JsonFileSessionOrganizationStore(path);

    await Future.wait([
      for (var i = 0; i < 15; i++)
        store.put(
          SessionOrganizationEntry(
            identity: 'agent',
            sessionId: SessionId('s-$i'),
            pinned: true,
          ),
        ),
    ]);

    expect(await store.load('agent'), hasLength(15));
    expect(File(path).parent.listSync().map((e) => e.path), [
      path,
    ], reason: 'атомарная запись не оставляет временных файлов');
  });

  test('a corrupt file is ignored on load and replaced by the next '
      'write', () async {
    File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync('{ not json');
    final store = JsonFileSessionOrganizationStore(path);

    expect(await store.load('agent'), isEmpty);

    await store.put(pinned);
    expect(await store.load('agent'), [pinned]);
  });

  test('an unknown version and a non-object root are ignored', () async {
    File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync('{"version": 99, "entries": []}');
    expect(await JsonFileSessionOrganizationStore(path).load('agent'), isEmpty);

    File(path).writeAsStringSync('[1, 2]');
    expect(await JsonFileSessionOrganizationStore(path).load('agent'), isEmpty);
  });

  test(
    'a file of a newer version is backed up before the first write',
    () async {
      const original = '{"version": 2, "entries": [{"future": true}]}';
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync(original);
      final store = JsonFileSessionOrganizationStore(path);

      await store.put(pinned);
      await store.put(hidden);

      expect(File('$path.v2.bak').readAsStringSync(), original);
      expect(await store.load('agent'), [pinned, hidden]);
    },
  );

  test('a malformed record is skipped, the others are kept', () async {
    File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync('''
{"version": 1, "entries": [
  {"identity": "agent", "sessionId": "s-1", "pinned": true},
  {"identity": "agent"},
  42,
  {"identity": "agent", "sessionId": "s-3", "archivedLocal": true}
]}''');

    final loaded = await JsonFileSessionOrganizationStore(path).load('agent');

    expect(loaded.map((e) => e.sessionId.value), ['s-1', 's-3']);
  });
}
