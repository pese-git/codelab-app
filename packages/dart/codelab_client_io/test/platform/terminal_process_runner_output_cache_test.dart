// Кеш декодированного `output` IoTerminalProcessRunner (ревью change
// `show-terminal-output-in-tool-call`, MEDIUM): ядро клиента читает `output`
// на каждое окно публикации (D5), и без кеша каждое чтение — O(N) по буферу.
//
// Красный: повторный `output` без нового вывода возвращает не тот же объект
// строки (`utf8.decode` на каждый вызов). Тесты корректности (новый вывод,
// обрезка, разрезанный UTF-8) — стражи: они зелёные до исправления и не дают
// кешу устареть. Порции разделяет именованный канал (`mkfifo`): процесс ждёт
// сигнала теста, поэтому порядок задан, без `Future.delayed`.
@TestOn('!windows')
library;

import 'dart:io';

import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_io/codelab_client_io.dart';
import 'package:test/test.dart';

const _timeout = Duration(seconds: 10);

/// Ждёт, пока [condition] станет истинным; проверка до подписки не теряет
/// сигналов: события приходят только на `await`.
Future<void> _until(
  TerminalProcessHandle handle,
  bool Function() condition,
) async {
  if (condition()) {
    return;
  }
  await handle.changes.firstWhere((_) => condition()).timeout(_timeout);
}

void main() {
  late Directory dir;
  late String fifo;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('terminal_cache_');
    fifo = '${dir.path}/go';
    final result = await Process.run('mkfifo', [fifo]);
    expect(result.exitCode, 0);
  });

  tearDown(() => dir.delete(recursive: true));

  /// Процесс печатает [first], ждёт записи в канал и печатает [second].
  Future<TerminalProcessHandle> start(
    String first,
    String second, {
    int? limit,
  }) => const IoTerminalProcessRunner().start(
    command: 'sh',
    args: ['-c', "$first; read _ < '$fifo'; $second"],
    env: const {},
    cwd: '.',
    outputByteLimit: limit,
  );

  Future<void> release() => File(fifo).writeAsString('go\n');

  test(
    'repeated reads without new output return the identical string',
    () async {
      final handle = await start("printf 'one\\n'", "printf 'two\\n'");
      await _until(handle, () => handle.output.isNotEmpty);

      expect(identical(handle.output, handle.output), isTrue);

      await release();
      await handle.waitForExit().timeout(_timeout);
      expect(identical(handle.output, handle.output), isTrue);
    },
  );

  test('new output invalidates the cache: a new string with the full '
      'text', () async {
    final handle = await start("printf 'one\\n'", "printf 'two\\n'");
    await _until(handle, () => handle.output == 'one\n');
    final before = handle.output;

    await release();
    await handle.waitForExit().timeout(_timeout);

    expect(handle.output, 'one\ntwo\n');
    expect(handle.output, isNot(same(before)));
  });

  test('outputByteLimit trimming invalidates the cache and keeps the '
      'tail', () async {
    final handle = await start(
      "printf 'aaaa\\n'",
      "printf 'bbbb\\n'",
      limit: 6,
    );
    await _until(handle, () => handle.output == 'aaaa\n');
    expect(identical(handle.output, handle.output), isTrue);

    await release();
    await handle.waitForExit().timeout(_timeout);

    // Всего 10 байт, остаётся хвост в 6.
    expect(handle.output, '\nbbbb\n');
    expect(handle.truncated, isTrue);
    expect(identical(handle.output, handle.output), isTrue);
  });

  test('a UTF-8 character split between chunks is decoded once complete, '
      'not served from the cache', () async {
    // «д» = D0 B4: первый байт приходит в stdout отдельной порцией. Задача
    // 2.10e (spec `acp-terminal-client` «Нормализация…»): половина символа в
    // буфер не попадает, поэтому промежуточный вывод — только `x` из stderr
    // (прежнее ожидание «�» противоречит нормализации при записи).
    final handle = await start(
      "printf '\\320'; printf x >&2",
      "printf '\\264'",
    );
    await _until(handle, () => handle.output.isNotEmpty);
    expect(handle.output, 'x');

    await release();
    await handle.waitForExit().timeout(_timeout);

    expect(handle.output, 'xд');
  });
}
