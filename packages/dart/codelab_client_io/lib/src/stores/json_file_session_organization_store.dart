import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_core/codelab_client_core.dart';

import 'json_file.dart';

/// [SessionOrganizationStore] в общем JSON-файле
/// `$CODELAB_HOME/session_organization.json`.
///
/// Почему: закрепление сессий и локальный архив — клиентское состояние,
/// которое должно пережить перезапуск (spec acp-client-kit «Организация
/// сессий клиента», design.md change `add-session-management-actions`, D4,
/// D7). Файл один на все идентичности агента: ключ записи — `identity` +
/// `sessionId`. Формат — `{"version": 1, "entries": [...]}`, запись
/// `SessionOrganizationEntry.toJson`.
///
/// Для чего: переносит порт на файл; политики (пустая запись не хранится,
/// освежение снимка) здесь нет, она в ядре клиента
/// (`codelab_client_io/AGENTS.md` §2). Запись атомарна — `writeJsonObject`.
///
/// Как использовать: `JsonFileSessionOrganizationStore(path)`. Чтение
/// ТЕРПИМОЕ, в отличие от `JsonFileRecentProjectsStore`: нет файла, битый
/// JSON, не объект или неизвестная `version` — пустой список без исключения,
/// запись неверной формы пропускается, остальные читаются. Причина:
/// закрепления — удобство, а не пользовательские данные, которые нельзя
/// потерять; при этом отказ читать оставил бы закрепление нерабочим навсегда.
/// Следующая запись заменяет такой файл целиком; исключение — файл более
/// новой `version` (его записала новая сборка клиента, это не мусор): перед
/// заменой он копируется в `<path>.v<N>.bak`, чтобы откат версии не стёр
/// данные новой (copy-before-overwrite, существующая копия не перезаписывается). Операции экземпляра идут
/// по очереди (read-modify-write без потерь); между процессами порядок не
/// гарантирован — при столкновении может потеряться одна запись, файл
/// остаётся целым. Сбой ввода-вывода (права, диск) — исключение вызывающему.
final class JsonFileSessionOrganizationStore
    implements SessionOrganizationStore {
  JsonFileSessionOrganizationStore(this.path);

  final String path;

  static const _version = 1;

  /// Хвост очереди операций; ошибки в нём погашены, их получает вызывающий.
  Future<void> _tail = Future<void>.value();

  @override
  Future<List<SessionOrganizationEntry>> load(String identity) => _enqueue(
    () async => [
      for (final entry in await _read())
        if (entry.identity == identity) entry,
    ],
  );

  @override
  Future<void> put(SessionOrganizationEntry entry) => _enqueue(() async {
    final entries = await _read();
    final index = entries.indexWhere(
      (known) => _sameKey(known, entry.identity, entry.sessionId),
    );
    if (index < 0) {
      entries.add(entry);
    } else {
      entries[index] = entry;
    }
    await _write(entries);
  });

  @override
  Future<void> remove(String identity, SessionId sessionId) =>
      _enqueue(() async {
        final entries = await _read();
        final before = entries.length;
        entries.removeWhere((known) => _sameKey(known, identity, sessionId));
        if (entries.length != before) {
          await _write(entries);
        }
      });

  static bool _sameKey(
    SessionOrganizationEntry entry,
    String identity,
    SessionId sessionId,
  ) => entry.identity == identity && entry.sessionId == sessionId;

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Версия файла новее [_version], увиденная последним чтением; её надо
  /// сохранить копией перед первой записью.
  Object? _newerVersion;

  Future<List<SessionOrganizationEntry>> _read() async {
    _newerVersion = null;
    final Map<String, Object?>? json;
    try {
      json = await readJsonObject(path);
    } on FormatException {
      return [];
    }
    if (json == null) {
      return [];
    }
    final version = json['version'];
    if (version is int && version > _version) {
      _newerVersion = version;
      return [];
    }
    if (version != _version) {
      return [];
    }
    final entries = json['entries'];
    if (entries is! List<Object?>) {
      return [];
    }
    return [
      for (final raw in entries) ?SessionOrganizationEntry.tryFromJson(raw),
    ];
  }

  Future<void> _write(List<SessionOrganizationEntry> entries) async {
    final newer = _newerVersion;
    if (newer != null) {
      _newerVersion = null;
      final backup = File('$path.v$newer.bak');
      if (!backup.existsSync()) {
        await File(path).copy(backup.path);
      }
    }
    await writeJsonObject(path, {
      'version': _version,
      'entries': [for (final entry in entries) entry.toJson()],
    });
  }
}
