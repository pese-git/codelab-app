import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:meta/meta.dart';

import 'write_queue.dart';

/// Когда хранилище вызывает `fsync` (`agent-core-architecture` §8.5,
/// настройка `sessions.fsync` §15).
///
/// Почему не после каждой записи: `writeString` отдаёт байты ОС без буфера
/// процесса, поэтому падение процесса ничего не теряет ни в одном режиме, а
/// `fsync` защищает только от отключения питания. [checkpoints] делает
/// надёжными точки восстановления SES-9 и не платит за каждую строку
/// потокового ответа модели.
enum FsyncPolicy {
  /// Только записи с `durable` (результат инструмента, `compaction`) и
  /// `flush` в конце хода. По умолчанию.
  checkpoints,

  /// После каждой записи и на `flush`.
  always,

  /// Никогда: сброс решает ОС.
  never,
}

/// Сброс файла на носитель; по умолчанию — `RandomAccessFile.flush`.
typedef FileSync = Future<void> Function(RandomAccessFile file);

/// Журналы сессий в JSONL-файлах на `dart:io` (`agent-core-architecture`
/// §8.5, §8.6, §8.9, §8.10; design.md change
/// `add-agent-core-sessions-and-compaction`, D7).
///
/// Почему хранилище отвечает только за байты: разбор, дерево, ремонт в
/// памяти и сводки живут в ядре (`parseSessionLines`, `summarize`,
/// `pageOf`), поэтому файл ведёт себя так же, как `MemorySessionStore`, и
/// проходит тот же контрактный набор. Здесь — раскладка каталогов, очередь
/// записи, `fsync`, карантин и переписывание файла.
///
/// Для чего: порт `SessionStore` настольных хостов
/// (`sessionPersistence: jsonl-file`).
///
/// Как использовать: хост создаёт одно хранилище на процесс над каталогом
/// `$CODELAB_HOME/sessions` и передаёт его в `AgentCoreServices.sessions`;
/// переменные окружения хранилище не читает. Файл сессии —
/// `<root>/<cwdSlug(cwd)>/<created>_<sessionId>.jsonl`; поиск по id — по
/// суффиксу имени. Ошибка файловой операции уходит вызывающему, а
/// дескриптор закрывается: следующая операция открывает файл заново, а
/// следующая запись сначала отбрасывает обрывок неудавшейся.
final class JsonlSessionStore implements SessionStore {
  JsonlSessionStore({
    required String root,
    this.fsync = FsyncPolicy.checkpoints,
    required Clock clock,
    Logger? logger,
    @visibleForTesting FileSync? sync,
  }) : root = root.replaceFirst(RegExp(r'[/\\]+$'), ''),
       _clock = clock,
       _logger = logger,
       _sync = sync ?? ((file) => file.flush());

  /// Каталог `sessions/`.
  final String root;
  final FsyncPolicy fsync;
  final Clock _clock;
  final Logger? _logger;
  final FileSync _sync;

  /// Пути созданных и найденных сессий: повторный поиск по каталогам не
  /// нужен.
  final _paths = <SessionId, String>{};

  /// Пути журналов потомков: отдельно от [_paths], чтобы `open` и `list` их
  /// не находили (D7).
  final _childPaths = <SessionId, String>{};

  /// Открытые дескрипторы; живут до [close] или до ошибки операции.
  final _handles = <String, RandomAccessFile>{};

  /// Журналы, последняя запись в которые не удалась: в конце файла мог
  /// остаться обрывок строки (design.md change `drop-torn-journal-line`, D1).
  /// Общие для процесса, как [writeQueue]: обрывок одного хранилища мешает и
  /// другому над тем же каталогом.
  static final _unfinished = <String>{};

  String get _indexPath => '$root/index.json';

  @override
  Future<void> create(SessionHeader header) async {
    if (await _find(header.id) != null) {
      throw StateError('session ${header.id.value} already exists');
    }
    final stamp = formatJournalTime(
      header.created,
    ).replaceAll(':', '-').replaceAll('.', '-');
    final path =
        '$root/${cwdSlug(header.cwd)}/${stamp}_${header.id.value}.jsonl';
    final line = _encode(header.toJson());
    await writeQueue.run(path, () async {
      final file = File(path);
      await file.parent.create(recursive: true);
      if (await file.exists()) {
        throw StateError('session ${header.id.value} already exists');
      }
      await _write(path, line, durable: true);
    });
    _paths[header.id] = path;
  }

  @override
  Future<String> createChild(SessionHeader header) async {
    final parent =
        header.parent ??
        (throw ArgumentError.value(
          header.parent,
          'header.parent',
          'a child journal needs the parent link',
        ));
    if (_childPaths.containsKey(header.id) || await _find(header.id) != null) {
      throw StateError('session ${header.id.value} already exists');
    }
    final rootPath =
        _paths[parent.rootSessionId] ??
        await _find(parent.rootSessionId) ??
        (throw SessionNotFound(parent.rootSessionId));
    final stamp = formatJournalTime(
      header.created,
    ).replaceAll(':', '-').replaceAll('.', '-');
    // Журналы потомков любой глубины лежат плоско в `subagents/` корня:
    // вложенные каталоги дали бы путь длиннее 260 символов Windows (D7).
    final path =
        '${rootPath.substring(0, rootPath.length - '.jsonl'.length)}'
        '/subagents/${stamp}_${header.id.value}.jsonl';
    final line = _encode(header.toJson());
    await writeQueue.run(path, () async {
      final file = File(path);
      await file.parent.create(recursive: true);
      if (await file.exists()) {
        throw StateError('session ${header.id.value} already exists');
      }
      await _write(path, line, durable: true);
    });
    _childPaths[header.id] = path;
    return _keyOf(path);
  }

  @override
  Future<SessionSnapshot> openChild(
    String journal, {
    required SessionId rootSessionId,
  }) async {
    final (:id, :path) = _childAddress(journal, rootSessionId);
    final snapshot = await writeQueue.run(path, () async {
      await _drop(path);
      final file = File(path);
      if (!await file.exists() || !await _insideRoot(file)) {
        throw SessionNotFound(id);
      }
      final parsed = await _parse(file, id);
      if (parsed.snapshot.header.id != id) {
        throw SessionNotFound(id);
      }
      await _repair(file, id, parsed);
      return parsed.snapshot;
    });
    _childPaths[id] = path;
    return snapshot;
  }

  /// Снимок журнала потомка для реплея дерева: те же проверки адреса, корня,
  /// заголовка и ссылки, что у [openChild], но файл и дескрипторы не
  /// трогаются (design.md change `add-subagents-and-tasks`, D47 Т5).
  ///
  /// Почему: на `session/load` открытой сессии потомок, переживший
  /// `cancel_grace`, может ещё писать в этот журнал; `_drop`, `_repair` и
  /// регистрация пути [_childPaths] ему навредили бы. Чтение идёт в очереди
  /// записи пути, поэтому снимок не видит наполовину записанную строку;
  /// оборванная последняя строка в любом случае пропускается разбором.
  @override
  Future<SessionSnapshot> openChildReadOnly(
    String journal, {
    required SessionId rootSessionId,
  }) async {
    final (:id, :path) = _childAddress(journal, rootSessionId);
    return writeQueue.run(path, () async {
      final file = File(path);
      if (!await file.exists() || !await _insideRoot(file)) {
        throw SessionNotFound(id);
      }
      final parsed = await _parse(file, id);
      if (parsed.snapshot.header.id != id) {
        throw SessionNotFound(id);
      }
      return parsed.snapshot;
    });
  }

  /// Адрес журнала потомка из записи журнала корня, то есть из данных на
  /// диске: выход за `root` и чужие файлы исключаются проверкой формы
  /// (`<слаг>/<метка>_<id корня>/subagents/<метка>_<id>.jsonl`); общая для
  /// [openChild] и [openChildReadOnly].
  ({SessionId id, String path}) _childAddress(
    String journal,
    SessionId rootSessionId,
  ) {
    final segments = journal.split('/');
    final id = segments.isEmpty ? null : _idOf(journal);
    if (id == null ||
        journal.startsWith('/') ||
        journal.contains(r'\') ||
        segments.contains('..') ||
        segments.length < 3 ||
        segments[segments.length - 2] != 'subagents' ||
        !segments[segments.length - 3].endsWith('_${rootSessionId.value}')) {
      throw SessionNotFound(id ?? SessionId(journal));
    }
    return (id: id, path: '$root/$journal');
  }

  @override
  Future<void> append(
    SessionId id,
    SessionRecord record, {
    bool durable = false,
  }) async {
    // Строка кодируется один раз и до очереди (§8.5, шаг 1).
    final line = _encode(record.toJson());
    final path = _childPaths[id] ?? await _pathOf(id);
    await writeQueue.run(path, () => _write(path, line, durable: durable));
  }

  @override
  Future<void> flush(SessionId id) async {
    final path = _childPaths[id] ?? await _pathOf(id);
    await writeQueue.run(path, () async {
      final handle = _handles[path];
      if (handle == null || fsync == FsyncPolicy.never) {
        return;
      }
      await _guard(path, () => _sync(handle));
    });
  }

  @override
  Future<SessionHeader> readHeader(SessionId id) async {
    final path = await _pathOf(id);
    return writeQueue.run(path, () async {
      final file = File(path);
      if (!await file.exists()) throw SessionNotFound(id);
      if (!await _insideRoot(file)) {
        throw const SessionOpenException(SessionOpenError.invalidHeader);
      }
      // Только первая строка до LF. Повреждённый UTF-8 в оборванном хвосте
      // не должен мешать чтению, а сам заголовок декодируется строго.
      final bytes = <int>[];
      await for (final chunk in file.openRead()) {
        final end = chunk.indexOf(10);
        if (end < 0) {
          bytes.addAll(chunk);
        } else {
          bytes.addAll(chunk.take(end));
          break;
        }
      }
      try {
        return parseSessionHeader(utf8.decode(bytes), id);
      } on FormatException {
        throw const SessionOpenException(SessionOpenError.invalidHeader);
      }
    });
  }

  @override
  Future<SessionSnapshot> open(SessionId id) async {
    final path = await _pathOf(id);
    final snapshot = await writeQueue.run(path, () async {
      // Переписывание заменяет файл через rename: дескриптор старого файла
      // писал бы в удалённый inode.
      await _drop(path);
      final file = File(path);
      if (!await file.exists()) {
        throw SessionNotFound(id);
      }
      final parsed = await _parse(file, id);
      await _repair(file, id, parsed);
      return parsed.snapshot;
    });
    _paths[id] = path;
    return snapshot;
  }

  @override
  Future<SessionPage> list({
    String? cwd,
    String? cursor,
    int pageSize = 50,
  }) async {
    final index = await _readIndex();
    final fresh = <String, _IndexEntry>{};
    final summaries = <SessionSummary>[];
    for (final file in await _journals(cwd)) {
      final key = _keyOf(file.path);
      final entry = await writeQueue.run(
        file.path,
        () => _entryOf(file, index[key]),
      );
      if (entry == null) {
        continue;
      }
      fresh[key] = entry;
      if (cwd == null || entry.summary.cwd == cwd) {
        summaries.add(entry.summary);
      }
    }
    // Записи других каталогов при фильтре по cwd остаются в кеше.
    final merged = {
      if (cwd != null)
        for (final MapEntry(:key, :value) in index.entries)
          if (!key.startsWith('${cwdSlug(cwd)}/')) key: value,
      ...fresh,
    };
    if (!_sameIndex(index, merged)) {
      await _writeIndex(merged);
    }
    return pageOf(summaries, cursor: cursor, pageSize: pageSize);
  }

  @override
  Future<void> close(SessionId id) async {
    final path = _childPaths[id] ?? _paths[id] ?? await _find(id);
    if (path == null) {
      return;
    }
    await writeQueue.run(path, () => _drop(path));
  }

  /// Необратимо стирает след сессии: журнал, `.corrupt`, каталог данных
  /// (`usage.json`, журналы потомков любой глубины) и запись `index.json`
  /// (agent-sessions «Удаление журнала сессии»; DEL-1, DEL-2, DEL-3; design.md
  /// change `add-session-management-actions`, D5).
  ///
  /// Почему каталог данных удаляется целиком, а не по списку из журнала: поле
  /// `journal` записи `subagent` приходит из файла и недоверенное (DEL-3), а
  /// потомки по построению лежат плоско в `<журнал без .jsonl>/subagents/`
  /// (`createChild`, D7). Поэтому путь из `journal` не разыменовывается вовсе:
  /// запись, адрес которой выходит за ожидаемый каталог, только логируется
  /// (`session.delete.child_skipped`, без пути), а удаляется ровно то, что
  /// лежит под ключом самого хранилища. Ссылки (`Link`) не обходятся:
  /// симлинк стирается как ссылка, цель остаётся (рекурсивное удаление
  /// `dart:io` не заходит по ссылкам); журнал с реальным путём вне [root]
  /// не трогается.
  ///
  /// Порядок: дескрипторы журнала и потомков закрываются до unlink (на
  /// Windows открытый файл не удалить, а живая запись воссоздала бы журнал,
  /// SES-4), всё идёт в очереди записи пути; затем забываются кеши путей, и
  /// поздний `append` получает [SessionNotFound]. Неизвестный id — без
  /// ошибки.
  @override
  Future<void> delete(SessionId id) async {
    final path = _paths[id] ?? await _find(id);
    // Неизвестный id — операция без эффекта: кеш путей потомков не трогается
    // (чужой id мог совпасть с ключом живого потомка).
    if (path == null || !path.endsWith('.jsonl')) {
      return;
    }
    if (!await _insideRoot(File(path))) {
      _logger?.log(
        LogLevel.warning,
        'session.delete.outside_root',
        fields: {'session_id': id.value},
      );
      return;
    }
    final stem = path.substring(0, path.length - '.jsonl'.length);
    await writeQueue.run(path, () async {
      await _logSkippedChildren(id, path, stem);
      // Закрыть всё, что открыто под журналом и под каталогом данных.
      for (final open in _handles.keys.toList()) {
        if (open == path || open.startsWith('$stem/')) {
          await _drop(open);
        }
      }
      // Основной `.jsonl` удаляется последним: он — маркер существования
      // сессии для `_find`. Если сбой прервал стирание на полпути, журнал
      // остаётся находимым и повторный `delete` дочистит каталог данных и
      // `.corrupt`, а не оставит осиротевшие файлы под «несуществующим» id.
      switch (await FileSystemEntity.type(stem, followLinks: false)) {
        case FileSystemEntityType.link:
          await Link(stem).delete();
        case FileSystemEntityType.directory:
          await Directory(stem).delete(recursive: true);
        default:
          break;
      }
      await _deleteFile(File('$path.corrupt'));
      await _deleteFile(File('$path.tmp'));
      await _deleteFile(File(path));
      _unfinished.removeWhere((p) => p == path || p.startsWith('$stem/'));
    });
    _paths.remove(id);
    _childPaths.removeWhere((_, child) => child.startsWith('$stem/'));
    final index = await _readIndex();
    if (index.remove(_keyOf(path)) != null) {
      await _writeIndex(index);
    }
  }

  Future<void> _deleteFile(File file) async {
    try {
      await file.delete();
    } on PathNotFoundException {
      // Файла нет — цель достигнута (идемпотентность).
    }
  }

  /// Записи `subagent` с адресом вне каталога потомков этой сессии: только
  /// предупреждение (DEL-3). Сбой чтения журнала удаление не прерывает: оно
  /// не зависит от содержимого.
  Future<void> _logSkippedChildren(
    SessionId id,
    String path,
    String stem,
  ) async {
    try {
      final text = utf8.decode(
        await File(path).readAsBytes(),
        allowMalformed: true,
      );
      final parsed = parseSessionLines(text, id: id);
      final expected = '${_keyOf(stem)}/subagents/';
      for (final record in parsed.snapshot.records) {
        if (record is! SubagentRecord) {
          continue;
        }
        final journal = record.journal;
        if (journal == null) {
          continue;
        }
        final shape =
            journal.startsWith(expected) &&
            !journal.contains(r'\') &&
            !journal.split('/').contains('..');
        if (!shape) {
          _logger?.log(
            LogLevel.warning,
            'session.delete.child_skipped',
            fields: {'session_id': id.value, 'subagent_id': record.subagentId},
          );
        }
      }
    } on Object {
      // Недоступный или непонятный журнал не мешает стиранию.
    }
  }

  /// Каталог данных сессии — путь её файла журнала без `.jsonl` (§8.9;
  /// design.md change `add-usage-ledger`, D3, D13). `null`, если журнала с
  /// таким id нет под [root] или его файл по ссылкам выходит за [root].
  ///
  /// Почему здесь: путь строится по индексу этого хранилища, а не по строке
  /// извне, поэтому `SessionId` с `..` или разделителем не может вывести
  /// запись за `sessions/`. Каталог может ещё не существовать.
  Future<String?> dataDirectoryOf(SessionId id) async {
    final path = _paths[id] ?? await _find(id);
    if (path == null || !path.endsWith('.jsonl')) {
      return null;
    }
    if (!await _insideRoot(File(path))) {
      return null;
    }
    return path.substring(0, path.length - '.jsonl'.length);
  }

  /// Путь [path] (с учётом ссылок на него и на каталоги пути) лежит внутри
  /// [root]. Для файлов данных сессии рядом с журналом (`usage.json`, каталог
  /// сессии): ссылка наружу не должна вести запись за пределы хранилища
  /// (design.md change `add-usage-ledger`, D13). Несуществующий путь — `false`.
  Future<bool> isInsideRoot(String path) async {
    try {
      final base = await Directory(root).resolveSymbolicLinks();
      final real = await Directory(path).resolveSymbolicLinks();
      return real.startsWith('$base${Platform.pathSeparator}');
    } on FileSystemException {
      return false;
    }
  }

  /// Файл (с учётом ссылок на него и на каталоги пути) лежит внутри [root]:
  /// `subagents/` — каталог данных, и подложенная в нём ссылка не должна
  /// вести чтение и ремонт (переписывание) за пределы хранилища.
  Future<bool> _insideRoot(File file) async {
    try {
      final base = await Directory(root).resolveSymbolicLinks();
      final real = await file.resolveSymbolicLinks();
      return real.startsWith('$base${Platform.pathSeparator}');
    } on FileSystemException {
      return false;
    }
  }

  /// Одна строка JSON без переводов строк внутри (§8.5, шаг 1).
  String _encode(Map<String, Object?> json) {
    final line = jsonEncode(json);
    if (line.contains('\n') || line.contains('\r')) {
      throw StateError('a journal line must not contain line breaks');
    }
    return line;
  }

  /// Одна строка — один вызов `write` (§8.5, шаг 3).
  ///
  /// Перед записью после сбоя отбрасывает обрывок: новая строка склеилась бы
  /// с ним и при [open] ушла бы в карантин, хотя вызов был успешным
  /// (design.md change `drop-torn-journal-line`, D1).
  Future<void> _write(String path, String line, {required bool durable}) =>
      _guard(path, () async {
        if (_unfinished.contains(path)) {
          await _dropTornLine(path);
        }
        // Пометка снимается только после успеха всей операции.
        _unfinished.add(path);
        final handle = _handles[path] ??= await File(
          path,
        ).open(mode: FileMode.append);
        await handle.writeString('$line\n');
        final sync = switch (fsync) {
          FsyncPolicy.always => true,
          FsyncPolicy.checkpoints => durable,
          FsyncPolicy.never => false,
        };
        if (sync) {
          await _sync(handle);
        }
        _unfinished.remove(path);
      });

  /// Усекает журнал до конца последней целой строки.
  ///
  /// Строка без `\n` не записана, и вызывающий уже получил ошибку, поэтому
  /// в `.corrupt` она не идёт (D2, D3 того же change).
  Future<void> _dropTornLine(String path) async {
    final file = File(path);
    if (!await file.exists()) {
      return;
    }
    // Усечение по подложенной ссылке стёрло бы чужой файл.
    if (!await _insideRoot(file)) {
      throw const FileSystemException('the journal is outside of the root');
    }
    final dropped = await _truncateToLastLine(file);
    if (dropped > 0) {
      _logger?.log(
        LogLevel.warning,
        'session.torn_line.dropped',
        fields: {'session_id': _idOf(path)?.value, 'bytes': dropped},
      );
    }
  }

  /// Усекает [file] до последнего `\n` и возвращает число отброшенных байтов.
  /// Файл с целой последней строкой не открывается на запись.
  Future<int> _truncateToLastLine(File file) async {
    final bytes = await file.readAsBytes();
    final end = bytes.lastIndexOf(0x0a) + 1;
    if (end == bytes.length) {
      return 0;
    }
    final handle = await file.open(mode: FileMode.append);
    try {
      await handle.truncate(end);
      await handle.flush();
    } finally {
      await handle.close();
    }
    return bytes.length - end;
  }

  /// Ошибка операции закрывает дескриптор (§8.5, шаг 4).
  Future<void> _guard(String path, Future<void> Function() operation) async {
    try {
      await operation();
    } on Object {
      await _drop(path);
      rethrow;
    }
  }

  Future<void> _drop(String path) async {
    final handle = _handles.remove(path);
    try {
      await handle?.close();
    } on FileSystemException {
      // Дескриптор уже сломан; закрыть его нечем, ошибку операции получил
      // её вызывающий.
    }
  }

  /// Чтение и разбор журнала при `session/load` идут в `Isolate.run`.
  ///
  /// Почему: файл в тысячи записей читается, декодируется из UTF-8 и
  /// разбирается построчно, а встроенный агент живёт в одном isolate с UI
  /// клиента (design.md change `add-embedded-agent-mode`, D11;
  /// `docs/architecture/concurrency.md`): без переноса `session/load` отнимал
  /// бы кадры. Поведение и результат те же, что при разборе на месте
  /// (`jsonl_replay_isolate_test.dart`).
  ///
  /// Как устроено: в isolate уходят только пересылаемые значения (путь,
  /// `SessionId`, `cwd` из кеша, время создания), а обратно — `ParsedJournal`
  /// (записи, карантин, строки) и исключения разбора вроде
  /// `SessionOpenException`; они остаются теми же типами у вызывающего. Логгер
  /// хоста в isolate не передаётся (это закрытие над приёмником, его нельзя
  /// переслать), поэтому единственное событие разбора `session.leaf.healed`
  /// пишется здесь по отчёту о ремонте. Сжатие контекста в isolate не
  /// переносится (D11).
  Future<ParsedJournal> _parse(File file, SessionId id) async {
    final cached = (await _readIndex())[_keyOf(file.path)];
    final parsed = await _readAndParse(
      file.path,
      id,
      // Синтез отсутствующего заголовка (§8.6, шаг 3b): cwd — из кеша
      // сводок по имени файла, created — mtime.
      cached?.summary.cwd ?? '',
      (await file.lastModified()).toUtc(),
    );
    if (parsed.snapshot.repair.healedLeafFrom case final from?) {
      _logger?.log(
        LogLevel.warning,
        'session.leaf.healed',
        fields: {
          'session_id': id.value,
          'from': from,
          'to': parsed.snapshot.leafId,
        },
      );
    }
    return parsed;
  }

  /// Статический, чтобы замыкание `Isolate.run` не захватило `this`: у
  /// хранилища есть открытые дескрипторы и логгер, которые не пересылаются.
  static Future<ParsedJournal> _readAndParse(
    String path,
    SessionId id,
    String cwd,
    DateTime created,
  ) => Isolate.run(() async {
    final text = utf8.decode(
      await File(path).readAsBytes(),
      allowMalformed: true,
    );
    return parseSessionLines(text, id: id, cwd: cwd, created: created);
  });

  /// Шаги 5a–5b §8.6: карантин и единственное переписывание файла (SES-1).
  Future<void> _repair(File file, SessionId id, ParsedJournal parsed) async {
    if (parsed.quarantine.isEmpty) {
      if (parsed.missingFinalNewline) {
        // Иначе следующая запись склеилась бы с последней строкой.
        await file.writeAsString('\n', mode: FileMode.append, flush: true);
      }
      return;
    }
    final at = formatJournalTime(_clock.now());
    await File('${file.path}.corrupt').writeAsString(
      [
        for (final q in parsed.quarantine)
          '${jsonEncode({'line': q.line, 'text': q.text, 'reason': q.reason, 'at': at})}\n',
      ].join(),
      mode: FileMode.append,
      flush: true,
    );
    if (parsed.onlyTailBroken) {
      await _truncateToLastLine(file);
    } else {
      final tmp = File('${file.path}.tmp');
      final kept = parsed.keptLines;
      await tmp.writeAsString(
        kept.isEmpty ? '' : '${kept.join('\n')}\n',
        flush: true,
      );
      await tmp.rename(file.path);
    }
    _logger?.log(
      LogLevel.warning,
      'session.quarantined',
      fields: {
        'session_id': id.value,
        'lines': parsed.quarantine.length,
        'truncated': parsed.onlyTailBroken,
      },
    );
  }

  Future<String> _pathOf(SessionId id) async =>
      _paths[id] ?? await _find(id) ?? (throw SessionNotFound(id));

  /// Поиск файла по суффиксу `_<id>.jsonl` в каталогах слагов (D7).
  Future<String?> _find(SessionId id) async {
    final known = _paths[id];
    if (known != null) {
      return known;
    }
    final suffix = '_${id.value}.jsonl';
    for (final file in await _journals(null)) {
      if (file.path.endsWith(suffix)) {
        return _paths[id] = file.path;
      }
    }
    return null;
  }

  /// Файлы `sessions/*/*.jsonl` без рекурсии (§8.10, шаг 1); с [cwd] —
  /// только каталог его слага.
  Future<List<File>> _journals(String? cwd) async {
    final dirs = cwd == null
        ? await _list(
            Directory(root),
          ).where((e) => e is Directory).cast<Directory>().toList()
        : [Directory('$root/${cwdSlug(cwd)}')];
    return [
      for (final dir in dirs)
        ...await _list(dir)
            .where((e) => e is File && e.path.endsWith('.jsonl'))
            .cast<File>()
            .toList(),
    ];
  }

  Stream<FileSystemEntity> _list(Directory dir) async* {
    if (await dir.exists()) {
      yield* dir.list(followLinks: false);
    }
  }

  /// Сводка из кеша по `(size, mtime)` или из разбора без ремонта на
  /// диске (§8.10, шаг 2); `null` — журнал нельзя открыть.
  Future<_IndexEntry?> _entryOf(File file, _IndexEntry? cached) async {
    final stat = await file.stat();
    final mtime = stat.modified.millisecondsSinceEpoch;
    if (cached != null && cached.size == stat.size && cached.mtime == mtime) {
      return cached;
    }
    final id = _idOf(file.path);
    if (id == null) {
      return null;
    }
    final text = utf8.decode(await file.readAsBytes(), allowMalformed: true);
    try {
      final parsed = parseSessionLines(
        text,
        id: id,
        cwd: cached?.summary.cwd ?? '',
        created: stat.modified.toUtc(),
        logger: _logger,
      );
      return _IndexEntry(
        size: stat.size,
        mtime: mtime,
        summary: summarize(parsed.snapshot, logger: _logger),
      );
    } on SessionOpenException {
      return null;
    }
  }

  SessionId? _idOf(String path) {
    final match = RegExp(r'_([0-9A-Z]{26})\.jsonl$').firstMatch(path);
    return match == null ? null : SessionId(match.group(1)!);
  }

  /// Ключ кеша — путь относительно [root] через `/`.
  String _keyOf(String path) =>
      path.substring(root.length + 1).replaceAll(r'\', '/');

  /// Кеш — производный файл: нечитаемый игнорируется (D7).
  Future<Map<String, _IndexEntry>> _readIndex() async {
    try {
      final json = jsonDecode(await File(_indexPath).readAsString());
      final sessions = (json as Map<String, Object?>)['sessions']! as Map;
      return {
        for (final MapEntry(:key, :value) in sessions.entries)
          key as String: _IndexEntry.fromJson(value as Map<String, Object?>),
      };
    } on PathNotFoundException {
      return {};
    } on Object catch (error) {
      _logger?.log(
        LogLevel.debug,
        'session.index.ignored',
        fields: {'path': _indexPath},
        error: error,
      );
      return {};
    }
  }

  Future<void> _writeIndex(Map<String, _IndexEntry> entries) =>
      writeQueue.run(_indexPath, () async {
        await Directory(root).create(recursive: true);
        final tmp = File('$_indexPath.tmp');
        await tmp.writeAsString(
          jsonEncode({
            'v': 1,
            'sessions': {
              for (final MapEntry(:key, :value) in entries.entries)
                key: value.toJson(),
            },
          }),
        );
        await tmp.rename(_indexPath);
      });

  bool _sameIndex(Map<String, _IndexEntry> a, Map<String, _IndexEntry> b) =>
      a.length == b.length &&
      a.entries.every((e) => identical(b[e.key], e.value));
}

/// Строка кеша `index.json`: сводка журнала и ключ свежести.
final class _IndexEntry {
  const _IndexEntry({
    required this.size,
    required this.mtime,
    required this.summary,
  });

  factory _IndexEntry.fromJson(Map<String, Object?> json) => _IndexEntry(
    size: json['size']! as int,
    mtime: json['mtime']! as int,
    summary: SessionSummary(
      id: SessionId(json['id']! as String),
      cwd: json['cwd']! as String,
      title: json['title'] as String?,
      updatedAt: DateTime.parse(json['updatedAt']! as String),
      messageCount: json['messageCount']! as int,
      lastTurnFailed: json['lastTurnFailed']! as bool,
      // Кеш старой версии без поля: журнал без записи архива — не в архиве.
      archived: json['archived'] as bool? ?? false,
    ),
  );

  final int size;

  /// `mtime` файла в миллисекундах.
  final int mtime;
  final SessionSummary summary;

  Map<String, Object?> toJson() => {
    'size': size,
    'mtime': mtime,
    'id': summary.id.value,
    'cwd': summary.cwd,
    'title': ?summary.title,
    'updatedAt': formatJournalTime(summary.updatedAt),
    'messageCount': summary.messageCount,
    'lastTurnFailed': summary.lastTurnFailed,
    'archived': summary.archived,
  };
}
