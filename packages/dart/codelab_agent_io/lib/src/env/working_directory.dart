/// Проверка рабочего каталога хоста (design.md change `unify-host-paths`, D6
/// «Рабочий каталог хоста»; spec agent-binary «Рабочий каталог бинаря вне
/// модели путей», embedded-agent «Папка запуска встроенного агента вне модели
/// путей»).
///
/// Почему: каталог запуска приходит от ОС (`Directory.current`) или клиента, и
/// UNC-каталог либо каталог с недопустимым сегментом `LocalExecutionEnv` не
/// принимает (`ArgumentError` — ошибка программиста). Хост проверяет каталог
/// сам, до загрузки конфигурации, и отвечает пользователю одной строкой.
///
/// Для чего: тексты причин живут в одном месте, чтобы бинарь `codelab-agent`,
/// встроенный агент и ошибка `-32602` сервера ACP не разошлись. В текст путь
/// не попадает: строка уходит в stderr, баннер и журнал (D10).
///
/// Как использовать: `workingDirectoryProblem(dir, hostPaths)` — `null`, если
/// каталог переводится в путь ядра, иначе строка причины для stderr или
/// `EmbeddedAgentConfigException`.
library;

import 'package:codelab_agent_core/codelab_agent_core.dart';

/// Причина, по которой [directory] нельзя взять рабочим каталогом, или `null`.
String? workingDirectoryProblem(String directory, HostPaths hostPaths) {
  return switch (hostPaths.toCore(directory)) {
    Ok() => null,
    Err(:final error) =>
      'the working directory is not supported: '
          '${hostPathRejectionText(error.reason)}',
  };
}
