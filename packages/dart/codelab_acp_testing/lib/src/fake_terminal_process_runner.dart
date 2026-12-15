import 'dart:async';
import 'dart:convert';

import 'package:codelab_client_acp/codelab_client_acp.dart';

/// A recorded call to [FakeTerminalProcessRunner.start].
final class FakeTerminalProcessStart {
  const FakeTerminalProcessStart({
    required this.command,
    required this.args,
    required this.env,
    required this.cwd,
    required this.outputByteLimit,
  });

  final String command;
  final List<String> args;
  final Map<String, String> env;
  final String cwd;
  final int? outputByteLimit;
}

/// Deterministic [TerminalProcessRunner] test double — no real OS process,
/// full manual control over output/exit via the returned
/// [FakeTerminalProcessHandle]s, for unit tests exercising `terminal/*`
/// handling in `AcpClientApplication` without spawning anything.
final class FakeTerminalProcessRunner implements TerminalProcessRunner {
  final started = <FakeTerminalProcessStart>[];
  final handles = <FakeTerminalProcessHandle>[];
  Object? nextStartFailure;

  @override
  Future<TerminalProcessHandle> start({
    required String command,
    required List<String> args,
    required Map<String, String> env,
    required String cwd,
    int? outputByteLimit,
  }) async {
    final failure = nextStartFailure;
    if (failure != null) {
      nextStartFailure = null;
      throw failure;
    }

    started.add(
      FakeTerminalProcessStart(
        command: command,
        args: args,
        env: env,
        cwd: cwd,
        outputByteLimit: outputByteLimit,
      ),
    );
    final handle = FakeTerminalProcessHandle(outputByteLimit: outputByteLimit);
    handles.add(handle);
    return handle;
  }
}

/// Пайп вывода фейкового процесса: у каждого свой потоковый декодер UTF-8
/// ([FakeTerminalProcessHandle.appendBytes]).
enum FakeOutputPipe { stdout, stderr }

/// Управляемый вручную handle процесса для тестов `terminal/*`.
///
/// Почему: ядру клиента нужен тот же сигнал [changes], что даёт настоящий
/// адаптер порта (`design.md` D3, D5), иначе живое обновление вывода
/// терминала в тестах не проверить.
///
/// Как использовать: тест вызывает [appendOutput] и [exit]; каждый вызов
/// шлёт сигнал, а [exit] после сигнала закрывает поток.
final class FakeTerminalProcessHandle implements TerminalProcessHandle {
  FakeTerminalProcessHandle({this.outputByteLimit});

  final int? outputByteLimit;
  final _exitCompleter = Completer<TerminalProcessState>();

  /// Живой буфер: байты UTF-8 нормализованного вывода (spec
  /// `acp-terminal-client` «Нормализация вывода terminal-процесса в UTF-8»).
  /// Позиции [outputSince] — байты этого буфера, как у настоящего адаптера.
  var _bytes = <int>[];
  final _changes = StreamController<void>.broadcast();

  var _truncated = false;

  /// Полный объём записанного вывода в байтах UTF-8, без учёта усечения.
  var _totalBytes = 0;

  /// Потоковые декодеры пайпов: у stdout и stderr свой, чтобы символ,
  /// разрезанный между чанками одного пайпа, не склеивался с байтами другого.
  late final _decoders = {
    for (final pipe in FakeOutputPipe.values) pipe: _PipeDecoder(_store),
  };
  var killCallCount = 0;
  TerminalProcessState _state = const TerminalProcessState.running();

  @override
  String get output => utf8.decode(_bytes, allowMalformed: true);

  @override
  bool get truncated => _truncated;

  /// Хвост буфера не больше [maxBytes] байт UTF-8 (`design.md` D3).
  ///
  /// Почему: ядро клиента читает снимок вывода ограниченным хвостом, а не
  /// всем буфером; фейк обязан держать тот же контракт, что настоящий адаптер.
  ///
  /// Для чего: начало сдвигается вперёд до границы символа (байты
  /// продолжения `10xxxxxx` пропускаются), поэтому результат может быть
  /// короче [maxBytes]; `cut` — «начало буфера в результат не вошло» и от
  /// [truncated] не зависит. Чтение не меняет буфер. Тестовому двойнику
  /// допустимо кодировать буфер целиком (O(N)).
  ///
  /// Как использовать: `maxBytes < 1` — [ArgumentError].
  @override
  ({String text, bool cut}) outputTail(int maxBytes) {
    if (maxBytes < 1) {
      throw ArgumentError.value(maxBytes, 'maxBytes', 'must be >= 1');
    }
    final bytes = _bytes;
    if (bytes.length <= maxBytes) {
      return (text: utf8.decode(bytes, allowMalformed: true), cut: false);
    }
    var start = bytes.length - maxBytes;
    while (start < bytes.length && (bytes[start] & 0xC0) == 0x80) {
      start++;
    }
    return (
      text: utf8.decode(bytes.sublist(start), allowMalformed: true),
      cut: true,
    );
  }

  /// Чтение вывода с байтовой позиции [offset] (`stream-background-job-output`
  /// D4, spec `acp-terminal-client` «Чтение вывода terminal-процесса с
  /// позиции»).
  ///
  /// Почему: фейк обязан держать тот же контракт, что `IoTerminalProcessRunner`,
  /// иначе поток `_codelab/terminal/output` в тестах ядра клиента ведёт себя
  /// не так, как в проде.
  ///
  /// Для чего: `total` — полный объём вывода в байтах UTF-8, считается отдельно
  /// от буфера и не уменьшается при усечении `outputByteLimit`; `from` — [offset],
  /// если байт ещё в буфере, иначе начало буфера; оба выравниваются вперёд до
  /// границы символа; `text` — целые символы, не больше [maxBytes] байт.
  /// `to` — позиция конца прочитанного: `to == from + utf8.encode(text).length`
  /// и `to <= total`. Чтение не меняет буфер. Тестовому двойнику допустимо
  /// копировать буфер целиком (O(N)).
  ///
  /// Как использовать: `offset < 0` или `maxBytes < 1` — [ArgumentError].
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
    final bytes = _bytes;
    final bufferStart = _totalBytes - bytes.length;
    var index = offset <= bufferStart ? 0 : offset - bufferStart;
    if (index > bytes.length) {
      index = bytes.length;
    }
    // Байты продолжения `10xxxxxx` не начинают символ — пропускаем вперёд.
    while (index < bytes.length && (bytes[index] & 0xC0) == 0x80) {
      index++;
    }
    var end = index + maxBytes;
    if (end > bytes.length) {
      end = bytes.length;
    }
    // Конец не должен резать символ: откатываемся к его началу.
    while (end > index && end < bytes.length && (bytes[end] & 0xC0) == 0x80) {
      end--;
    }
    return (
      from: bufferStart + index,
      to: bufferStart + end,
      text: utf8.decode(bytes.sublist(index, end), allowMalformed: true),
      total: _totalBytes,
    );
  }

  /// Сигнал «вывод дописан или процесс вышел» без данных (`design.md` D3).
  ///
  /// Broadcast; после [exit] закрыт, поздний подписчик сразу получает `done`.
  @override
  Stream<void> get changes => _changes.stream;

  @override
  TerminalProcessState get state => _state;

  @override
  Future<TerminalProcessState> waitForExit() => _exitCompleter.future;

  @override
  Future<void> kill() async {
    killCallCount++;
    if (_state is TerminalProcessExited) {
      return;
    }
    exit(signal: 'SIGTERM');
  }

  /// Дописывает [text] в вывод (пайп stdout), усекая начало по
  /// [outputByteLimit] в байтах UTF-8 — тот же контракт «начало буфера», что у
  /// `IoTerminalProcessRunner`: граница обрезки выравнивается вперёд до
  /// границы символа.
  ///
  /// Для чего: удобный путь тестов с уже декодированным текстом; сырые байты
  /// с нормализацией — [appendBytes]. Идёт мимо потокового декодера stdout и
  /// не смешивается с [appendBytes] того же пайпа: незавершённая последовательность
  /// из [appendBytes] останется в декодере и не склеится с этим текстом. Шлёт один сигнал [changes] после
  /// обновления буфера.
  void appendOutput(String text) {
    _store(text);
    _signalChange();
  }

  /// Дописывает сырые байты с той же нормализацией UTF-8, что у
  /// `IoTerminalProcessRunner` (spec `acp-terminal-client` «Нормализация
  /// вывода terminal-процесса в UTF-8»): [pipe] — пайп, у каждого свой
  /// потоковый декодер `Utf8Decoder(allowMalformed: true)`.
  ///
  /// Почему: позиции порта — байты нормализованного вывода (D4 «Позиции —
  /// байты нормализованного вывода»), поэтому тест неверных или разрезанных
  /// байт должен идти через то же преобразование, что в проде.
  ///
  /// Как использовать: незавершённая последовательность ждёт следующего вызова
  /// с тем же [pipe] и в буфер не попадает; [exit] сбрасывает её как U+FFFD до
  /// последнего сигнала [changes]. Сигнал шлётся, только если вывод вырос.
  void appendBytes(
    List<int> bytes, {
    FakeOutputPipe pipe = FakeOutputPipe.stdout,
  }) {
    final grew = _decoders[pipe]!.add(bytes);
    if (grew) {
      _signalChange();
    }
  }

  /// Кладёт нормализованный текст в буфер и вытесняет начало по лимиту.
  void _store(String text) {
    final encoded = utf8.encode(text);
    if (encoded.isEmpty) {
      return;
    }
    _bytes.addAll(encoded);
    _totalBytes += encoded.length;
    final limit = outputByteLimit;
    if (limit == null || _bytes.length <= limit) {
      return;
    }
    var start = _bytes.length - limit;
    // Байты продолжения `10xxxxxx` не начинают символ: границу сдвигаем вперёд.
    while (start < _bytes.length && (_bytes[start] & 0xC0) == 0x80) {
      start++;
    }
    _bytes = _bytes.sublist(start);
    _truncated = true;
  }

  void _signalChange() {
    if (!_changes.isClosed) {
      _changes.add(null);
    }
  }

  /// Marks the process as exited, resolving [waitForExit] and any pending
  /// `terminal/wait_for_exit` call. A no-op if already exited.
  void exit({int? exitCode, String? signal}) {
    if (_state is TerminalProcessExited) {
      return;
    }
    // Незавершённые последовательности пайпов сбрасываются как U+FFFD до
    // статуса и последнего сигнала `changes`.
    for (final decoder in _decoders.values) {
      decoder.flush();
    }
    _state = TerminalProcessState.exited(exitCode: exitCode, signal: signal);
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(_state);
    }
    _signalChange();
    unawaited(_changes.close());
  }
}

/// Потоковый декодер одного пайпа фейка: байты → нормализованный текст.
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

  /// Передаёт [bytes] декодеру; `true`, если в буфер добавился текст.
  bool add(List<int> bytes) {
    _produced = false;
    if (!_closed) {
      _sink.add(bytes);
    }
    return _produced;
  }

  /// Сбрасывает незавершённую последовательность как U+FFFD; повторный
  /// вызов — no-op.
  void flush() {
    if (_closed) {
      return;
    }
    _closed = true;
    _sink.close();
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
