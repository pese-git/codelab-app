/// Очистка вывода процесса от управляющих символов и escape-последовательностей.
///
/// Почему: вывод фоновой команды — недоверенные данные процесса (design.md
/// change `stream-background-job-output`, D18). Последовательности OSC 52
/// (запись в буфер обмена), OSC 8 (ссылки) и движения курсора не должны
/// дойти до UI как исполняемые, а цвета SGR в этом change не показываются
/// (решение Q9a): UI получает простой текст.
///
/// Для чего: единственная реализация правила «простой текст» для карточки
/// вызова `exec`; её применяет буфер вывода (`BackgroundOutputBuffer`) к
/// каждому принятому куску. Маскирования секретов здесь НЕТ (решение Q13):
/// очистка только вырезает управляющие символы и не трогает смысловой текст.
///
/// Как использовать: один экземпляр на задачу, куски передаются по порядку
/// в [clean]. Экземпляр хранит состояние разбора, потому что
/// последовательность может оборваться на границе двух уведомлений (кусок
/// ≤ 64 КиБ, D14). Пропуск вывода (`offset` больше принятого) сбрасывает
/// состояние через [reset]: потерянные байты могли быть серединой
/// последовательности.
final class TerminalTextSanitizer {
  /// Предел длины CSI-последовательности: настоящие укладываются в десятки
  /// символов, а оборванная не должна «съесть» весь последующий вывод.
  static const _maxCsiLength = 256;

  /// Предел длины строковой последовательности (OSC, DCS, SOS, PM, APC) по
  /// той же причине, что и [_maxCsiLength]; OSC 52 с картинкой/буфером может
  /// быть длинной, но показывать её всё равно нечего.
  static const _maxStringLength = 4096;

  _State _state = _State.normal;
  int _length = 0;

  /// Сбрасывает разбор в начало (после пропуска вывода).
  void reset() {
    _state = _State.normal;
    _length = 0;
  }

  /// Возвращает [input] без управляющих символов C0 и C1 (кроме `\n` и `\t`)
  /// и без ESC-последовательностей; незавершённая на конце последовательность
  /// продолжится в следующем вызове.
  String clean(String input) {
    final out = StringBuffer();
    for (final unit in input.codeUnits) {
      _consume(unit, out);
    }
    return out.toString();
  }

  void _consume(int unit, StringBuffer out) {
    switch (_state) {
      case _State.normal:
        _normal(unit, out);
      case _State.escape:
        if (unit == 0x5B) {
          _enter(_State.csi);
        } else if (unit == 0x5D || _isStringIntroducer(unit)) {
          _enter(_State.string);
        } else if (unit >= 0x20 && unit <= 0x2F) {
          // nF-последовательность: промежуточные байты до финального.
          _enter(_State.escapeIntermediate);
        } else if (unit >= 0x30 && unit <= 0x7E) {
          _state = _State.normal;
        } else if (unit == 0x1B) {
          _enter(_State.escape);
        } else {
          _state = _State.normal;
          _normal(unit, out);
        }
      case _State.escapeIntermediate:
        if (unit >= 0x30 && unit <= 0x7E) {
          _state = _State.normal;
        } else if (unit >= 0x20 && unit <= 0x2F) {
          _bump(_maxCsiLength);
        } else {
          _state = _State.normal;
          _normal(unit, out);
        }
      case _State.csi:
        if (unit >= 0x40 && unit <= 0x7E) {
          _state = _State.normal;
        } else if (unit >= 0x20 && unit <= 0x3F) {
          _bump(_maxCsiLength);
        } else if (unit == 0x1B) {
          _enter(_State.escape);
        } else {
          // Оборванная последовательность: символ обрабатывается как обычный.
          _state = _State.normal;
          _normal(unit, out);
        }
      case _State.string:
        if (unit == 0x07 || unit == 0x9C) {
          _state = _State.normal;
        } else if (unit == 0x1B) {
          _state = _State.stringEscape;
        } else {
          _bump(_maxStringLength);
        }
      case _State.stringEscape:
        if (unit == 0x5C) {
          _state = _State.normal;
        } else {
          // ESC без `\` — начало новой последовательности.
          _enter(_State.escape);
          _consume(unit, out);
        }
    }
  }

  void _normal(int unit, StringBuffer out) {
    if (unit == 0x1B) {
      _enter(_State.escape);
    } else if (unit == 0x0A || unit == 0x09) {
      out.writeCharCode(unit);
    } else if (unit < 0x20 || (unit >= 0x7F && unit <= 0x9F)) {
      // Остальные C0, DEL и C1 отбрасываются.
    } else {
      out.writeCharCode(unit);
    }
  }

  /// `P` (DCS), `X` (SOS), `^` (PM), `_` (APC) после ESC.
  bool _isStringIntroducer(int unit) =>
      unit == 0x50 || unit == 0x58 || unit == 0x5E || unit == 0x5F;

  void _enter(_State state) {
    _state = state;
    _length = 0;
  }

  void _bump(int limit) {
    _length++;
    if (_length > limit) {
      reset();
    }
  }
}

enum _State { normal, escape, escapeIntermediate, csi, string, stringEscape }
