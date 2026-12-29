import '../env/background_shell.dart' show TerminalSnapshot;

/// Текст заметки о потере вывода терминала клиента (строка для модели).
///
/// Почему отдельная константа: заметку на месте потери ставят два пути —
/// опрос ([TerminalMirror]) и поток `terminalEvents`, который принимает
/// `codelab_agent_acp` (design.md change `stream-background-job-output`, D4:
/// «константа ядра экспортируется из бареля»); текст для модели живёт в ядре
/// (D15.2 (в) `add-background-jobs`). Как использовать: приёмник потока
/// добавляет её в вывод задачи на пропуске смещения.
const terminalGapNote =
    '[Note: some output was dropped by the client terminal before this '
    'point.]\n';

/// Зеркало вывода терминала клиента: вычисляет приращение между опросами.
///
/// Почему: `terminal/output` возвращает весь текущий вывод клиента (хвост не
/// больше `outputByteLimit`), а приёмнику задачи нужно только новое. Клиент
/// мог отбросить начало вывода между опросами, поэтому одной длины мало —
/// нужен якорь: последние ≤ 4096 байт уже переданного вывода
/// (`17-9-background-commands.md` §17.9.8; design.md change
/// `add-background-jobs`, D15.3).
///
/// Для чего: чистая логика без таймеров и портов — владелец (`TerminalPoller`)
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

  /// Заметка на месте вывода, который клиент отбросил до опроса (D15.3):
  /// потеря установлена (`anchor_missing`).
  static const gapNote = terminalGapNote;

  /// Заметка неоднозначного якоря (`anchor_ambiguous`): потеря возможна, но
  /// не установлена — отличается словом `may` (D15.3, «Якорь», п. 5).
  static const ambiguousNote =
      '[Note: some output may have been dropped by the client terminal before '
      'this point.]\n';

  /// Сколько символов (единиц UTF-16) ответа уже передано приёмнику.
  /// Позиция считается в той же единице, что и сам ответ-строка, поэтому
  /// многобайтный вывод не расходится с индексами `substring`.
  var _seen = 0;
  var _anchor = '';

  /// Приращение ответа [snapshot] и причина возможной потери вывода.
  ///
  /// Без усечения — хвост после уже переданного. С усечением приращение
  /// ищется по якорю среди вхождений, которые кончаются не правее
  /// `min(seen, len)` (окно: клиент только отбрасывает начало, вхождение
  /// правее `seen` лежит в новом выводе и настоящим быть не может):
  /// одно вхождение — вывод после него; ни одного — весь ответ и
  /// [TerminalMirrorStep.cause] [OutputGapCause.anchorMissing]; несколько — вывод после
  /// последнего и [OutputGapCause.anchorAmbiguous] (D15.3, «Якорь», п. 1–5).
  TerminalMirrorStep advance(TerminalSnapshot snapshot) {
    final output = snapshot.output;
    String delta;
    OutputGapCause? cause;
    if (!snapshot.truncated && output.length >= _seen) {
      delta = output.substring(_seen);
    } else {
      final window = _seen < output.length ? _seen : output.length;
      final found = _anchor.isEmpty
          ? const _Occurrences(0, 0)
          : _findOccurrences(output, _anchor, window);
      if (found.count == 0) {
        delta = output;
        cause = OutputGapCause.anchorMissing;
      } else {
        delta = output.substring(found.lastEnd);
        if (found.count > 1) cause = OutputGapCause.anchorAmbiguous;
      }
    }
    _seen = output.length;
    _anchor = _tailWithinBytes(output);
    return TerminalMirrorStep(delta, cause);
  }

  /// Число вхождений [pattern] в `text[0, limit)` (перекрывающиеся тоже) и
  /// конец последнего. Окно проходится целиком: нужно именно последнее
  /// вхождение, а не только факт неоднозначности.
  ///
  /// Почему не `String.lastIndexOf`/`indexOf`: у них худший случай `O(n·m)`,
  /// а ответ — до `jobs.buffer_bytes` (16 МиБ) при якоре 4096 байт; на выводе
  /// вида `aaaa…` это порядка 6·10¹⁰ сравнений на каждом опросе. Здесь —
  /// префикс-функция (KMP), `O(n + m)`, без зависимостей (PKG-2; D15.3).
  static _Occurrences _findOccurrences(String text, String pattern, int limit) {
    final m = pattern.length;
    if (m == 0 || limit < m) return const _Occurrences(0, 0);
    final fail = List<int>.filled(m, 0);
    for (var i = 1, k = 0; i < m; i++) {
      while (k > 0 && pattern.codeUnitAt(i) != pattern.codeUnitAt(k)) {
        k = fail[k - 1];
      }
      if (pattern.codeUnitAt(i) == pattern.codeUnitAt(k)) k++;
      fail[i] = k;
    }
    var count = 0;
    var lastEnd = 0;
    var k = 0;
    for (var i = 0; i < limit; i++) {
      final unit = text.codeUnitAt(i);
      while (k > 0 && unit != pattern.codeUnitAt(k)) {
        k = fail[k - 1];
      }
      if (unit == pattern.codeUnitAt(k)) k++;
      if (k == m) {
        count++;
        lastEnd = i + 1;
        k = fail[m - 1];
      }
    }
    return _Occurrences(count, lastEnd);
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

/// Причина возможной потери вывода на шаге зеркала.
///
/// Почему: две причины различаются заметкой для приёмника и значением поля
/// `cause` лога `job.output_gap`; закрытый enum не даёт разойтись строкам
/// (D15.3, «Якорь»).
///
/// Как использовать: [TerminalMirrorStep.cause]; [wireName] — значение для
/// лога, оно не меняется.
enum OutputGapCause {
  /// Якоря в окне поиска нет: потеря установлена.
  anchorMissing('anchor_missing'),

  /// Якорь встречается в окне больше одного раза: потеря возможна.
  anchorAmbiguous('anchor_ambiguous');

  const OutputGapCause(this.wireName);

  /// Значение поля `cause` лога `job.output_gap`.
  final String wireName;
}

/// Шаг зеркала: приращение и причина потери вывода (`null` — якорь
/// однозначен, потери нет).
final class TerminalMirrorStep {
  const TerminalMirrorStep(this.delta, this.cause);

  /// Новый вывод для приёмника.
  final String delta;

  /// Причина потери вывода или `null`; её [OutputGapCause.wireName] — поле
  /// `cause` лога `job.output_gap`.
  final OutputGapCause? cause;

  /// Заметка для приёмника перед [delta] или `null`.
  String? get note => switch (cause) {
    OutputGapCause.anchorMissing => TerminalMirror.gapNote,
    OutputGapCause.anchorAmbiguous => TerminalMirror.ambiguousNote,
    null => null,
  };
}

final class _Occurrences {
  const _Occurrences(this.count, this.lastEnd);

  final int count;
  final int lastEnd;
}
