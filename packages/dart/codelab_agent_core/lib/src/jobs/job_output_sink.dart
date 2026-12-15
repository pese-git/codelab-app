import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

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
///
/// Для чего: единственное место, где вывод превращается в куски кольца.
/// Вывод хранится как есть, без маскирования (D9); позиции — байты UTF-8
/// исходного потока, они не перезапускаются при вытеснении.
///
/// Как использовать: `JobManager` создаёт по приёмнику на задачу, кормит
/// его [add], в терминальном состоянии зовёт [finish] (сброс остатка, дальше
/// чанки отбрасываются — `AGENTS.md` §9). Строка без `\n` ждёт в остатке и
/// сбрасывается при ≥ 4096 байт или через 250 мс без новых чанков (таймер от
/// `Clock`). Внутренний тип: в барель не экспортируется.
///
/// Кольцо: вытесняются целые старые куски, пока сумма не станет ≤
/// `bufferBytes`. Кусок длиннее кольца хранится хвостом (от границы символа),
/// его голова сразу даёт gap. Такой кусок и дальше вытесняется с головы по
/// байтам, а не целиком: иначе одна короткая строка после него стёрла бы
/// всё, что от него осталось (D7).
final class JobOutputSink {
  JobOutputSink({
    required Clock clock,
    int bufferBytes = 1 << 20,
    void Function()? onFlush,
  }) : _clock = clock,
       _bufferBytes = bufferBytes,
       _onFlush = onFlush;

  /// Порог сброса строки без перевода, байт (D7).
  static const flushBytes = 4096;

  /// Пауза без новых чанков, после которой остаток сбрасывается (D7).
  static const idleFlush = Duration(milliseconds: 250);

  final Clock _clock;
  final int _bufferBytes;
  final void Function()? _onFlush;

  // Кольцо кусков: вытеснение с головы должно быть O(1). `List.removeAt(0)`
  // сдвигал все куски на каждую строку: до ~500 тыс. кусков при строках
  // `yes` (по 2 байта) в буфере 1 МиБ. Причина остановок цикла событий на
  // 100-350 мс подтверждена профилем задачи 2.16 (микробенчмарк:
  // `removeAt(0)`) change `stream-background-job-output`. `ListQueue` -
  // круговой буфер с доступом по индексу за O(1), бинарный поиск `read`
  // остаётся прежним.
  final _pieces = ListQueue<_Piece>();
  var _stored = 0;
  var _total = 0;
  var _pending = '';
  var _pendingBytes = 0;
  ClockTimer? _idle;
  var _finished = false;

  /// Байты исходного потока, уже сброшенные в кольцо (остаток не входит).
  int get total => _total;

  /// Первая позиция, которая ещё есть в кольце.
  int get availableFrom => _pieces.isEmpty ? _total : _pieces.first.start;

  /// Принимает чанк; после [finish] отбрасывает.
  void add(String chunk) {
    if (_finished || chunk.isEmpty) return;
    var text = _pending + chunk;
    final lastNewline = text.lastIndexOf('\n');
    var flushed = false;
    if (lastNewline >= 0) {
      final whole = text.substring(0, lastNewline + 1);
      text = text.substring(lastNewline + 1);
      var start = 0;
      while (start < whole.length) {
        final end = whole.indexOf('\n', start) + 1;
        _append(whole.substring(start, end));
        start = end;
      }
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
    final first = availableFrom;
    final gaps = <(int, int)>[if (wanted < first) (wanted, first)];
    // O(maxBytes), а не O(кольцо): склеиваем только куски, нужные срезу,
    // начиная с куска, где лежит позиция (D15; опрос хоста каждые 50 мс не
    // должен копировать до 1 МиБ). Куски идут подряд без пропусков, поэтому
    // кусок ищется бинарным поиском по `start`.
    final fromAbs = wanted > first ? wanted : first;
    var index = _pieceIndexAt(fromAbs);
    final base = _pieces.elementAt(index).start;
    // +4: запас на чтение продолжения последнего символа UTF-8 за границей.
    final need = maxBytes == null
        ? null
        : (fromAbs - base) + (maxBytes < 0 ? 0 : maxBytes) + 4;
    final builder = BytesBuilder(copy: false);
    var length = 0;
    while (index < _pieces.length && (need == null || length < need)) {
      final piece = _pieces.elementAt(index++).bytes;
      builder.add(piece);
      length += piece.length;
    }
    final bytes = builder.takeBytes();
    final reachedEnd = index >= _pieces.length;
    var offset = fromAbs - base;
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
    final start = base + offset;
    return JobOutputSlice(
      text: utf8.decode(bytes.sublist(offset, end), allowMalformed: true),
      from: wanted < first ? wanted : start,
      to: toEnd ? _total : start + (end - offset),
      total: _total,
      gaps: gaps,
    );
  }

  /// Индекс куска, содержащего абсолютную позицию [position] (бинарный поиск).
  int _pieceIndexAt(int position) {
    var lo = 0;
    var hi = _pieces.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_pieces.elementAt(mid).start <= position) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// Срез для хоста: как [read] с [maxBytes], но вытесненная позиция не даёт
  /// gap, а сдвигается к началу кольца ([availableFrom]) — [JobOutputSlice.from]
  /// тогда больше [from]. Заметок о потере нет: пропуск виден по `from` (D15,
  /// D17 change `stream-background-job-output`).
  JobOutputSlice slice(int from, {required int maxBytes}) {
    final first = availableFrom;
    return read(from < first ? first : from, maxBytes: maxBytes);
  }

  /// Последние [lines] строк; сохранённый хвост длинного куска — одна строка.
  JobOutputSlice tail(int lines) {
    var index = _pieces.length;
    var seen = 0;
    while (index > 0 && seen < lines) {
      index--;
      if (_startsLine(index)) seen++;
    }
    final bytes = _join(index);
    return JobOutputSlice(
      text: utf8.decode(bytes, allowMalformed: true),
      from: index < _pieces.length ? _pieces.elementAt(index).start : _total,
      to: _total,
      total: _total,
    );
  }

  bool _startsLine(int index) =>
      index == 0 || _pieces.elementAt(index - 1).endsWithNewline;

  Uint8List _join(int fromIndex) {
    final builder = BytesBuilder(copy: false);
    for (var i = fromIndex; i < _pieces.length; i++) {
      builder.add(_pieces.elementAt(i).bytes);
    }
    return builder.takeBytes();
  }

  void _flushPending() {
    if (_pending.isEmpty) return;
    final text = _pending;
    _pending = '';
    _pendingBytes = 0;
    _append(text);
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

  void _append(String text) {
    final all = utf8.encode(text);
    final start = _total;
    _total += all.length;
    var stored = all;
    var storedStart = start;
    var oversized = false;
    if (all.length > _bufferBytes) {
      var cut = all.length - _bufferBytes;
      while (cut < all.length && (all[cut] & 0xC0) == 0x80) {
        cut++;
      }
      stored = Uint8List.sublistView(all, cut);
      storedStart = start + cut;
      oversized = true;
    }
    _pieces.add(
      _Piece(
        start: storedStart,
        bytes: stored,
        endsWithNewline: text.endsWith('\n'),
        oversized: oversized,
      ),
    );
    _stored += stored.length;
    _evict();
  }

  void _evict() {
    while (_stored > _bufferBytes && _pieces.isNotEmpty) {
      final first = _pieces.first;
      final excess = _stored - _bufferBytes;
      if (first.bytes.length <= excess || !first.oversized) {
        _pieces.removeFirst();
        _stored -= first.bytes.length;
        continue;
      }
      var cut = excess;
      while (cut < first.bytes.length && (first.bytes[cut] & 0xC0) == 0x80) {
        cut++;
      }
      _stored -= cut;
      _pieces
        ..removeFirst()
        ..addFirst(
          _Piece(
            start: first.start + cut,
            bytes: Uint8List.sublistView(first.bytes, cut),
            endsWithNewline: first.endsWithNewline,
            oversized: true,
          ),
        );
    }
  }
}

final class _Piece {
  const _Piece({
    required this.start,
    required this.bytes,
    required this.endsWithNewline,
    required this.oversized,
  });

  final int start;
  final Uint8List bytes;
  final bool endsWithNewline;
  final bool oversized;
}
