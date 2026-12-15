import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_process/codelab_process.dart';
import 'package:meta/meta.dart';

/// Реализация клиентского порта ACP `terminal/*` на `dart:io`.
///
/// Почему: процессы — забота платформы, а не web-безопасного ядра клиента;
/// адаптер общий для app и CLI (`docs/architecture/platform-integration.md`
/// §9–10; форма порта — `add-acp-terminal-client-support/design.md`).
///
/// Как использовать: composition root передаёт экземпляр в
/// `AcpClientApplication(terminalProcessRunner:)`. Вывод stdout и stderr
/// копится вместе и при `outputByteLimit` обрезается с начала по границе
/// символа UTF-8; не запустившийся процесс — `TerminalStartFailure`.
///
/// Запуск процесса внедряется параметром `start` (D7 change
/// `show-embedded-exec-output`): раннер встроенного профиля запускает
/// команду запуском моста, а буфер, `outputByteLimit`, `outputTail`,
/// `changes` и `kill` остаются одной реализацией. Без `start` — `Process.start`.
///
/// Остановка запуска по умолчанию завершает дерево процессов команды
/// (`ProcessTree` из `codelab_process`, D2/D3/D7 change
/// `add-client-process-tree-termination`). [logger] необязателен: с ним после
/// каждой остановки пишется `terminal_process_tree_terminated` без pid,
/// команды, аргументов и `cwd` (D8); без него адаптер молчит, поведение то же.
/// Для внедрённого `start` остановку и её журнал ведёт сам запуск.
final class IoTerminalProcessRunner implements TerminalProcessRunner {
  /// [processTree] — шов тестов (сценарий `snapshot: failed` нельзя получить
  /// на настоящей таблице процессов); в продакшене не передаётся, поэтому
  /// параметр помечен `@visibleForTesting`.
  const IoTerminalProcessRunner({
    TerminalProcessStart? start,
    Logger? logger,
    @visibleForTesting ProcessTree processTree = const ProcessTree(),
  }) : _startOverride = start,
       _logger = logger,
       _processTree = processTree;

  final TerminalProcessStart? _startOverride;
  final Logger? _logger;
  final ProcessTree _processTree;

  @override
  Future<TerminalProcessHandle> start({
    required String command,
    required List<String> args,
    required Map<String, String> env,
    required String cwd,
    int? outputByteLimit,
  }) async {
    try {
      final startProcess = _startOverride ?? _defaultStart;
      final process = await startProcess(
        command: command,
        args: args,
        env: env,
        cwd: cwd,
      );
      return _IoTerminalProcessHandle(
        process,
        outputByteLimit: outputByteLimit,
      );
    } on Object catch (error) {
      throw TerminalStartFailure(
        'Failed to start "$command": ${error is ProcessException ? error.message : error}',
        cause: error,
      );
    }
  }

  /// Запуск по умолчанию: `Process.start` с остановкой дерева и журналом.
  Future<TerminalProcessIo> _defaultStart({
    required String command,
    required List<String> args,
    required Map<String, String> env,
    required String cwd,
  }) async => _DartProcessIo(
    await Process.start(
      command,
      args,
      workingDirectory: cwd,
      environment: env.isEmpty ? null : env,
    ),
    tree: _processTree,
    logger: _logger,
  );
}

/// Запущенный процесс в виде, который нужен буферу раннера: потоки вывода,
/// код выхода и завершение.
///
/// Почему: буфер, обрезка по границе UTF-8 и хвост не должны зависеть от
/// `dart:io` `Process`, иначе мост (`EmbeddedProcess`) пришлось бы дублировать
/// их (D7 change `show-embedded-exec-output`).
///
/// Как использовать: возвращается из [TerminalProcessStart]. [kill]
/// завершает процесс сам (для `Process.start` — дерево процессов:
/// `SIGTERM`, через ~2 с `SIGKILL`) и возвращается после выхода либо вскоре
/// после эскалации.
abstract interface class TerminalProcessIo {
  /// Поток байт stdout; подписка одна, слушает её буфер раннера (вывод
  /// stdout и stderr склеивается в один буфер терминала, spec
  /// `acp-terminal-client`). Поток закрывается, когда процесс закрыл пайп.
  Stream<List<int>> get stdout;

  /// Поток байт stderr; те же правила, что у [stdout]: одна подписка буфера
  /// раннера, закрытие — по закрытию пайпа.
  Stream<List<int>> get stderr;

  /// Код выхода процесса.
  ///
  /// Для процесса, убитого сигналом, адаптер отдаёт то, что сообщила ОС;
  /// раннер сам сводит это к `exitCode`/`signal` ACP (D4 change
  /// `show-embedded-exec-output`).
  Future<int> get exit;

  /// Завершает процесс: `SIGTERM`, затем принудительно.
  ///
  /// Срок `Future` задаёт запуск (D14 change `show-embedded-exec-output`):
  /// оба запуска — запуск по умолчанию (`Process.start`) и раннер хоста
  /// моста — завершают дерево процессов и укладываются не позже ~3 с (сигнал
  /// получают корень и потомки; change `add-client-process-tree-termination`).
  /// Срок не обрезается по таймеру: обрезка оставила бы остановку без
  /// владельца (§12). Требование — spec `acp-terminal-client` «Принудительное
  /// завершение terminal-процесса». Для вышедшего процесса — no-op.
  Future<void> kill();
}

/// Запуск процесса для [IoTerminalProcessRunner]; ошибка запуска оборачивается
/// раннером в `TerminalStartFailure`.
typedef TerminalProcessStart =
    Future<TerminalProcessIo> Function({
      required String command,
      required List<String> args,
      required Map<String, String> env,
      required String cwd,
    });

/// `Process` из `dart:io` как [TerminalProcessIo].
final class _DartProcessIo implements TerminalProcessIo {
  _DartProcessIo(this._process, {required this.tree, this.logger});

  final Process _process;
  final ProcessTree tree;
  final Logger? logger;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  Future<int> get exit => _process.exitCode;

  /// Завершает дерево процессов команды: один проход `SIGTERM` корню и
  /// потомкам, общий срок 2 с, затем `SIGKILL` выжившим (D2 change
  /// `add-client-process-tree-termination`).
  ///
  /// Почему дерево: процесс, игнорирующий `SIGTERM` (`trap '' TERM`), и его
  /// потомки иначе пережили бы и `terminal/kill`, и выход из приложения
  /// (D4 change `add-client-process-shutdown-on-exit`); `npm run dev` или
  /// `sh -c "server & wait"` оставили бы внуков у init. Снимок берётся в
  /// начале, пока корень жив (D3). Исключений нет (D5): отказ таблицы —
  /// `snapshot: failed`, корень всё равно завершён. Итог уходит в журнал
  /// (D8) без идентифицирующих данных; сбой логгера не мешает завершению.
  /// Событие — о завершении, отправившем сигналы: без потомков и без `SIGKILL`
  /// (корень вышел сам между проверкой и чтением) записи нет, кроме
  /// `snapshot: failed` — отказ таблицы виден всегда.
  @override
  Future<void> kill() async {
    final result = await tree.terminate(_process);
    _logResult(result);
  }

  void _logResult(ProcessTreeTermination result) {
    final log = logger;
    if (log == null) return;
    if (result.descendants == 0 &&
        result.killed == 0 &&
        result.snapshot != ProcessTreeStatus.failed) {
      return;
    }
    try {
      final bound = log.bind({logComponentKey: clientComponent});
      final context = {
        'descendants': result.descendants,
        'killed': result.killed,
        'snapshot': result.snapshot.name,
      };
      if (result.snapshot == ProcessTreeStatus.failed) {
        bound.warning('terminal_process_tree_terminated', context: context);
      } else {
        bound.info('terminal_process_tree_terminated', context: context);
      }
    } on Object {
      // Писать о сбое журнала некуда: процессы уже остановлены, `kill()` не
      // должен падать из-за логгера (как `terminal_processes_killed`).
    }
  }
}

final class _IoTerminalProcessHandle implements TerminalProcessHandle {
  _IoTerminalProcessHandle(this._process, {required this.outputByteLimit}) {
    _stdoutSubscription = _process.stdout.listen(
      (chunk) => _appendOutput(_stdoutDecoder, chunk),
      onDone: () {
        _closePipe(_stdoutDecoder);
        _stdoutDone.complete();
      },
    );
    _stderrSubscription = _process.stderr.listen(
      (chunk) => _appendOutput(_stderrDecoder, chunk),
      onDone: () {
        _closePipe(_stderrDecoder);
        _stderrDone.complete();
      },
    );
    unawaited(_process.exit.then(_handleExit));
  }

  /// Сколько ждать конца stdout и stderr после выхода процесса.
  ///
  /// Код выхода может прийти раньше последних байтов вывода (так бывает на
  /// Linux), поэтому вывод дочитывается до конца потоков. Но потомок, ушедший
  /// в фон, может держать каналы открытыми бесконечно — ожидание ограничено,
  /// чтобы `terminal/wait_for_exit` не зависал.
  static const _outputDrainTimeout = Duration(seconds: 2);

  final TerminalProcessIo _process;
  final int? outputByteLimit;

  /// Потоковые декодеры пайпов: у stdout и stderr свой (spec
  /// `acp-terminal-client` «Нормализация вывода terminal-процесса в UTF-8»).
  ///
  /// Почему два: символ, разрезанный между чанками одного пайпа, должен
  /// склеиваться только со своим продолжением, а не с байтами другого пайпа.
  late final _stdoutDecoder = _PipeDecoder(_storeText);
  late final _stderrDecoder = _PipeDecoder(_storeText);

  /// Вывод кусками: байты UTF-8 **нормализованного** текста (результат
  /// декодера пайпа, не сырые байты процесса; D4 «Позиции — байты
  /// нормализованного вывода»), живые куски — `_chunks[_head..]`.
  ///
  /// Почему не `BytesBuilder`: хвост ([outputTail]) и обрезка по
  /// `outputByteLimit` ([_storeChunk]) должны стоить O(размер хвоста / куска),
  /// а не копировать весь буфер на каждый кусок. Начало отбрасывается
  /// сдвигом [_head] (куски целиком) и срезом первого куска.
  final _chunks = <List<int>>[];
  var _head = 0;

  /// Абсолютная позиция (в байтах всего вывода) первого байта каждого куска
  /// из [_chunks]; параллельный список. Нужен [outputSince]: двоичный поиск
  /// куска по позиции даёт чтение за O(log n + maxBytes), а не обход буфера.
  final _starts = <int>[];

  /// Полный объём нормализованного вывода в байтах без учёта вытеснения по
  /// `outputByteLimit`;
  /// позиция начала живого буфера — `_total - _size`.
  var _total = 0;

  /// Суммарный размер живых кусков в байтах.
  var _size = 0;
  late final StreamSubscription<List<int>> _stdoutSubscription;
  late final StreamSubscription<List<int>> _stderrSubscription;
  final _exitCompleter = Completer<TerminalProcessState>();
  final _stdoutDone = Completer<void>();
  final _stderrDone = Completer<void>();

  /// Сигналы [changes]; закрывается в [_handleExit] после дочитывания вывода
  /// и выставления статуса (D3 change `show-terminal-output-in-tool-call`).
  final _changes = StreamController<void>.broadcast();

  var _truncated = false;

  /// Код выхода уже получен (вывод может ещё дочитываться): повторный
  /// [kill] после этого не шлёт сигналов (D4: no-op для вышедшего).
  var _exitCodeReceived = false;

  Future<void>? _killing;
  TerminalProcessState _state = const TerminalProcessState.running();

  /// Кеш декодированного [output].
  ///
  /// Почему: полный `output` читает `terminal/output` (агент может
  /// опрашивать его часто), а декодирование всего буфера на каждое чтение —
  /// O(N). Окно снимка (D5) полный `output` не читает — оно берёт
  /// [outputTail]. Сбрасывается на новом куске и при обрезке
  /// ([_appendOutput]); без нового вывода повторное чтение возвращает тот же
  /// объект строки. [outputTail] кеш не сбрасывает; при буфере не длиннее
  /// `maxBytes` заполняет его через [output].
  String? _decodedOutput;

  @override
  String get output => _decodedOutput ??= utf8.decode(
    _joinChunks(_head, 0, _size),
    allowMalformed: true,
  );

  /// Вывод с абсолютной байтовой позиции [offset] (порт `outputSince`, change
  /// `stream-background-job-output`, D4; spec `acp-terminal-client` «Чтение
  /// вывода terminal-процесса с позиции»).
  ///
  /// Почему здесь: поток `_codelab/terminal/output` читает приращения с
  /// курсора и не хранит вторую копию вывода, а хранение кусками уже есть у
  /// [outputTail]. Время — O(log n + maxBytes): кусок с позицией ищется
  /// двоичным поиском по [_starts], копируются только нужные [maxBytes].
  ///
  /// Контракт: все позиции — байты нормализованного UTF-8. Если [offset]
  /// раньше начала буфера (вывод вытеснен), чтение идёт с начала буфера;
  /// позиция выравнивается вперёд до границы символа; текст обрезается по
  /// [maxBytes] на границе символа. Буфер содержит только целые символы
  /// (незавершённая последовательность ждёт в декодере пайпа), поэтому
  /// `to == from + utf8.encode(text).length` и `to <= total`. Буфер, [output], [outputTail] и [truncated] не меняются.
  @override
  ({int from, int to, String text, int total}) outputSince(
    int offset,
    int maxBytes,
  ) {
    if (offset < 0) {
      throw ArgumentError.value(offset, 'offset', 'must be >= 0');
    }
    if (maxBytes < 1) {
      throw ArgumentError.value(maxBytes, 'maxBytes', 'must be >= 1');
    }
    final total = _total;
    final bufferStart = total - _size;
    var from = offset < bufferStart ? bufferStart : offset;
    if (from >= total) {
      return (from: total, to: total, text: '', total: total);
    }
    final length = maxBytes < total - from ? maxBytes : total - from;

    // Последний живой кусок, начавшийся не позже `from`.
    var low = _head;
    var high = _chunks.length - 1;
    while (low < high) {
      final mid = (low + high + 1) >> 1;
      if (_starts[mid] <= from) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    final bytes = Uint8List(length);
    var filled = 0;
    for (var i = low; i < _chunks.length && filled < length; i++) {
      final chunk = _chunks[i];
      final begin = i == low ? from - _starts[i] : 0;
      final count = chunk.length - begin < length - filled
          ? chunk.length - begin
          : length - filled;
      bytes.setRange(filled, filled + count, chunk, begin);
      filled += count;
    }

    // Левый край: байты продолжения пропускаются, символ читается целиком
    // со своего начала (позиция `from` сдвигается вместе с ними).
    var start = 0;
    while (start < length && (bytes[start] & 0xC0) == 0x80) {
      start++;
    }
    from += start;
    // Правый край: буфер уже нормализован (целые символы), здесь остаётся
    // лишь выравнивание по maxBytes.
    var end = length;
    var lead = end - 1;
    while (lead >= start && (bytes[lead] & 0xC0) == 0x80) {
      lead--;
    }
    if (lead >= start) {
      final byte = bytes[lead];
      final need = byte >= 0xF0
          ? 4
          : byte >= 0xE0
          ? 3
          : byte >= 0xC0
          ? 2
          : 1;
      if (lead + need > end) {
        end = lead;
      }
    }
    // Буфер — валидный UTF-8, поэтому декодирование не теряет байты и
    // `to` считается напрямую по длине прочитанного.
    return (
      from: from,
      to: from + (end - start),
      text: utf8.decode(Uint8List.sublistView(bytes, start, end)),
      total: total,
    );
  }

  @override
  ({String text, bool cut}) outputTail(int maxBytes) {
    if (maxBytes < 1) {
      throw ArgumentError.value(maxBytes, 'maxBytes', 'must be >= 1');
    }
    if (_size <= maxBytes) {
      return (text: output, cut: false);
    }
    // Хвост собирается с конца: берутся только куски, попавшие в `maxBytes`,
    // поэтому стоимость — O(maxBytes), а не O(буфер) (D3).
    var index = _chunks.length;
    var covered = 0;
    while (index > _head && covered < maxBytes) {
      index--;
      covered += _chunks[index].length;
    }
    final skipInFirst = covered - maxBytes; // > 0 только у первого куска
    final bytes = _joinChunks(index, skipInFirst, maxBytes);
    // Выравнивание вперёд до границы символа: как в `_storeChunk`.
    var start = 0;
    while (start < bytes.length && (bytes[start] & 0xC0) == 0x80) {
      start++;
    }
    return (
      text: utf8.decode(
        start == 0 ? bytes : Uint8List.sublistView(bytes, start),
        allowMalformed: true,
      ),
      cut: true,
    );
  }

  /// Склеивает куски с [from] до конца, пропустив [skip] байт первого;
  /// [length] — ожидаемый итоговый размер.
  Uint8List _joinChunks(int from, int skip, int length) {
    final result = Uint8List(length);
    var offset = 0;
    for (var i = from; i < _chunks.length; i++) {
      final chunk = _chunks[i];
      final begin = i == from ? skip : 0;
      final count = chunk.length - begin;
      result.setRange(offset, offset + count, chunk, begin);
      offset += count;
    }
    return result;
  }

  @override
  bool get truncated => _truncated;

  @override
  TerminalProcessState get state => _state;

  @override
  Future<TerminalProcessState> waitForExit() => _exitCompleter.future;

  @override
  Stream<void> get changes => _changes.stream;

  /// Делегирует остановку [TerminalProcessIo.kill]: срок и охват сигнала
  /// задаёт именно он, а не этот класс (D7/D14 change
  /// `show-embedded-exec-output`).
  ///
  /// Для запуска по умолчанию (`Process.start`) — процесс команды и его
  /// потомки: `SIGTERM`, через общий срок 2 с `SIGKILL` выжившим (D2/D3/D7
  /// change `add-client-process-tree-termination`); Future завершается
  /// не позже ~3 с. Для раннера хоста (`hostProcessLauncher`)
  /// `TerminalProcessIo.kill()` тоже останавливает дерево процессов не позже
  /// ~3 с. Для вышедшего процесса — no-op, снимок таблицы не берётся;
  /// параллельные вызовы делят одно завершение.
  @override
  Future<void> kill() {
    if (_exitCodeReceived || _state is TerminalProcessExited) {
      return Future<void>.value();
    }
    return _killing ??= _terminate();
  }

  Future<void> _terminate() => _process.kill();

  void _appendOutput(_PipeDecoder decoder, List<int> chunk) {
    // Сигнал только если буфер вырос: чанк с половиной символа остаётся в
    // декодере и в буфер не попадает.
    if (decoder.add(chunk)) {
      // После обновления буфера: подписчик читает уже готовый `outputTail`.
      _changes.add(null);
    }
  }

  /// Закрытие пайпа: незавершённая последовательность сбрасывается как
  /// U+FFFD (spec «Нормализация…», сценарий «Незавершённая последовательность
  /// при выходе»).
  void _closePipe(_PipeDecoder decoder) {
    if (decoder.flush()) {
      _changes.add(null);
    }
  }

  /// Принимает нормализованный текст декодера пайпа: кодирует в UTF-8 и
  /// кладёт в буфер ([_storeChunk]).
  void _storeText(String text) {
    _decodedOutput = null;
    _storeChunk(utf8.encode(text));
  }

  /// Добавляет [chunk] в буфер и обрезает начало по `outputByteLimit`.
  void _storeChunk(List<int> chunk) {
    _chunks.add(chunk);
    _starts.add(_total);
    _total += chunk.length;
    _size += chunk.length;
    final limit = outputByteLimit;
    if (limit == null || _size <= limit) {
      return;
    }

    // Отбрасываем начало, не копируя буфер: куски целиком сдвигом `_head`,
    // первый оставшийся — срезом.
    var drop = _size - limit;
    while (_head < _chunks.length && _chunks[_head].length <= drop) {
      drop -= _chunks[_head].length;
      _size -= _chunks[_head].length;
      _dropHeadChunk();
    }
    if (drop > 0) {
      _chunks[_head] = _chunks[_head].sublist(drop);
      _starts[_head] += drop;
      _size -= drop;
    }
    // Сдвигаем начало вперёд за байты продолжения UTF-8 (`10xxxxxx`), чтобы
    // обрезка пришлась на границу символа: сохранённый вывод чуть короче
    // `outputByteLimit`, как требует поле `outputByteLimit` ACP
    // `terminal/create` (`docs/protocols/acp/protocol/10-Terminal.md`).
    while (_head < _chunks.length) {
      final first = _chunks[_head];
      var skip = 0;
      while (skip < first.length && (first[skip] & 0xC0) == 0x80) {
        skip++;
      }
      if (skip == 0) {
        break;
      }
      _size -= skip;
      if (skip == first.length) {
        _dropHeadChunk();
      } else {
        _chunks[_head] = first.sublist(skip);
        _starts[_head] += skip;
        break;
      }
    }
    // Освобождаем отброшенные куски, когда их накопилось много.
    if (_head > 64 && _head * 2 > _chunks.length) {
      _chunks.removeRange(0, _head);
      _starts.removeRange(0, _head);
      _head = 0;
    }
    _truncated = true;
  }

  /// Сдвигает начало буфера на один кусок, заменяя его пустым: память
  /// освобождается сразу, а не при компактации `_chunks`.
  void _dropHeadChunk() {
    _chunks[_head] = const <int>[];
    _head++;
  }

  Future<void> _handleExit(int exitCode) async {
    _exitCodeReceived = true;
    try {
      await Future.wait([
        _stdoutDone.future,
        _stderrDone.future,
      ]).timeout(_outputDrainTimeout);
    } on TimeoutException {
      // Каналы держит фоновый потомок; вывод, пришедший до этого момента,
      // уже сохранён.
    }
    // Подписки снимаются до сброса декодеров: после сброса чанки уже не
    // принимаются. Если каналы держит фоновый потомок, пайп не закрылся —
    // незавершённый хвост сбрасывается здесь, до статуса `exited` и до
    // последнего сигнала `changes`.
    unawaited(_stdoutSubscription.cancel());
    unawaited(_stderrSubscription.cancel());
    _closePipe(_stdoutDecoder);
    _closePipe(_stderrDecoder);
    // Статус выводится из кода выхода ОС, а не из отправленного сигнала:
    // процесс мог выйти сам или обработать SIGTERM (D14). Выбор платформы
    // изолирован здесь, в адаптере (`AGENTS.md` §11).
    _state = terminalStateFromExitCode(exitCode, posix: !Platform.isWindows);
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(_state);
    }
    // Последний сигнал — выход со статусом `exited`; затем поток закрывается,
    // поздний подписчик получает `done` (D3). События broadcast доставляются
    // до `done`, порядок сохраняется.
    _changes.add(null);
    unawaited(_changes.close());
  }
}

/// Потоковый декодер одного пайпа: сырые байты → нормализованный UTF-8.
///
/// Почему: позиции порта `outputSince` считаются в байтах нормализованного
/// вывода (D4), а неверные байты и разрезанные чанками символы иначе дали бы
/// расхождение между `to` и длиной текста.
///
/// Как использовать: [add] на каждый чанк пайпа, [flush] один раз при
/// закрытии пайпа или выходе процесса; оба возвращают `true`, если в буфер
/// добавился текст. Хвост из незавершённой последовательности держит сам
/// декодер.
final class _PipeDecoder {
  _PipeDecoder(this._store) {
    _sink = const Utf8Decoder(
      allowMalformed: true,
    ).startChunkedConversion(_TextSink(_onText));
  }

  final void Function(String text) _store;
  late final ByteConversionSink _sink;
  var _produced = false;
  var _closed = false;

  void _onText(String text) {
    if (text.isNotEmpty) {
      _produced = true;
      _store(text);
    }
  }

  bool add(List<int> chunk) {
    if (_closed) {
      return false;
    }
    _produced = false;
    _sink.add(chunk);
    return _produced;
  }

  /// Сбрасывает хвост как U+FFFD; повторный вызов — no-op.
  bool flush() {
    if (_closed) {
      return false;
    }
    _closed = true;
    _produced = false;
    _sink.close();
    return _produced;
  }
}

final class _TextSink implements Sink<String> {
  const _TextSink(this._onText);

  final void Function(String text) _onText;

  @override
  void add(String data) => _onText(data);

  @override
  void close() {}
}

/// Состояние вышедшего процесса по коду выхода `Process.exitCode`.
///
/// Почему: на POSIX отрицательный код означает завершение сигналом (`-15` —
/// `SIGTERM`), а на Windows это NTSTATUS-код (`0xC0000005` приходит как
/// `-1073741819`), и называть его сигналом нельзя (D14 change
/// `add-client-process-shutdown-on-exit`). Инвариант состояния: ровно одно из
/// `exitCode` и `signal` непусто (`TerminalProcessState.exited`).
///
/// Для чего: чистая функция без обращения к платформе — обе ветки проверяются
/// тестом; платформу выбирает вызывающий адаптер ([posix]).
///
/// Как использовать: `terminalStateFromExitCode(code, posix: !Platform.isWindows)`.
/// На Windows отрицательный код отдаётся беззнаковым 32-битным `exitCode`,
/// `signal` — `null`.
TerminalProcessState terminalStateFromExitCode(
  int exitCode, {
  required bool posix,
}) {
  if (exitCode >= 0) {
    return TerminalProcessState.exited(exitCode: exitCode);
  }
  if (posix) {
    return TerminalProcessState.exited(signal: _signalName(-exitCode));
  }
  return TerminalProcessState.exited(exitCode: exitCode & 0xFFFFFFFF);
}

/// Имя сигнала по номеру из отрицательного кода выхода `Process.exitCode`.
///
/// Почему только часть номеров: имена даны лишь сигналам с одинаковым номером
/// на Linux и macOS; номера прочих различаются (`SIGUSR1` — 10 на Linux и 30
/// на macOS), и угадывать имя по номеру нельзя. Остальные номера отдаются как
/// `SIG<n>` (D14 change `add-client-process-shutdown-on-exit`). Формат строки
/// ACP не задаёт (`signal: string | null`), таблица — решение CodeLab.
String _signalName(int number) => switch (number) {
  1 => 'SIGHUP',
  2 => 'SIGINT',
  3 => 'SIGQUIT',
  6 => 'SIGABRT',
  9 => 'SIGKILL',
  11 => 'SIGSEGV',
  13 => 'SIGPIPE',
  14 => 'SIGALRM',
  15 => 'SIGTERM',
  _ => 'SIG$number',
};
