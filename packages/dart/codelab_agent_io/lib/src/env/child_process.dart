import 'dart:async';
import 'dart:io' as io;

import 'host_variables.dart';

/// Переменные, которые команда получает всегда: она не должна ждать ввода.
const _fixedVariables = {
  'TERM': 'dumb',
  'PAGER': 'cat',
  'GIT_PAGER': 'cat',
  'GIT_TERMINAL_PROMPT': '0',
};

/// Окружение дочернего процесса агента: allowlist хоста, фиксированные
/// переменные и явные [extra] (`agent-core-architecture` §4.5; ENV-6).
///
/// Почему общая функция: `LocalExecutionEnv` (команды `exec`) и
/// `startHostProcess` (запуск по форме `terminal/create`) обязаны строить
/// окружение одинаково, а копия правила разошлась бы при первой правке
/// (design.md change `show-embedded-exec-output`, D4).
///
/// Как использовать: передать окружение хоста и переменные запроса; результат
/// — единственное окружение процесса (`includeParentEnvironment: false`).
Map<String, String> childEnvironment(
  Map<String, String> hostEnvironment,
  Map<String, String> extra,
) => {
  for (final name in hostEnvironmentAllowlist) name: ?hostEnvironment[name],
  ..._fixedVariables,
  ...extra,
};

/// Запускает [executable] с [args] в каталоге ОС [dir] без наследования
/// окружения процесса и с закрытым `stdin`.
///
/// Почему общая функция: закрытый `stdin` (команда не ждёт ввода) и запрет
/// наследования окружения — части ENV-6, общие для `exec` и запуска D4.
/// Исключение `ProcessException` пробрасывается: каждый вызывающий переводит
/// его в свою форму ошибки.
Future<io.Process> startChildProcess(
  String executable,
  List<String> args, {
  required String dir,
  required Map<String, String> environment,
}) async {
  final process = await io.Process.start(
    executable,
    args,
    workingDirectory: dir,
    environment: environment,
    includeParentEnvironment: false,
  );
  unawaited(process.stdin.close().catchError((Object _) {}));
  return process;
}
