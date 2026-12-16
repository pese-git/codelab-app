import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../util/clock.dart';

/// Срез вывода фоновой задачи, прочитанный из кольца [JobOutputSink].
///
/// Почему отдельный тип: `job_output`, `job_kill` и уведомление читают вывод
/// по-разному (с позиции, хвост), но всем нужны одни и те же сведения о том,
/// что показано и чего уже нет (design.md change `add-background-jobs`, D7).
///
/// Как использовать: [from] и [to] — байтовые позиции исходного потока
/// (UTF-8, с 0); [total] — всего сброшено в кольцо; [gaps] — недоступные
/// (вытесненные) диапазоны внутри запрошенного, для заметки `no longer
/// available`.
final class JobOutputSlice {
  const JobOutputSlice({
    required this.text,
    required this.from,
    required this.to,
    required this.total,
    this.gaps = const [],
  });

  final String text;
  final int from;
  final int to;
  final int total;
  final List<(int, int)> gaps;
}

/// Приёмник вывода фоновой задачи: сборка строк и кольцо в памяти.
///
/// Почему: процесс отдаёт сырые чанки пайпов, а модели нужны целые строки,
/// стабильные байтовые позиции и ограниченная память (`jobs.buffer_bytes`).
/// Журнала вывода в итерации 1 нет — только кольцо (design.md change
/// `add-background-jobs`, D1, D7; `17-9-background-commands.md` §17.9.4).
/// Кольцо из объекта на строку стоило ~80 байт кучи на строку и на коротких
/// строках (`yes`) занимало в десятки раз больше `buffer_bytes`; поэтому оно
/// хранит сплошные байты (design.md change `bound-background-job-memory`, D2).
///
/// Для чего: единственное место, где вывод превращается в хранимые байты.
/// Вывод хранится как есть, без маскирования (D9); позиции — байты UTF-8
/// исходного потока, они не перезапускаются при вытеснении.
///
/// Как использовать: `JobManager` создаёт по приёмнику на задачу, кормит
/// его [add], в терминальном состоянии зовёт [finish] (сброс остатка, дальше
/// чанки отбрасываются — `AGENTS.md` §9). Строка без `\n` ждёт в остатке и
/// сбрасывается при ≥ 4096 байт или через 250 мс без новых чанков (таймер от
/// `Clock`). Завершённую задачу менеджер ужимает [compact] до хвоста, а
/// забытую или закрытую — отпускает [release] (D3, D6). Внутренний тип: в
/// барель не экспортируется.
///
/// Кольцо — одна кольцевая `Uint8List`, ёмкость растёт удвоением от 4 КиБ до
/// `bufferBytes` (у задачи с малым выводом нет 1 МиБ заранее). Индекс
/// строк не хранится: границы строк ищутся по `\n` в данных.
///
/// Правило вытеснения (D2). Нужно освободить место до позиции
/// `c = конец − bufferBytes`. Ищется ближайшее начало строки `e ≥ c` (байт
/// после `\n`; `c` — начало строки, если перед ним `\n`). Если `e − c ≤
/// 4096` (порог сброса, [flushBytes]) и `e` не равно концу данных, начало
/// кольца встаёт на `e`: строка вытесняется целиком. Иначе начало встаёт на
/// `c`, сдвинутое вперёд до границы символа UTF-8: длинная строка подрезается
/// с головы ровно на нехватку места. Так сохраняется поведение «строка длиннее
/// кольца» (D7 change `add-background-jobs`): новейшие данные целиком не
/// вытесняются никогда. Поиск `\n` ограничен окном `c … c + 4096` и ведётся с
/// кэшем «до какой позиции уже искали», поэтому стоит амортизированно O(1)
/// на байт, а не O(4096) на каждое вытеснение.
final class JobOutputSink {
  JobOutputSink({
    required Clock clock,
    int bufferBytes = 1 << 20,
    void Function()? onFlush,
  }) : _clock = clock,
       _bufferBytes = bufferBytes < 1 ? 1 : bufferBytes,
       _onFlush = onFlush;

  /// Порог сброса строки без перевода, байт (D7); он же порог правила
  /// вытеснения (D2).
  static const flushBytes = 4096;

  /// Пауза без новых чанков, после которой остаток сбрасывается (D7).
  static const idleFlush = Duration(milliseconds: 250);

  /// Постоянная часть [retainedBytes]: поля приёмника и заголовок массива.
  /// Служебные структуры не растут с числом строк, поэтому учёт не зависит
  /// от VM (D2, «Учёт»).
  static const overheadBytes = 256;

  static final _empty = Uint8List(0);

  final Clock _clock;
  final int _bufferBytes;
  final void Function()? _onFlush;

  // Кольцо: байт абсолютной позиции `p` лежит в `_buf[p % _buf.length]`.
  // Пока данных нет, `_buf` пуст; рост удвоением и сжатие переписывают данные
  // в новый массив тем же правилом индекса (`_rebuffer`).
  var _buf = _empty;

  // Абсолютная позиция первого хранимого байта; конец кольца — `_total`.
  var _start = 0;
  var _total = 0;
  var _pending = '';
  var _pendingBytes = 0;
  ClockTimer? _idle;
  var _finished = false;

  // Кэш поиска `\n` (D2): с позиции `_nlFrom` первый `\n` лежит в `_nl`
  // (`-1` — до `_scannedTo` его нет); все байты до `_scannedTo` уже
  // просмотрены. `c` вытеснения только растёт, поэтому каждый байт
  // просматривается не больше раза.
  var _nlFrom = 0;
  var _nl = -1;
  var _scannedTo = 0;
  var _scanned = 0;

  /// Байты исходного потока, уже сброшенные в кольцо (остаток не входит).
  int get total => _total;

  /// Первая позиция, которая ещё есть в кольце.
  int get availableFrom => _start;

  /// Память кольца: ёмкость хранилища плюс постоянная [overheadBytes].
  ///
  /// Инвариант: не больше `bufferBytes + overheadBytes`; данные кольца — не
  /// больше `bufferBytes`. Объектов на строку и видов на чужие буферы нет:
  /// всё хранимое скопировано (D2). Для тестов.
  @visibleForTesting
  int get retainedBytes => _buf.length + overheadBytes;

  /// Сколько байт просмотрел поиск `\n` при вытеснении за всё время: тест
  /// амортизации (≤ 2 × [total], D9). Для тестов.
  @visibleForTesting
  int get scannedBytes => _scanned;

  /// Принимает чанк; после [finish] отбрасывает.
  void add(String chunk) {
    if (_finished || chunk.isEmpty) return;
    var text = _pending + chunk;
    final lastNewline = text.lastIndexOf('\n');
    var flushed = false;
    if (lastNewline >= 0) {
      final whole = text.substring(0, lastNewline + 1);
      text = text.substring(lastNewline + 1);
      // Целые строки кодируются одним вызовом на чанк (D2), а не по строке.
      _append(utf8.encode(whole));
      flushed = true;
    }
    _pending = text;
    _pendingBytes = text.isEmpty ? 0 : utf8.encode(text).length;
    if (_pendingBytes >= flushBytes) {
      _flushPending();
      flushed = true;
    }
    _restartIdle();
    if (flushed) _onFlush?.call();
  }

  /// Сбрасывает остаток и закрывает приёмник: дальше чанки отбрасываются.
  void finish() {
    if (_finished) return;
    final had = _pending.isNotEmpty;
    _flushPending();
    _finished = true;
    _idle?.cancel();
    _idle = null;
    if (had) _onFlush?.call();
  }

  /// Ужимает кольцо завершённой задачи до хвоста не больше [maxBytes] байт
  /// (D3): начало выбирается правилом вытеснения, хранилище переписывается в
  /// массив точного размера.
  ///
  /// Почему: завершённые задачи не должны держать кольцо полной ёмкости, но
  /// хвост нужен модели (`job_output`) и клиенту после `session/load`.
  /// Приёмник закрывается ([finish]): добавлять в ужатое кольцо нечего,
  /// поздние чанки отбрасываются. `total` не меняется, вытесненная часть
  /// читается как пропуск ([JobOutputSlice.gaps]).
  void compact(int maxBytes) {
    finish();
    if (_start == _total) {
      _buf = _empty;
      return;
    }
    final cut = _total - maxBytes;
    final newStart = cut > _start
        ? _evictionStart(cut, _total, _total, _empty)
        : _start;
    _rebuffer(_total - newStart, newStart, _total);
    _start = newStart;
  }

  /// Отпускает хранилище: `total` сохраняется, читать больше нечего — любое
  /// чтение даёт только пропуск (D6).
  ///
  /// Почему: закрытая сессия и забытая задача не должны удерживать память.
  /// Закрывает приёмник так же, как [finish].
  void release() {
    finish();
    _buf = _empty;
    _start = _total;
  }

  /// Вывод с позиции [from]. Позиция внутри символа сдвигается вперёд до
  /// границы, позиция за [total] приводится к [total]; вытесненная часть —
  /// в [JobOutputSlice.gaps].
  ///
  /// [maxBytes] ограничивает размер среза: текст режется целыми символами
  /// UTF-8 (`from`/`to` остаются точными байтовыми позициями). Без [maxBytes]
  /// отдаётся всё до [total].
  JobOutputSlice read(int from, {int? maxBytes}) {
    final wanted = from < 0 ? 0 : from;
    if (wanted >= _total) {
      return JobOutputSlice(text: '', from: _total, to: _total, total: _total);
    }
    final first = _start;
    final gaps = <(int, int)>[if (wanted < first) (wanted, first)];
    if (first == _total) {
      // Кольцо пусто (отпущено): остался только пропуск.
      return JobOutputSlice(
        text: '',
        from: wanted,
        to: _total,
        total: _total,
        gaps: gaps,
      );
    }
    // O(maxBytes), а не O(кольцо): копируется только нужный срез (D15;
    // опрос хоста каждые 50 мс не должен копировать до 1 МиБ). Позиция
    // переводится в индекс арифметикой, поиска куска нет.
    final fromAbs = wanted > first ? wanted : first;
    var count = _total - fromAbs;
    if (maxBytes != null) {
      // +4: запас на чтение продолжения последнего символа UTF-8 за границей.
      final limit = (maxBytes < 0 ? 0 : maxBytes) + 4;
      if (limit < count) count = limit;
    }
    final bytes = _copyOut(fromAbs, fromAbs + count);
    final reachedEnd = fromAbs + count == _total;
    var offset = 0;
    while (offset < bytes.length && (bytes[offset] & 0xC0) == 0x80) {
      offset++;
    }
    var end = bytes.length;
    var toEnd = reachedEnd;
    if (maxBytes != null && offset + maxBytes < end) {
      end = offset + (maxBytes < 0 ? 0 : maxBytes);
      toEnd = false;
      // Не рвём символ: отступаем к началу последнего неполного.
      while (end > offset && (bytes[end] & 0xC0) == 0x80) {
        end--;
      }
    }
    final start = fromAbs + offset;
    return JobOutputSlice(
      text: utf8.decode(
        Uint8List.sublistView(bytes, offset, end),
        allowMalformed: true,
      ),
      from: wanted < first ? wanted : start,
      to: toEnd ? _total : start + (end - offset),
      total: _total,
      gaps: gaps,
    );
  }

  /// Срез для хоста: как [read] с [maxBytes], но вытесненная позиция не даёт
  /// gap, а сдвигается к началу кольца ([availableFrom]) — [JobOutputSlice.from]
  /// тогда больше [from]. Заметок о потере нет: пропуск виден по `from` (D15,
  /// D17 change `stream-background-job-output`).
  JobOutputSlice slice(int from, {required int maxBytes}) {
    final first = availableFrom;
    return read(from < first ? first : from, maxBytes: maxBytes);
  }

  /// Последние [lines] строк; подрезанная с головы строка — одна строка.
  ///
  /// Поиск идёт с конца: стоит O(байт хвоста), а не O(кольца).
  JobOutputSlice tail(int lines) {
    var from = _total;
    if (lines > 0 && _start < _total) {
      from = _start;
      var pos = _total - 1;
      // Перевод в конце — терминатор последней строки, а не её начало.
      if (_byteAt(pos) == 0x0A) pos--;
      var seen = 0;
      for (; pos >= _start; pos--) {
        if (_byteAt(pos) != 0x0A) continue;
        if (++seen == lines) {
          from = pos + 1;
          break;
        }
      }
    }
    return JobOutputSlice(
      text: utf8.decode(_copyOut(from, _total), allowMalformed: true),
      from: from,
      to: _total,
      total: _total,
    );
  }

  int _byteAt(int position) => _buf[position % _buf.length];

  /// Копия байт `[from, to)` из кольца (позиции абсолютные).
  Uint8List _copyOut(int from, int to) {
    final out = Uint8List(to - from);
    var pos = from;
    var written = 0;
    while (pos < to) {
      final index = pos % _buf.length;
      final length = _min(to - pos, _buf.length - index);
      out.setRange(written, written + length, _buf, index);
      pos += length;
      written += length;
    }
    return out;
  }

  void _flushPending() {
    if (_pending.isEmpty) return;
    final text = _pending;
    _pending = '';
    _pendingBytes = 0;
    _append(utf8.encode(text));
  }

  void _restartIdle() {
    _idle?.cancel();
    _idle = null;
    if (_pending.isEmpty || _finished) return;
    _idle = _clock.timer(idleFlush, () {
      _idle = null;
      _flushPending();
      _onFlush?.call();
    });
  }

  /// Дописывает [bytes] в конец потока: сначала решается, с какой позиции
  /// кольцо останется (правило вытеснения), затем хранилище при нужде растёт и
  /// принимает остаток данных.
  void _append(Uint8List bytes) {
    if (bytes.isEmpty) return;
    final oldEnd = _total;
    final newEnd = oldEnd + bytes.length;
    _total = newEnd;
    final cut = newEnd - _bufferBytes;
    final newStart = cut > _start
        ? _evictionStart(cut, newEnd, oldEnd, bytes)
        : _start;
    final need = newEnd - newStart;
    // Старые данные, которые остаются: `[newStart, oldEnd)`, если оно не
    // пусто; иначе кольцо начинается прямо в новом чанке.
    final keepTo = oldEnd > newStart ? oldEnd : newStart;
    var capacity = _buf.isEmpty ? _min(flushBytes, _bufferBytes) : _buf.length;
    while (capacity < need) {
      capacity = _min(capacity * 2, _bufferBytes);
    }
    if (capacity != _buf.length) _rebuffer(capacity, newStart, keepTo);
    _start = newStart;
    var pos = keepTo;
    while (pos < newEnd) {
      final index = pos % _buf.length;
      final length = _min(newEnd - pos, _buf.length - index);
      _buf.setRange(index, index + length, bytes, pos - oldEnd);
      pos += length;
    }
  }

  /// Новое начало кольца для точки вытеснения [cut] (правило вытеснения, D2).
  ///
  /// Данные — кольцо до [oldEnd] и [chunk] после него (чанк ещё не записан).
  int _evictionStart(int cut, int newEnd, int oldEnd, Uint8List chunk) {
    final newline = _findNewline(
      cut - 1,
      cut + flushBytes,
      newEnd,
      oldEnd,
      chunk,
    );
    if (newline >= 0) {
      final lineStart = newline + 1;
      if (lineStart < newEnd && lineStart - cut <= flushBytes) return lineStart;
    }
    // Строка не кончается в пределах порога (или это последняя строка):
    // подрезаем с головы до границы символа UTF-8.
    var start = cut;
    while (start < newEnd && (_dataByte(start, oldEnd, chunk) & 0xC0) == 0x80) {
      start++;
    }
    return start;
  }

  int _dataByte(int position, int oldEnd, Uint8List chunk) =>
      position >= oldEnd ? chunk[position - oldEnd] : _byteAt(position);

  /// Первый `\n` на позициях `[from, limit)` (но не за [newEnd]) или `-1`.
  /// Просмотренное запоминается в кэше (см. поля): повторный запрос с большим
  /// `from` не смотрит те же байты снова.
  int _findNewline(
    int from,
    int limit,
    int newEnd,
    int oldEnd,
    Uint8List chunk,
  ) {
    if (from < _nlFrom) {
      _nl = -1;
      _scannedTo = from;
    }
    _nlFrom = from;
    if (_nl >= from) return _nl;
    final stop = _min(limit, newEnd);
    var pos = _scannedTo > from ? _scannedTo : from;
    final ringStop = _min(stop, oldEnd);
    if (pos < ringStop) {
      var index = pos % _buf.length;
      final buf = _buf;
      while (pos < ringStop) {
        if (buf[index] == 0x0A) return _foundNewline(pos);
        _scanned++;
        pos++;
        if (++index == buf.length) index = 0;
      }
    }
    if (pos < stop) {
      var index = pos - oldEnd;
      while (pos < stop) {
        if (chunk[index] == 0x0A) return _foundNewline(pos);
        _scanned++;
        pos++;
        index++;
      }
    }
    _nl = -1;
    _scannedTo = pos;
    return -1;
  }

  int _foundNewline(int position) {
    _scanned++;
    _nl = position;
    _scannedTo = position + 1;
    return position;
  }

  /// Переписывает данные `[from, to)` в новый массив ёмкости [capacity]
  /// (рост удвоением и сжатие); индекс — по модулю новой ёмкости.
  void _rebuffer(int capacity, int from, int to) {
    if (capacity == 0) {
      _buf = _empty;
      return;
    }
    final next = Uint8List(capacity);
    var pos = from;
    while (pos < to) {
      final source = pos % _buf.length;
      final target = pos % capacity;
      final length = _min(
        to - pos,
        _min(_buf.length - source, capacity - target),
      );
      next.setRange(target, target + length, _buf, source);
      pos += length;
    }
    _buf = next;
  }

  static int _min(int a, int b) => a < b ? a : b;
}
