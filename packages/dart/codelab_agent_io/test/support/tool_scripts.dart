import 'dart:io';

/// Записывает исполняемый скрипт `/bin/sh` в [dir] и возвращает его путь.
///
/// Почему: тесты пробы и дерева процессов подменяют `ps` и `kill` по пути
/// (design.md change `add-background-jobs`, D13.9, меры 3, 7, 9): скрипт
/// должен быть настоящим исполняемым файлом, а не функцией.
///
/// Как использовать: [body] — тело скрипта без строки `#!`; вызывающий сам
/// создаёт и удаляет [dir] (`Directory.systemTemp.createTempSync`).
String writeScript(Directory dir, String name, String body) {
  final file = File('${dir.path}/$name')
    ..writeAsStringSync('#!/bin/sh\n$body\n');
  final chmod = Process.runSync('chmod', ['+x', file.path]);
  if (chmod.exitCode != 0) {
    throw StateError('chmod failed: ${chmod.stderr}');
  }
  return file.path;
}

/// Жив ли процесс [pid] (`kill -0`; зомби в таблице не считается живым
/// только после того, как родитель его подобрал).
bool isProcessAlive(int pid) =>
    Process.runSync('kill', ['-0', '$pid']).exitCode == 0;

/// Ждёт, пока процесс [pid] исчезнет, не дольше [within]: завершение ядро ОС
/// обрабатывает асинхронно (зомби до `wait` родителя), поэтому «не жив»
/// проверяется коротким опросом, а не паузой.
Future<bool> waitUntilGone(
  int pid, {
  Duration within = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(within);
  while (isProcessAlive(pid) && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return !isProcessAlive(pid);
}
