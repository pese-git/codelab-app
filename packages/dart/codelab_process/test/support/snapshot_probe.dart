// Запускается тестом как отдельный процесс: печатает статус снимка собственного
// процесса, чтобы тест мог подложить `ps` в `PATH` этого процесса
// (design.md change `add-client-process-tree-termination`, D4, D11).
// ignore_for_file: avoid_print

import 'dart:io';

import 'package:codelab_process/codelab_process.dart';

Future<void> main() async {
  // Корень — отдельный живой процесс: снимок принимает handle, а не pid.
  final root = await Process.start('/bin/sleep', ['30']);
  try {
    final snapshot = await const ProcessTree().snapshot(root);
    print('status=${snapshot.status.name}');
  } finally {
    root.kill(ProcessSignal.sigkill);
  }
}
