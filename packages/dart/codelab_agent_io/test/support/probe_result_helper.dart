// Дочерний процесс для `test/env/process_probe_test.dart`: запускает
// `LocalProcessProbe` ОТДЕЛЬНЫМ процессом и печатает ответ `terminateTree`
// (design.md change `add-background-jobs`, D13.1, D13.9, мера 2: ответ
// `TreeTermination.protectedTarget` для агента и его предков, `attempted` для
// остальных). Отдельно от `probe_helper.dart`: тот печатает только факт
// завершения.
//
// Режимы (argv): `terminate-result <pid>` — `terminateTree(pid)`, затем строка
// `result=<ответ>` (или `error=<тип исключения>`); `terminate-self-result` —
// то же для собственного pid. Последней строкой всегда `done`: если процесс
// дожил до неё, он не получил сигнала.
import 'dart:io';

import 'package:codelab_agent_io/codelab_agent_io.dart';

Future<void> main(List<String> args) async {
  final probe = LocalProbeRunner();
  final target = switch (args.first) {
    'terminate-result' => int.parse(args[1]),
    'terminate-self-result' => pid,
    _ => throw ArgumentError('unknown mode ${args.first}'),
  };
  await probe.run(target);
  stdout.writeln('done');
}

/// Обёртка над пробой: ответ печатается строкой, исключение — типом.
final class LocalProbeRunner {
  final _probe = LocalProcessProbe();

  Future<void> run(int target) async {
    try {
      // Присвоение `Future<void>` значению `Future<Object?>` даёт ответ как
      // значение, каким бы ни был тип результата порта.
      final Future<Object?> pending = _probe.terminateTree(target);
      stdout.writeln('result=${await pending}');
    } on Object catch (error) {
      stdout.writeln('error=${error.runtimeType}');
    }
  }
}
