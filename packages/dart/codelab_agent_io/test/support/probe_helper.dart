// Дочерний процесс для `test/env/process_probe_test.dart`: запускает
// `LocalProcessProbe` ОТДЕЛЬНЫМ процессом, чтобы тест мог проверить, что проба
// не шлёт сигналов своему процессу и его предкам (design.md change
// `add-background-jobs`, D13.9, мера 2) и не запускает `ps`/`kill` из `PATH`
// (мера 3), не рискуя процессом самого раннера тестов.
//
// Режимы (argv): `terminate <pid>` — `terminateTree(pid)`; `terminate-self` —
// `terminateTree` собственного pid; `probe-all <pid>` — `isAlive`,
// `startTime`, `terminateTree` указанного pid. После каждого режима печатает
// строку `done` (если процесс дожил до неё: иначе он сам получил сигнал).
import 'dart:io';

import 'package:codelab_agent_io/codelab_agent_io.dart';

Future<void> main(List<String> args) async {
  final probe = LocalProcessProbe();
  switch (args.first) {
    case 'terminate':
      await _safely(() => probe.terminateTree(int.parse(args[1])));
    case 'terminate-self':
      await _safely(() => probe.terminateTree(pid));
    case 'probe-all':
      final target = int.parse(args[1]);
      stdout.writeln('alive-before=${await probe.isAlive(target)}');
      stdout.writeln('start=${await probe.startTime(target)}');
      await _safely(() => probe.terminateTree(target));
  }
  stdout.writeln('done');
}

Future<void> _safely(Future<void> Function() body) async {
  try {
    await body();
  } on Object catch (error) {
    stdout.writeln('error=${error.runtimeType}');
  }
}
