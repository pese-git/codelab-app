import '../env/background_shell.dart' show TerminalSnapshot;

/// Зеркало вывода терминала клиента: вычисляет приращение между опросами.
///
/// Почему: `terminal/output` возвращает весь текущий вывод клиента (хвост не
/// больше `outputByteLimit`), а приёмнику задачи нужно только новое. Клиент
/// мог отбросить начало вывода между опросами, поэтому одной длины мало —
/// нужен якорь: последние ≤ 4096 байт уже переданного вывода
/// (`17-9-background-commands.md` §17.9.8; design.md change
/// `add-background-jobs`, D15.3).
///
/// Для чего: чистая логика без таймеров и портов — владелец (`JobManager`)
/// решает, когда опрашивать, и применяет результат. Внутренний тип: в барель
/// не экспортируется (D15.2).
///
/// Как использовать: по одному на терминальную задачу; на каждый успешный
/// ответ, который будет применён, вызвать [advance] ровно один раз — он
/// двигает позицию и якорь. Ответ, который отбрасывается (поздний, после
/// терминального состояния), в зеркало не попадает.
final class TerminalMirror {
  /// Предел якоря в байтах UTF-8 (§17.9.8).
  static const anchorBytes = 4096;

  /// Заметка на месте вывода, который клиент отбросил до опроса (D15.3).
  static const gapNote =
      '[Note: some output was dropped by the client terminal before this '
      'point.]\n';

  /// Сколько символов (единиц UTF-16) ответа уже передано приёмнику.
  /// Позиция считается в той же единице, что и сам ответ-строка, поэтому
  /// многобайтный вывод не расходится с индексами `substring`.
  var _seen = 0;
  var _anchor = '';

  /// Приращение ответа [snapshot] и признак потери вывода.
  ///
  /// Без усечения — хвост после уже переданного. С усечением — всё после
  /// последнего вхождения якоря; якоря нет (или ещё ничего не передано) —
  /// клиент отбросил часть вывода: весь ответ и `gap: true`.
  ({String delta, bool gap}) advance(TerminalSnapshot snapshot) {
    final output = snapshot.output;
    String delta;
    var gap = false;
    if (!snapshot.truncated && output.length >= _seen) {
      delta = output.substring(_seen);
    } else {
      final index = _anchor.isEmpty ? -1 : output.lastIndexOf(_anchor);
      if (index >= 0) {
        delta = output.substring(index + _anchor.length);
      } else {
        delta = output;
        gap = true;
      }
    }
    _seen = output.length;
    _anchor = _tailWithinBytes(output);
    return (delta: delta, gap: gap);
  }

  /// Последние символы [text], которые занимают не больше [anchorBytes] байт
  /// UTF-8; суррогатная пара не разрезается. Идёт с конца, поэтому стоит
  /// O([anchorBytes]) независимо от длины вывода.
  static String _tailWithinBytes(String text) {
    var bytes = 0;
    var start = text.length;
    while (start > 0) {
      final unit = text.codeUnitAt(start - 1);
      var width = unit < 0x80 ? 1 : (unit < 0x800 ? 2 : 3);
      var units = 1;
      if (unit >= 0xDC00 &&
          unit <= 0xDFFF &&
          start >= 2 &&
          text.codeUnitAt(start - 2) >= 0xD800 &&
          text.codeUnitAt(start - 2) <= 0xDBFF) {
        width = 4;
        units = 2;
      }
      if (bytes + width > anchorBytes) break;
      bytes += width;
      start -= units;
    }
    return text.substring(start);
  }
}
