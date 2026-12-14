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
/// хосты получают уже очищенный текст.
String terminalDisplayText(String raw) {
  final out = StringBuffer();
  // Завершённые строки лежат в [out]; текущая строка — в [line] с курсором.
  var line = <int>[];
  var cursor = 0;

  void flushLine() {
    out.write(String.fromCharCodes(line));
    line = <int>[];
    cursor = 0;
  }

  final units = raw.runes.toList();
  var i = 0;
  while (i < units.length) {
    final c = units[i];
    if (c == 0x1B) {
      i = _skipEscape(units, i);
      continue;
    }
    i++;
    if (c == 0x0D) {
      if (i < units.length && units[i] == 0x0A) {
        continue; // \r\n обработает ветка \n на следующем шаге.
      }
      cursor = 0;
    } else if (c == 0x0A) {
      flushLine();
      out.write('\n');
    } else if (c == 0x08) {
      if (cursor > 0) {
        cursor--;
      }
    } else if (c == 0x09 || !_isStripped(c)) {
      if (cursor < line.length) {
        line[cursor] = c;
      } else {
        line.add(c);
      }
      cursor++;
    }
  }
  flushLine();
  return out.toString();
}

/// Индекс после escape-последовательности, начатой ESC в [start]; незавершённая
/// последовательность съедает остаток текста.
int _skipEscape(List<int> units, int start) {
  var i = start + 1;
  if (i >= units.length) {
    return units.length;
  }
  final kind = units[i++];
  if (kind == 0x5B) {
    // CSI: финальный байт 0x40–0x7E.
    while (i < units.length) {
      final b = units[i++];
      if (b >= 0x40 && b <= 0x7E) {
        return i;
      }
    }
    return units.length;
  }
  if (kind == 0x5D) {
    // OSC: до BEL или ESC \.
    while (i < units.length) {
      final b = units[i++];
      if (b == 0x07) {
        return i;
      }
      if (b == 0x1B) {
        return i < units.length && units[i] == 0x5C ? i + 1 : i - 1;
      }
    }
    return units.length;
  }
  return i;
}

bool _isStripped(int c) =>
    c < 0x20 ||
    (c >= 0x7F && c <= 0x9F) ||
    (c >= 0x202A && c <= 0x202E) ||
    (c >= 0x2066 && c <= 0x2069);
