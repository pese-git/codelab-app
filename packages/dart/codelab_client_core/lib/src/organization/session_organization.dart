import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:meta/meta.dart';

/// Снимок строки сессии `{title, cwd, updatedAt}`, который хранится у
/// закреплённой сессии.
///
/// Почему: закреплённая сессия может лежать на третьей странице
/// `session/list` и не попасть в первую; без снимка её нечем нарисовать
/// строкой «not loaded» (design.md change `add-session-management-actions`,
/// D7).
///
/// Для чего: поле [SessionOrganizationEntry.snapshot]. Заголовок — данные
/// пользователя, в логи его не пишут (design.md, «Наблюдаемость»).
///
/// Как использовать: ядро клиента освежает снимок, когда у закреплённой
/// сессии меняется заголовок, папка или время; хост снимок сам не строит.
@immutable
final class SessionRowSnapshot {
  const SessionRowSnapshot({this.title, required this.cwd, this.updatedAt});

  /// Разбор терпимый: неверная форма означает «снимка нет».
  static SessionRowSnapshot? tryFromJson(Object? json) {
    if (json is! Map<String, Object?>) {
      return null;
    }
    final title = json['title'];
    final cwd = json['cwd'];
    final updatedAt = json['updatedAt'];
    if (cwd is! String ||
        (title != null && title is! String) ||
        (updatedAt != null && updatedAt is! String)) {
      return null;
    }
    return SessionRowSnapshot(
      title: title as String?,
      cwd: cwd,
      updatedAt: updatedAt == null
          ? null
          : DateTime.tryParse(updatedAt as String),
    );
  }

  final String? title;
  final String cwd;
  final DateTime? updatedAt;

  Map<String, Object?> toJson() => {
    'title': ?title,
    'cwd': cwd,
    'updatedAt': ?updatedAt?.toUtc().toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      other is SessionRowSnapshot &&
      other.title == title &&
      other.cwd == cwd &&
      other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(title, cwd, updatedAt);
}

/// Организация одной сессии на клиенте: закрепление и локальный архив.
///
/// Почему: pin — клиентское состояние (у каждого клиента свой порядок
/// сайдбара), а `archivedLocal` — деградация для агентов без `sessionActions`
/// (design.md change `add-session-management-actions`, D4). `unread` сюда НЕ
/// входит: он выводится в памяти и не персистится (D9).
///
/// Для чего: строка хранилища [SessionOrganizationStore]; ключ — идентичность
/// агента [identity] (id профиля подключения) плюс [sessionId]: один и тот же
/// `sessionId` у разных агентов — разные сессии.
///
/// Как использовать: пустая запись ([isEmpty]) не хранится — ядро клиента
/// вызывает `remove`. Секретов и токенов в записи нет.
@immutable
final class SessionOrganizationEntry {
  const SessionOrganizationEntry({
    required this.identity,
    required this.sessionId,
    this.pinned = false,
    this.archivedLocal = false,
    this.snapshot,
  });

  /// Разбор терпимый: запись неверной формы — `null`, чтобы одна испорченная
  /// строка не стирала остальные закрепления.
  static SessionOrganizationEntry? tryFromJson(Object? json) {
    if (json is! Map<String, Object?>) {
      return null;
    }
    final identity = json['identity'];
    final sessionId = json['sessionId'];
    final pinned = json['pinned'] ?? false;
    final archivedLocal = json['archivedLocal'] ?? false;
    if (identity is! String ||
        identity.isEmpty ||
        sessionId is! String ||
        sessionId.isEmpty ||
        pinned is! bool ||
        archivedLocal is! bool) {
      return null;
    }
    return SessionOrganizationEntry(
      identity: identity,
      sessionId: SessionId(sessionId),
      pinned: pinned,
      archivedLocal: archivedLocal,
      snapshot: SessionRowSnapshot.tryFromJson(json['snapshot']),
    );
  }

  final String identity;
  final SessionId sessionId;
  final bool pinned;
  final bool archivedLocal;

  /// Снимок строки; осмыслен у закреплённой сессии.
  final SessionRowSnapshot? snapshot;

  /// Нечего хранить: не закреплена и не скрыта локально.
  bool get isEmpty => !pinned && !archivedLocal;

  SessionOrganizationEntry copyWith({
    bool? pinned,
    bool? archivedLocal,
    SessionRowSnapshot? snapshot,
    bool clearSnapshot = false,
  }) => SessionOrganizationEntry(
    identity: identity,
    sessionId: sessionId,
    pinned: pinned ?? this.pinned,
    archivedLocal: archivedLocal ?? this.archivedLocal,
    snapshot: clearSnapshot ? null : (snapshot ?? this.snapshot),
  );

  Map<String, Object?> toJson() => {
    'identity': identity,
    'sessionId': sessionId.value,
    'pinned': pinned,
    'archivedLocal': archivedLocal,
    'snapshot': ?snapshot?.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is SessionOrganizationEntry &&
      other.identity == identity &&
      other.sessionId == sessionId &&
      other.pinned == pinned &&
      other.archivedLocal == archivedLocal &&
      other.snapshot == snapshot;

  @override
  int get hashCode =>
      Object.hash(identity, sessionId, pinned, archivedLocal, snapshot);
}

/// Порт хранилища организации сессий, переживающего перезапуск клиента.
///
/// Почему: закрепление и локальный архив — клиентские данные, которые должны
/// пережить перезапуск, а ядро клиента не знает, где и как они лежат
/// (адаптер — `JsonFileSessionOrganizationStore` из `codelab_client_io`;
/// spec acp-client-kit «Организация сессий клиента»).
///
/// Для чего: владелец состояния — `ClientWorkspace`, он держит кэш в памяти
/// и пишет сюда; Cubit-ы app порт не видят. Политики здесь нет: «пустая запись
/// не хранится» решает ядро клиента.
///
/// Как использовать: [load] — записи одной идентичности агента (плохие
/// данные адаптер пропускает, а не бросает); [put] заменяет запись с тем же
/// ключом; [remove] — идемпотентно удаляет.
abstract interface class SessionOrganizationStore {
  Future<List<SessionOrganizationEntry>> load(String identity);

  Future<void> put(SessionOrganizationEntry entry);

  Future<void> remove(String identity, SessionId sessionId);
}

/// Хранилище организации сессий в памяти: для тестов и хоста без файлов.
final class InMemorySessionOrganizationStore
    implements SessionOrganizationStore {
  final _entries = <(String, String), SessionOrganizationEntry>{};

  @override
  Future<List<SessionOrganizationEntry>> load(String identity) async => [
    for (final entry in _entries.values)
      if (entry.identity == identity) entry,
  ];

  @override
  Future<void> put(SessionOrganizationEntry entry) async =>
      _entries[(entry.identity, entry.sessionId.value)] = entry;

  @override
  Future<void> remove(String identity, SessionId sessionId) async =>
      _entries.remove((identity, sessionId.value));
}
