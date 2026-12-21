import 'package:codelab_client_acp/codelab_client_acp.dart'
    show terminalOutputTail, terminalOutputTailLimit;

import '../transcript/terminal_text.dart';
import '../transcript/transcript_item.dart';

/// Исход применения уведомления к буферу вывода.
enum BackgroundApply {
  /// Состояние изменилось.
  applied,

  /// Повтор уже принятого: состояние не меняется (`AGENTS.md` §9).
  duplicate,

  /// Задача уже завершена: поздний `output` или повторный `exit`.
  afterExit,
}

/// Итог фоновой задачи, принятый из `_codelab/background/exit`.
final class BackgroundExit {
  const BackgroundExit({this.exitCode, this.signal});

  final int? exitCode;
  final String? signal;
}

/// Буфер вывода одной фоновой задачи: идемпотентность по байтовому `offset`,
/// потоковая очистка и хвост STO.
///
/// Почему: уведомления `_codelab/background/output` могут повторяться (догон
/// после `session/load`), перекрываться (разное объединение кусков) и
/// теряться (кольцо агента вытеснило начало). Состояние не должно удваивать
/// текст и обязано показать пропуск (design.md change
/// `stream-background-job-output`, D17, D20; `streaming.md` §8, §12–§14).
///
/// Для чего: хранит позицию [received] в исходных байтах (смещения считаются
/// по ним, а не по очищенному тексту), очищенный текст в [TerminalTextStream]
/// (правила STO, одна реализация) и признак [truncated]. Хвост отдаётся теми
/// же числами и выравниванием, что у снимков терминалов
/// ([terminalOutputTailLimit], [terminalOutputTail]). Пропуск по `offset`
/// сбрасывает текст и состояние разбора и ставит [truncated] — отдельного
/// маркера в тексте нет (Q19). Маскирования секретов нет (Q13).
///
/// Как использовать: один экземпляр на задачу и сессию, владелец —
/// `BackgroundOutputs`. [applyOutput] и [applyExit] возвращают исход;
/// публикацией управляет владелец, а [view] строит значение для проектора.
final class BackgroundOutputBuffer {
  final _stream = TerminalTextStream(storeLimit: terminalOutputTailLimit);
  var _truncated = false;

  /// Сколько байт исходного потока принято: следующий ожидаемый `offset`.
  int received = 0;

  /// Итог задачи; `null` — работает. Применяется один раз.
  BackgroundExit? exit;

  /// Принят хотя бы один `output` или итог.
  bool touched = false;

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
      // кольцо агента вытесняет начало (D14). Принятый текст отбрасывается, а
      // потерянные байты могли быть серединой escape-последовательности.
      _stream.reset();
      _truncated = true;
    } else if (offset < received) {
      tail = _skipBytes(text, received - offset);
    }
    _stream.add(tail);
    received = end;
    touched = true;
    return BackgroundApply.applied;
  }

  /// Применяет итог. [outputBytes] только диагностика агента: `truncated`
  /// ставят пропуск по `offset` и обрезка хвоста, а расхождение объёма не
  /// ставит (спецификация «Вывод фоновых задач в клиенте» этого не требует;
  /// пропущенный по `offset` вывод уже виден как `truncated`).
  BackgroundApply applyExit(BackgroundExit value, {int? outputBytes}) {
    if (exit != null) {
      return BackgroundApply.afterExit;
    }
    exit = value;
    touched = true;
    return BackgroundApply.applied;
  }

  /// Текст и признак усечения для публикации.
  ({String text, bool truncated}) get snapshot {
    final tail = terminalOutputTail(_stream.text);
    return (text: tail.text, truncated: _truncated || _stream.cut || tail.cut);
  }

  /// Статус показа по итогу или, пока его нет, по состоянию метки реплея.
  static TerminalStatusView statusOf(BackgroundExit? exit) => exit == null
      ? const TerminalStatusView.running()
      : TerminalStatusView.exited(exitCode: exit.exitCode, signal: exit.signal);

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
}
