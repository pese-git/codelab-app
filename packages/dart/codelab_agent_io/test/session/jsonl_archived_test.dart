import 'dart:io';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'journal_helpers.dart';

/// Признак архива в `list` файлового хранилища: он в журнале, а `index.json`
/// — лишь кеш (agent-sessions «Признак архива сессии», сценарий «Признак
/// архива переживает перестройку индекса»; design.md change
/// `add-session-management-actions`, D4).
void main() {
  const id = SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0R');

  CustomRecord archive(String recordId, String? parent, bool value) =>
      CustomRecord(
        id: recordId,
        parentId: parent,
        timestamp: t0,
        customType: archivedCustomType,
        data: {'archived': value},
      );

  test('архив виден в list, из кеша и после перестройки index.json', () async {
    final root = tempRoot('jsonl_archived_', addTearDown);
    final store = storeAt(root);
    await store.create(headerOf(id.value));
    await store.append(id, userRecord('aaaaaaaa', null, 'one'));
    await store.append(id, archive('bbbbbbbb', 'aaaaaaaa', true));

    expect((await store.list()).items.single.archived, isTrue);
    // Из кеша (размер и mtime те же).
    expect((await storeAt(root).list()).items.single.archived, isTrue);
    // Кеш потерян — признак восстановлен из журнала.
    File('$root/index.json').deleteSync();
    expect((await storeAt(root).list()).items.single.archived, isTrue);

    await store.append(id, archive('cccccccc', 'bbbbbbbb', false));
    expect((await storeAt(root).list()).items.single.archived, isFalse);
  });

  test(
    'index.json старой версии без поля archived читается как false',
    () async {
      final root = tempRoot('jsonl_archived_', addTearDown);
      final store = storeAt(root);
      await store.create(headerOf(id.value));
      await store.list();
      final index = File('$root/index.json');
      index.writeAsStringSync(
        index.readAsStringSync().replaceAll(',"archived":false', ''),
      );

      expect((await storeAt(root).list()).items.single.archived, isFalse);
    },
  );
}
