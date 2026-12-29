// Тесты модели и порта организации сессий (задача 1.1 `[client]` change
// `add-session-management-actions`; spec acp-client-kit «Организация сессий
// клиента»; design.md D4, D7).
//
// Красные: нет `SessionOrganizationEntry`, `SessionOrganizationStore`,
// `InMemorySessionOrganizationStore` и `resolveArchived`.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:codelab_client_core/src/organization/archive_resolution.dart';
import 'package:test/test.dart';

void main() {
  group('SessionOrganizationEntry', () {
    test('round-trips through JSON with the pinned snapshot', () {
      final entry = SessionOrganizationEntry(
        identity: 'agent',
        sessionId: const SessionId('s-1'),
        pinned: true,
        archivedLocal: true,
        snapshot: SessionRowSnapshot(
          title: 'Fix tests',
          cwd: '/work',
          updatedAt: DateTime.utc(2026, 10, 26, 10),
        ),
      );

      expect(SessionOrganizationEntry.tryFromJson(entry.toJson()), entry);
    });

    test('an entry that is neither pinned nor archivedLocal is empty', () {
      const entry = SessionOrganizationEntry(
        identity: 'agent',
        sessionId: SessionId('s-1'),
      );

      expect(entry.isEmpty, isTrue);
      expect(entry.copyWith(pinned: true).isEmpty, isFalse);
      expect(entry.copyWith(archivedLocal: true).isEmpty, isFalse);
    });

    test('tolerant decoding: a malformed record is null, not an error', () {
      expect(SessionOrganizationEntry.tryFromJson(null), isNull);
      expect(SessionOrganizationEntry.tryFromJson({'identity': 'a'}), isNull);
      expect(
        SessionOrganizationEntry.tryFromJson({
          'identity': 'a',
          'sessionId': 's',
          'pinned': 'yes',
        }),
        isNull,
      );
      // Снимок неверной формы отбрасывается, запись остаётся.
      final entry = SessionOrganizationEntry.tryFromJson({
        'identity': 'a',
        'sessionId': 's',
        'pinned': true,
        'snapshot': {'title': 1},
      });
      expect(entry?.pinned, isTrue);
      expect(entry?.snapshot, isNull);
    });
  });

  group('resolveArchived', () {
    test('agent confirmed: the agent flag wins, archivedLocal is ignored', () {
      expect(
        resolveArchived(
          agentConfirmed: true,
          agentFlag: true,
          archivedLocal: false,
        ),
        isTrue,
      );
      expect(
        resolveArchived(
          agentConfirmed: true,
          agentFlag: false,
          archivedLocal: true,
        ),
        isFalse,
      );
      expect(
        resolveArchived(agentConfirmed: true, archivedLocal: true),
        isFalse,
      );
    });

    test('agent not confirmed: archivedLocal decides', () {
      expect(
        resolveArchived(agentConfirmed: false, archivedLocal: true),
        isTrue,
      );
      expect(
        resolveArchived(
          agentConfirmed: false,
          agentFlag: true,
          archivedLocal: false,
        ),
        isFalse,
      );
    });
  });

  group('InMemorySessionOrganizationStore', () {
    test('put/load/remove are scoped by identity', () async {
      final store = InMemorySessionOrganizationStore();
      const a = SessionOrganizationEntry(
        identity: 'one',
        sessionId: SessionId('s-1'),
        pinned: true,
      );
      const b = SessionOrganizationEntry(
        identity: 'two',
        sessionId: SessionId('s-1'),
        archivedLocal: true,
      );
      await store.put(a);
      await store.put(b);

      expect(await store.load('one'), [a]);
      expect(await store.load('two'), [b]);

      await store.remove('one', const SessionId('s-1'));
      expect(await store.load('one'), isEmpty);
      expect(await store.load('two'), [b]);
    });
  });
}
