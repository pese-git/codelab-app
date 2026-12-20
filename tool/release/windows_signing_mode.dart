/// Определяет единый режим упаковки Windows в джобе `verify` (D20).
///
/// Флаг предварительного выпуска на GitHub не отражает границу major 1.
/// После проверки тега через `release_check.dart` запустить
/// `dart tool/release/windows_signing_mode.dart >> "$GITHUB_OUTPUT"`.
/// Событие и тег передаёт GitHub, настройку WINDOWS_SIGNING_MODE — шаг
/// workflow. При ошибке stdout пуст, код выхода 1. Аннотации идут в stderr.
library;

import 'dart:io';

/// Выбирает режим до обращения к учётным данным, отдельно от проверки
/// доступности провайдера подписи в следующем шаге `verify`.
void main() {
  final env = Platform.environment;
  final event = env['GITHUB_EVENT_NAME'];
  if (event == 'workflow_dispatch') {
    stdout.writeln('windows_signing_mode=dry-run');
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

  final mode = env['WINDOWS_SIGNING_MODE'] ?? '';
  if (!const {'', 'signed', 'unsigned'}.contains(mode)) {
    stderr.writeln('::error::Неверное значение WINDOWS_SIGNING_MODE');
    exitCode = 1;
    return;
  }

  if (mode == 'unsigned') {
    if (tag[1] == '0') {
      stdout.writeln('windows_signing_mode=unsigned');
      return;
    }
    stderr.writeln(
      '::warning::Начиная с 1.0 подпись Windows обязательна, '
      'WINDOWS_SIGNING_MODE=unsigned игнорируется',
    );
  }
  stdout.writeln('windows_signing_mode=signed');
}
