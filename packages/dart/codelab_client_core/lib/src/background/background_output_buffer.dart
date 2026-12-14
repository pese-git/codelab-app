import 'dart:convert';

import 'background_output_models.dart';
import 'terminal_text_sanitizer.dart';

/// Исход применения уведомления к буферу вывода.
enum BackgroundApply {
  /// Состояние изменилось.
  applied,

  /// Повтор уже принятого: состояние не меняется (`AGENTS.md` §9).
  duplicate,

  /// Задача уже завершена: поздний `output` или повторный `exit`.
  afterExit,
}

/// Буфер вывода одной фоновой задачи: идемпотентность по байтовому `offset`
/// и ограниченный объём.
///
/// Почему: уведомления `_codelab/background/output` могут повторяться
/// (догон после `session/load`), перекрываться (разное объединение кусков)
/// и теряться (кольцо агента вытеснило начало). Состояние не должно
/// удваивать текст и обязано показать пропуск (design.md change
/// `stream-background-job-output`, D14, D17; `streaming.md` §8, §12–§14).
///
/// Для чего: хранит принятые байты по исходной позиции ([received]),
/// очищенный текст (`TerminalTextSanitizer`, D18), элемент «вывод пропущен»
/// и итог. Последние [maxBytes] текста; отрезанное начало заменяется тем же
/// элементом пропуска. Маскирования секретов нет (Q13), а смещения
/// считаются по исходным байтам, не по очищенному тексту.
///
/// Как использовать: один экземпляр на задачу и сессию, владелец —
/// `BackgroundOutputs` (то есть `SessionHandle`). [applyOutput] и
/// [applyExit] возвращают исход; ревизию и публикацию ведёт владелец.
final class BackgroundOutputBuffer {
  /// Предел хранимого текста на задачу (D17): последний 1 МиБ.
  static const maxBytes = 1024 * 1024;

  /// Малые соседние куски склеиваются, чтобы число сегментов не росло
  /// с числом уведомлений.
  static const _mergeBelowChars = 8192;

  final _segments = <BackgroundOutputSegment>[];
  final _sanitizer = TerminalTextSanitizer();
  var _bytes = 0;

  /// Сколько байт исходного потока принято: следующий ожидаемый `offset`.
  int received = 0;

  /// Итог задачи; `null` — работает. Применяется один раз.
  BackgroundExitView? exit;

  /// Сегменты по порядку (копия, безопасная для публикации).
  List<BackgroundOutputSegment> get segments => List.of(_segments);

  /// Применяет кусок [text] длиной [bytes] байт, начинающийся с [offset].
  BackgroundApply applyOutput(int offset, String text, int bytes) {
    if (exit != null) {
      return BackgroundApply.afterExit;
    }
    final end = offset + bytes;
    if (end <= received) {
      return BackgroundApply.duplicate;
    }
    var tail = text;
    if (offset > received) {
      // Пропуск: на упорядоченном транспорте без потерь его не бывает, но
      // кольцо агента вытесняет начало (D14). Потерянные байты могли быть
      // серединой escape-последовательности.
      _addGap();
      _sanitizer.reset();
    } else if (offset < received) {
      tail = _skipBytes(text, received - offset);
    }
    _append(_sanitizer.clean(tail));
    received = end;
    return BackgroundApply.applied;
  }

  /// Применяет итог. [outputBytes] больше принятого означает потерянный
  /// хвост — перед итогом ставится пропуск.
  BackgroundApply applyExit(BackgroundExitView view, {int? outputBytes}) {
    if (exit != null) {
      return BackgroundApply.afterExit;
    }
    if (outputBytes != null && outputBytes > received) {
      _addGap();
      received = outputBytes;
    }
    exit = view;
    return BackgroundApply.applied;
  }

  /// [text] без первых [skip] байт; символ, начало которого раньше границы,
  /// отбрасывается целиком (агент шлёт целые символы, поэтому такое бывает
  /// только при разном объединении кусков и сдвиге внутри символа).
  static String _skipBytes(String text, int skip) {
    final out = StringBuffer();
    var position = 0;
    for (final rune in text.runes) {
      final length = rune <= 0x7F
          ? 1
          : rune <= 0x7FF
          ? 2
          : rune <= 0xFFFF
          ? 3
          : 4;
      if (position >= skip) {
        out.writeCharCode(rune);
      }
      position += length;
    }
    return out.toString();
  }

  void _addGap() {
    if (_segments.isEmpty || _segments.last is! BackgroundGapSegment) {
      _segments.add(const BackgroundGapSegment());
    }
  }

  void _append(String cleaned) {
    if (cleaned.isEmpty) {
      return;
    }
    _bytes += utf8.encode(cleaned).length;
    final last = _segments.isEmpty ? null : _segments.last;
    if (last is BackgroundTextSegment && last.text.length < _mergeBelowChars) {
      _segments[_segments.length - 1] = BackgroundTextSegment(
        last.text + cleaned,
      );
    } else {
      _segments.add(BackgroundTextSegment(cleaned));
    }
    _trim();
  }

  /// Отрезает начало, пока текста больше [maxBytes]; на его месте остаётся
  /// элемент пропуска.
  void _trim() {
    var excess = _bytes - maxBytes;
    if (excess <= 0) {
      return;
    }
    while (excess > 0 && _segments.isNotEmpty) {
      final first = _segments.first;
      if (first is BackgroundGapSegment) {
        _segments.removeAt(0);
        continue;
      }
      final text = (first as BackgroundTextSegment).text;
      final size = utf8.encode(text).length;
      if (size <= excess) {
        _segments.removeAt(0);
        _bytes -= size;
        excess -= size;
        continue;
      }
      var cut = 0;
      var dropped = 0;
      for (final rune in text.runes) {
        if (dropped >= excess) {
          break;
        }
        dropped += rune <= 0x7F
            ? 1
            : rune <= 0x7FF
            ? 2
            : rune <= 0xFFFF
            ? 3
            : 4;
        cut += rune > 0xFFFF ? 2 : 1;
      }
      _segments[0] = BackgroundTextSegment(text.substring(cut));
      _bytes -= dropped;
      excess -= dropped;
    }
    _segments.insert(0, const BackgroundGapSegment());
  }
}
