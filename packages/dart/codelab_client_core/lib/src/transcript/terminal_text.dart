/// Очищает сырой вывод терминала для показа в строке вызова.
///
/// Почему: вывод команды недоверенный и содержит ESC-последовательности
/// (цвета, заголовок окна, перемещение курсора), возврат каретки у индикаторов
/// прогресса и символы управления направлением письма (U+202E выдал бы один
/// текст за другой). Хосты не должны разбирать сырой вывод (D8 change
/// `show-terminal-output-in-tool-call`, spec acp-client-kit «Очистка текста
/// терминала»).
///
/// Для чего: чистая функция, не эмулятор терминала. Правила:
/// - CSI, OSC и двухсимвольные ESC удаляются; незавершённая последовательность
///   в конце отбрасывается;
/// - `\r\n` становится `\n`; одиночный `\r` возвращает курсор в начало строки,
///   следующие символы перезаписывают текст посимвольно, остаток строки
///   сохраняется (`abcdef\rxy` → `xycdef`);
/// - `\b` сдвигает курсор на символ назад в пределах строки, следующий символ
///   его перезаписывает; границу `\n` курсор не пересекает;
/// - прочие C0 (кроме `\t`, `\n`), DEL, C1 и bidi U+202A–U+202E, U+2066–U+2069
///   удаляются. Цвета не сохраняются (Q3).
///
/// Как использовать: вызывает проектор при построении `TerminalOutputView`;
/// хосты получают уже очищенный текст. Правила живут в одном месте —
/// [TerminalTextStream]; эта функция — его разовый прогон по целой строке
/// (change `stream-background-job-output`, D20: одна реализация правил для
/// снимков терминалов и потока фоновой задачи).
String terminalDisplayText(String raw) => (TerminalTextStream()..add(raw)).text;

/// Потоковая форма правил [terminalDisplayText]: куски приходят по порядку, а
/// состояние разбора и текущая строка переживают границу куска.
///
/// Почему: уведомления `_codelab/background/output` режут вывод процесса где
/// угодно — посреди ESC-последовательности, между `\r` и следующим текстом.
/// Очистка каждого куска по отдельности показала бы обрывок последовательности
/// и потеряла бы перезапись строки (design.md change
/// `stream-background-job-output`, D20). Критерий: для любого разбиения потока
/// на куски [text] после последнего куска совпадает с [terminalDisplayText]
/// конкатенации; незавершённая на конце последовательность удерживается и не
/// показывается.
///
/// Для чего: единственная реализация правил очистки; [terminalDisplayText]
/// (снимки терминалов) и буфер фоновой задачи (`BackgroundOutputBuffer`)
/// используют её же. Возврат каретки и `\b` действуют в пределах текущей
/// строки; завершённые `\n` строки неизменны.
///
/// Как использовать: один экземпляр на поток; `add` по порядку, `text` —
/// накопленный очищенный текст; `reset` — после пропуска вывода (потерянные
/// байты могли быть серединой последовательности). [storeLimit] ограничивает
/// память: при длине хранимого текста больше двух пределов отбрасывается
/// начало (оставляя символ перед будущим хвостом для выравнивания по строке),
/// и [cut] становится `true`; `null` — без ограничения.
final class TerminalTextStream {
  TerminalTextStream({this.storeLimit});

  /// Предел хвоста в символах UTF-16, от которого считается запас хранения.
  final int? storeLimit;

  var _committed = StringBuffer();

  /// Текущая (ещё не завершённая `\n`) строка в кодовых точках и курсор в ней.
  var _line = <int>[];
  var _cursor = 0;
  var _state = _Parse.text;

  /// Начало потока отброшено ограничением памяти ([storeLimit]).
  bool cut = false;

  /// Очищенный текст потока: завершённые строки и текущая.
  String get text => '$_committed${String.fromCharCodes(_line)}';

  /// Принимает следующий кусок потока.
  void add(String chunk) {
    for (final c in chunk.runes) {
      _consume(c);
    }
    _bound();
  }

  /// Забывает всё: текст, строку и состояние разбора (пропуск вывода).
  void reset() {
    _committed = StringBuffer();
    _line = <int>[];
    _cursor = 0;
    _state = _Parse.text;
    cut = false;
  }

  void _consume(int c) {
    switch (_state) {
      case _Parse.text:
        _text(c);
      case _Parse.escape:
        // Двухсимвольный ESC: символ после ESC поглощается.
        _state = c == 0x5B
            ? _Parse.csi
            : c == 0x5D
            ? _Parse.osc
            : _Parse.text;
      case _Parse.csi:
        // Финальный байт 0x40–0x7E; прочее, включая `\n`, съедается.
        if (c >= 0x40 && c <= 0x7E) {
          _state = _Parse.text;
        }
      case _Parse.osc:
        if (c == 0x07) {
          _state = _Parse.text;
        } else if (c == 0x1B) {
          _state = _Parse.oscEscape;
        }
      case _Parse.oscEscape:
        if (c == 0x5C) {
          _state = _Parse.text;
        } else {
          // ESC без `\`: он сам начинает последовательность, а этот символ —
          // её вид (как при повторном разборе ESC в пакетной форме).
          _state = _Parse.escape;
          _consume(c);
        }
    }
  }

  void _text(int c) {
    if (c == 0x1B) {
      _state = _Parse.escape;
    } else if (c == 0x0D) {
      // `\r\n` отдельно не разбирается: `\n` сбрасывает всю строку независимо
      // от курсора, поэтому позиция после `\r` на него не влияет.
      _cursor = 0;
    } else if (c == 0x0A) {
      _committed
        ..write(String.fromCharCodes(_line))
        ..write('\n');
      _line = <int>[];
      _cursor = 0;
    } else if (c == 0x08) {
      if (_cursor > 0) {
        _cursor--;
      }
    } else if (c == 0x09 || !_isStripped(c)) {
      if (_cursor < _line.length) {
        _line[_cursor] = c;
      } else {
        _line.add(c);
      }
      _cursor++;
    }
  }

  /// Ограничивает память: текст больше двух пределов теряет начало, а
  /// бесконечная строка без `\n` — начало строки.
  void _bound() {
    final limit = storeLimit;
    if (limit == null) {
      return;
    }
    final total = _committed.length + _line.length;
    if (total > 2 * limit) {
      final stored = _committed.toString();
      // Оставляем один символ перед будущим хвостом: по нему выравнивание
      // по строке узнаёт, начинается ли хвост с начала строки.
      final drop = (stored.length - limit - 1 + _line.length).clamp(
        0,
        stored.length,
      );
      _committed = StringBuffer(stored.substring(drop));
      cut = true;
    }
    if (_line.length > 2 * limit) {
      final drop = _line.length - limit;
      _line = _line.sublist(drop);
      _cursor = (_cursor - drop).clamp(0, _line.length);
      cut = true;
    }
  }
}

enum _Parse { text, escape, csi, osc, oscEscape }

bool _isStripped(int c) =>
    c < 0x20 ||
    (c >= 0x7F && c <= 0x9F) ||
    (c >= 0x202A && c <= 0x202E) ||
    (c >= 0x2066 && c <= 0x2069);
