/// Стиль путей хоста этого процесса (design.md change `unify-host-paths`, D7
/// «Один стиль на хост»).
///
/// Почему: ядро ОС не угадывает (PKG-6), вариант `HostPaths` выбирает хост.
/// Раньше каждый адаптер сам спрашивал `Platform.isWindows`, и сервер ACP мог
/// получить стиль, отличный от стиля окружения: сервер передал бы ядру
/// `/c/proj`, а окружение отдало бы его `dart:io` как `\c\proj`.
///
/// Для чего: единственное место, где `dart:io` выбирает стиль. Хост (бинарь
/// агента, открыватели `codelab_embedded`) читает значение один раз и явно
/// передаёт тот же экземпляр серверу ACP, базовому окружению, фабрике окружений
/// сессий и источнику конфигурации.
///
/// Как использовать: `final hostPaths = localHostPaths;` в composition root, а
/// не вызовом в глубине адаптеров. Тесты ветки Windows передают
/// `HostPaths.windows` параметром.
library;

import 'dart:io' as io;

import 'package:codelab_agent_core/codelab_agent_core.dart' show HostPaths;

/// `HostPaths.windows` на Windows, иначе `HostPaths.posix`.
final HostPaths localHostPaths = io.Platform.isWindows
    ? HostPaths.windows
    : HostPaths.posix;
