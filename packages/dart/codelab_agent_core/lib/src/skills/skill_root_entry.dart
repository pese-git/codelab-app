/// Признаки элемента `skills.extra_roots` как он записан в конфиге (design.md
/// change `add-agent-skills`, D3, Q41; `add-app-skills-page`, D5; change
/// `unify-host-paths`, D6 «Вид корня навыков»).
///
/// Почему в ядре: загрузчик навыков (`codelab_agent_io`) и мост настроек
/// (`codelab_setup`, web-безопасный) решают по одному признаку, читать ли
/// относительный корень у недоверенного проекта; два экземпляра правила
/// разошлись бы тихо (`AGENTS.md` §14). Функции чистые, без `dart:io`
/// (PKG-1).
///
/// Почему стиль приходит от вызывающего: что такое абсолютный путь, зависит от
/// ОС хоста (`C:\x` на POSIX — относительный элемент, `\\server\s` на Windows —
/// абсолютный, но непредставимый), а ядро ОС не угадывает (PKG-6). Прежняя
/// регулярка принимала любой стиль на любом хосте и расходилась с
/// `HostPaths.toCore`, который решает остальное. Мост `codelab_setup`
/// web-безопасен и `localHostPaths` не видит, поэтому стиль ему передаёт
/// вызывающий (io-часть — `localHostPaths`, клиент — свой).
///
/// Как использовать: передавать строку элемента как записана и [HostPaths]
/// своего хоста; раскрытие `~` и путь от `cwd` делает хост.
library;

import '../env/host_paths.dart';
import '../util/result.dart';

/// Элемент — абсолютный путь по стилю [hostPaths]: `toCore` его принимает либо
/// отклоняет по любой причине, кроме `notAbsolute` и `empty`.
///
/// Непредставимый абсолютный (UNC, `\work`, `C:demo` на Windows) остаётся
/// абсолютным: хост отказывает ему явно (fail-closed), а не склеивает с `cwd`
/// как относительный.
bool isAbsoluteSkillRoot(String raw, HostPaths hostPaths) =>
    switch (hostPaths.toCore(raw)) {
      Ok() => true,
      Err(:final error) =>
        error.reason != HostPathRejection.notAbsolute &&
            error.reason != HostPathRejection.empty,
    };

/// Элемент — `~` или `~/…` (домашний каталог пользователя).
bool isHomeSkillRoot(String raw) => raw == '~' || raw.startsWith('~/');

/// Элемент — относительный путь от `cwd` сессии: не абсолютный по стилю
/// [hostPaths], не `~…` и не `<scheme>://…`. Остальное — путь хоста либо не
/// корень.
bool isRelativeSkillRoot(String raw, HostPaths hostPaths) =>
    !isAbsoluteSkillRoot(raw, hostPaths) &&
    !raw.startsWith('~') &&
    !raw.contains('://');
