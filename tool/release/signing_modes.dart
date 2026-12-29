/// Независимые режимы подписи Windows и macOS в джобе `verify` (D19а, D20).
///
/// Флаг предварительного выпуска на GitHub не отражает границу major 1.
/// После проверки тега через `release_check.dart` запустить
/// `dart tool/release/signing_modes.dart >> "$GITHUB_OUTPUT"`.
/// Событие и тег передаёт GitHub, настройки подписи — шаг workflow.
/// При ошибке stdout пуст, код выхода 1. Аннотации идут в stderr.
library;

import 'dart:io';

/// Выбор режима предшествует проверке доступности провайдера и ключей.
/// Отсутствие ключей не должно разрешать выпуск без подписи.
void main() {
  final env = Platform.environment;
  final event = env['GITHUB_EVENT_NAME'];
  if (event == 'workflow_dispatch') {
    stdout.writeln('windows_signing_mode=dry-run\nmacos_signing_mode=dry-run');
    return;
  }

  // Формат тега соответствует release_version.dart. Суффикс не влияет
  // на выбор режима, даже для первого кандидата 1.0.0-rc.1.
  final tag = RegExp(
    r'^v(\d+)\.\d+\.\d+(-[0-9A-Za-z.-]+)?$',
  ).firstMatch(env['GITHUB_REF_NAME'] ?? '');
  if (event != 'push' || tag == null) {
    stderr.writeln('::error::Ожидался тег выпуска или ручной запуск');
    exitCode = 1;
    return;
  }

  // Проверяем обе настройки до записи первого выхода в GITHUB_OUTPUT.
  const variables = ['WINDOWS_SIGNING_MODE', 'MACOS_SIGNING_MODE'];
  for (final name in variables) {
    if (!const {'', 'signed', 'unsigned'}.contains(env[name] ?? '')) {
      stderr.writeln('::error::Неверное значение $name');
      exitCode = 1;
      return;
    }
  }

  for (final name in variables) {
    final unsigned = env[name] == 'unsigned';
    if (unsigned && tag[1] != '0') {
      stderr.writeln(
        '::warning::Начиная с 1.0 подпись обязательна, '
        '$name=unsigned игнорируется',
      );
    }
    final mode = unsigned && tag[1] == '0' ? 'unsigned' : 'signed';
    stdout.writeln('${name.toLowerCase()}=$mode');
  }
}
