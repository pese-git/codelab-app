import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

import 'prompt_turn_id.dart';
import 'terminal_access.dart';

part 'terminal_output.freezed.dart';

/// Предел хвоста текста снимка терминала в символах UTF-16 (D6 change
/// `show-terminal-output-in-tool-call`).
const terminalOutputTailLimit = 65536;

/// Предел чтения хвоста вывода у процесса в байтах:
/// `TerminalProcessHandle.outputTail(terminalOutputReadLimit)`.
///
/// Почему 4×: предел хвоста снимка — 65 536 символов UTF-16, а символ UTF-8
/// занимает до 3 байт (BMP), так что 3 × 65 536 байт могут дать ровно
/// 65 536 символов без запаса на отбрасываемую первую неполную строку. Чтение
/// 4 × [terminalOutputTailLimit] = 262 144 байт даёт запас для выравнивания по
/// строке и при трёхбайтовых символах, оставаясь O(const) на окно склейки
/// (design.md D6, пересмотр Q4).
const terminalOutputReadLimit = 4 * terminalOutputTailLimit;

/// Снимок вывода встроенного терминала для отображения.
///
/// Почему: процесс и его вывод принадлежат ядру клиента, а строка вызова должна
/// показывать вывод и после `terminal/release`, когда `terminalId` для методов
/// `terminal/*` уже неизвестен (acp-terminal-client «Снимок вывода
/// встроенного терминала», D1). Реестр процессов — протокольное состояние,
/// снимок — отображение; поэтому они хранятся раздельно.
///
/// Для чего: хосты читают снимки из `AcpSession.terminals`; kit строит из них
/// представление вызова. Состояние процесса — тот же автомат
/// [TerminalProcessState], без новых флагов (`AGENTS.md` §8); [released] —
/// факт освобождения, не влияющий на то, что видно.
///
/// Как использовать: снимки создаёт и заменяет только `AcpClientApplication`
/// (создание в `terminal/create`, привязка по живому кадру — D4, обновление по
/// `TerminalProcessHandle.changes` — D5). Снимок иммутабелен; объект не
/// заменяется, пока ничего не изменилось, поэтому сравнение по идентичности
/// достаточно для инкрементальной проекции (D2).
@freezed
sealed class TerminalOutput with _$TerminalOutput {
  const factory TerminalOutput({
    required TerminalId terminalId,

    /// Хвост накопленного вывода, не длиннее [terminalOutputTailLimit];
    /// при обрезке первая неполная строка отброшена.
    @Default('') String text,

    /// Начало вывода отброшено адаптером (`outputByteLimit`) или пределом
    /// хвоста.
    @Default(false) bool truncated,
    @Default(TerminalProcessState.running()) TerminalProcessState state,

    /// `terminal/release` выполнен; снимок остаётся с последним выводом.
    @Default(false) bool released,

    /// Вызовы, чьи живые кадры встроили этот терминал (D4), и ход каждого
    /// такого кадра. Реплей `session/load` не привязывает.
    ///
    /// Почему пара (вызов, ход), а не один `toolCallId`: `terminalId` и
    /// `toolCallId` не уникальны во времени — после reconnect id нумеруются
    /// заново, и реплей `session/load` несёт `call_0` с `term-3` из прошлого
    /// соединения; новый процесс с тем же `term-3` и живой кадр нового хода с
    /// тем же `call_0` иначе показали бы свой вывод в строке реплея. Id хода
    /// уникален в экземпляре приложения (счётчик `turn-N`), поэтому проектор
    /// показывает снимок только в строке этого хода.
    @Default({}) Map<ToolCallId, PromptTurnId> shownIn,
  }) = _TerminalOutput;
}

/// Хвост [raw] не длиннее [limit] символов; возвращает хвост и признак обрезки.
///
/// Почему отбрасывается первая неполная строка: хвост, начатый посреди строки
/// (и посреди escape-последовательности), вводит в заблуждение и ломает
/// очистку текста (D6, D8). Если строка начинается ровно на границе обрезки
/// или переводов строки в хвосте нет вовсе, хвост остаётся как есть.
({String text, bool cut}) terminalOutputTail(
  String raw, {
  int limit = terminalOutputTailLimit,
}) {
  if (raw.length <= limit) {
    return (text: raw, cut: false);
  }
  final start = raw.length - limit;
  if (raw.codeUnitAt(start - 1) == 0x0A) {
    return (text: raw.substring(start), cut: true);
  }
  final newline = raw.indexOf('\n', start);
  if (newline < 0 || newline == raw.length - 1) {
    return (text: raw.substring(start), cut: true);
  }
  return (text: raw.substring(newline + 1), cut: true);
}
