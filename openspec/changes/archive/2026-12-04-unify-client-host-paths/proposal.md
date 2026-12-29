## Why

Change `unify-host-paths` переводит пути на границе ACP агента. Агент на Windows-хосте начинает отправлять клиенту абсолютные пути в форме ОС: `ToolCallLocation.path` и `Diff.path` вида `C:\proj\src\a.dart`, `SessionInfo.cwd` вида `C:\proj`. Kit клиента (`codelab_client_core`) таких путей не понимает:
- `ToolRowFormatter._relative` (`lib/src/transcript/tool_row.dart`) ищет префикс `'$cwd/'`, поэтому строка инструмента в desktop и CLI показывает абсолютный путь `C:\proj\src\a.dart` вместо `src\a.dart`. Это видимый сегодня дефект отображения.
- `relativeToRoot` (`lib/src/files/project_files_rules.dart`) принимает только путь с `/` в начале. Его doc-комментарий прямо говорит: «Windows-пути kit не разбирает». Место вызова на Windows даёт `null`. Сейчас функцию в `apps/*` и `codelab_ui` никто не вызывает: её потребители — «Open file» из строки вызова и Following (итерация 5 активного change `add-file-tree-ignore-watch-follow`, D8 design.md change `add-file-preview-and-tree`), они ещё не реализованы. Поэтому правка `relativeToRoot` — подготовка к D8: без неё «Open file» и Following на Windows не дадут действия ни для одного места вызова.

Это бывший этап 3 change `unify-host-paths`. Пользователь выделил его в отдельный change (решение Q5 того change): у него своя граница (web-безопасный kit) и свой allowlist.

## What Changes

- `relativeToRoot` и `ToolRowFormatter` выбирают контекст `package:path` по стилю `cwd` сессии: корень диска или UNC → `p.windows`, иначе `p.posix`. `relative` вызывается только после `isWithin`; путь, который не внутри базы (относительный, с другого диска, путь ядра `/c/proj/…` при `cwd` `C:\proj`), строка инструмента показывает как есть, а `relativeToRoot` возвращает `null`, без исключения. Результат `relativeToRoot` остаётся POSIX-путём от корня с `/`.
- spec acp-client-kit: MODIFIED «Чтение папки проекта в границах рабочей папки» — правила `relativeToRoot` по стилю `cwd`, оговорка «без новых зависимостей, кроме `path`»; ADDED «Путь в детали строки инструмента по стилю cwd сессии».
- Kit получает прямую зависимость `path: ^1.9.0`. `path` web-безопасен и уже транзитивен через `codelab_client_acp`. Импорт `package:path/` разрешён только двум файлам, используются только явные контексты (spec workspace-architecture, MODIFIED «Автоматический сторож границ пакетов»: `kitAllowlist` += `path`, правило импорта).
- Desktop и CLI кода путей kit не меняют. Desktop получает тесты маппера строки ленты и подписи шага расхода с `cwd` Windows; для обоих — ручная приёмка отображения путей на Windows.
- Передано из этапа 2 `unify-host-paths` (его D6 «`skillsListEdit`: необязательный стиль»): desktop передаёт стиль хоста в `skillsListEdit`; мост `codelab_setup` экспортирует стиль хоста (тип `HostPaths` в основном бареле, `localHostPaths` в `io.dart`) или обёртку. Сейчас desktop вызывает функцию без стиля, и на Windows выдача согласия на `skills.extra_roots` вида `C:\skills` отклоняется как для относительного корня (fail-closed, функциональный пробел). Решение — D5, задачи — раздел 5.

## Не входит

- Всё, что относится к агенту: модуль `HostPaths`, ACP-сервер, `LocalExecutionEnv`, адаптеры `codelab_agent_io` — change `unify-host-paths`.
- Ручная приёмка того, что встроенный агент на Windows работает (сессия, `read`, `edit`, список сессий), — задача 4.6 change `unify-host-paths`.
- «Open file» и Following, их вызов `relativeToRoot` и приёмка — итерация 5 change `add-file-tree-ignore-watch-follow`.
- Перевод путей ядра `/c/proj/…` из `rawInput` в форму хоста. Модель временно видит пути ядра (решение Q3 `unify-host-paths`), сервер `rawInput` не переводит, а клиент не угадывает форму ядра. Пути хоста для модели — отдельный будущий change того же решения Q3.
- Containment `fs/*` и `terminal/*` клиента (`codelab_client_acp`, `fs_access.dart`): не меняется.
- Пути kit, которые по контракту POSIX и относительны (`normalizeRelativePath`, `IoProjectFiles`), строки, которые не являются путями ФС (slash-команды, id моделей), и `Diff.path` в инспекторе (показывается как есть).
- `codelab_client_acp` и `codelab_client_io`: зависимость `path` у них уже есть, и они не меняются.

## Зависимость и порядок

- **`unify-host-paths`.** Change идёт **после этапа 1** того change (его задачи 1–3). Только после него агент на Windows отправляет пути в форме хоста. Код этого change от того не зависит, и тесты kit идут на любой ОС. Но приёмка на Windows (задачи 3.1, 3.2) без этапа 1 бессмысленна.
- **`add-file-tree-ignore-watch-follow`.** Этот change СЛЕДУЕТ влить до итерации 5 того change (задачи 5.3–5.6): тогда «Open file» и Following сразу работают и на Windows. Блокировки нет ни в одну сторону. Если итерация 5 придёт раньше, она работает на POSIX, а на Windows действие «Open file» не предлагается до этого change: `relativeToRoot` даёт `null`, это не регресс. Приёмка «Open file» на Windows — в итерации 5 того change.

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `acp-client-kit` — MODIFIED «Чтение папки проекта в границах рабочей папки»; ADDED «Путь в детали строки инструмента по стилю cwd сессии».
- `workspace-architecture` — MODIFIED «Автоматический сторож границ пакетов»: `path` в allowlist `codelab_client_core`, `package:path/` в kit — только в `lib/src/files/project_files_rules.dart` и `lib/src/transcript/tool_row.dart`.

## Impact

- **Пакеты:**
  - `codelab_client_core` — зависимость `path`, `relativeToRoot`, `ToolRowFormatter`;
  - `codelab_architecture_tests` — `kitAllowlist`, правило в `rules.dart`;
  - `apps/codelab_desktop` — тесты (маппер строки ленты, подпись шага расхода) и передача стиля хоста в `skillsListEdit` (`SkillsSettingsCubit`, composition root; D5);
  - `codelab_setup` — реэкспорт `HostPaths` (основной барель) и `localHostPaths` (`io.dart`) (D5).
- **Направление зависимостей не меняется**, новых пакетов и рёбер между пакетами монорепо нет. Граф в `README.md` не меняется. Kit остаётся web-безопасным.
- **Публичный API:** сигнатуры `relativeToRoot` и `ToolRowFormatter.format` прежние. Мост `codelab_setup` расширяется реэкспортами `HostPaths` и `localHostPaths`; сигнатура `skillsListEdit` может стать строже (обязательный `hostPaths`, D5).
- **Пересечение дельт.**
  - Требование «Автоматический сторож границ пакетов» меняют и `unify-host-paths` (PKG-2 ядра), и `align-cross-cutting-specs`. Тот change, что архивируется позже, переносит свою дельту поверх текста уже архивированных (задача 4.3).
  - Требование acp-client-kit «Чтение папки проекта в границах рабочей папки» может изменить и `add-file-tree-ignore-watch-follow`: его открытый вопрос (design.md, Risks, Open Questions) — MODIFIED того же требования с членами порта `list(…, IgnoreStack)` и `watch`, решение до его задачи 3.3. Если он это сделает, тот change, что архивируется позже, переносит свою дельту поверх текста первого (задача 4.3). Иначе архивация второго откатит правку первого: члены порта или правила `relativeToRoot` и оговорку о `path`.
