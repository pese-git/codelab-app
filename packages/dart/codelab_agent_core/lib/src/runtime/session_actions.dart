/// Типизированные отказы операций над сессией по id (`AgentRuntime.
/// renameSession`, `archiveSession`, `deleteSession`).
///
/// Почему отдельные типы: ACP-мост отвечает на них разными кодами (`-32602`
/// для неверного ввода, `-32602` с причиной `sessionBusy` для занятой
/// сессии), а строкой или общим `StateError` их не различить (корневой
/// `AGENTS.md` §15; design.md change `add-session-management-actions`, D5).
/// Отсутствие сессии — по-прежнему `SessionNotFound` порта хранилища.
///
/// Как использовать: рантайм бросает их до обращения к хранилищу (проверка
/// ввода) или до удаления файлов (занятость); вызывающий ловит конкретный
/// подтип. Тексты в `toString` не содержат пути и заголовка (§16).
library;

import '../loop/agent_events.dart';

/// Отказ операции над сессией по id.
sealed class SessionActionException implements Exception {
  const SessionActionException();
}

/// `sessionId` не в формате ULID: путь по нему не строится, хранилище не
/// вызывается (DEL-3).
final class InvalidSessionId extends SessionActionException {
  const InvalidSessionId();

  @override
  String toString() => 'InvalidSessionId: the session id is not a ULID';
}

/// `cwd` не абсолютный путь ядра (POSIX, §4.4.1).
final class InvalidSessionCwd extends SessionActionException {
  const InvalidSessionCwd();

  @override
  String toString() =>
      'InvalidSessionCwd: the working directory is not '
      'absolute';
}

/// Заголовок пуст после нормализации: запись не пишется.
final class EmptySessionTitle extends SessionActionException {
  const EmptySessionTitle();

  @override
  String toString() => 'EmptySessionTitle: the title is empty';
}

/// В сессии идёт ход или её открытие: удалять файлы под живой записью нельзя
/// (DEL-2). Клиент показывает «сначала отмените ход».
final class SessionBusy extends SessionActionException {
  const SessionBusy(this.id);

  final SessionId id;

  @override
  String toString() => 'SessionBusy: ${id.value}';
}
