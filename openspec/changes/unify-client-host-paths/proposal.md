## Why

Change `unify-host-paths` переводит пути на границе ACP агента. Агент на Windows-хосте начинает отправлять клиенту абсолютные пути в форме ОС: `ToolCallLocation.path` и `Diff.path` вида `C:\proj\src\a.dart`, `SessionInfo.cwd` вида `C:\proj`. Kit клиента (`codelab_client_core`) таких путей не понимает:
- `relativeToRoot` (`lib/src/files/project_files_rules.dart`) принимает только путь с `/` в начале. Его doc-комментарий прямо говорит: «Windows-пути kit не разбирает». Место вызова на Windows даёт `null`, и переход к файлу в дереве проекта не работает.
- `ToolRowFormatter._relative` (`lib/src/transcript/tool_row.dart`) ищет префикс `'$cwd/'`, поэтому строка инструмента показывает абсолютный путь `C:\proj\src\a.dart` вместо `src\a.dart`.

Это бывший этап 3 change `unify-host-paths`. Пользователь выделил его в отдельный change (решение Q5 того change): у него своя граница (web-безопасный kit) и свой allowlist.

## What Changes

- `relativeToRoot` и `ToolRowFormatter` выбирают контекст `package:path` по стилю `cwd` сессии: корень диска или UNC → `p.windows`, иначе `p.posix` (spec acp-client-kit, ADDED «Стиль путей места вызова по cwd сессии», «Результат relativeToRoot»). Результат `relativeToRoot` остаётся POSIX-путём от корня с `/`.
- Kit получает прямую зависимость `path: ^1.9.0`. `path` web-безопасен и уже транзитивен через `codelab_client_acp`. Импорт `package:path/` разрешён только двум файлам, используются только явные контексты (spec workspace-architecture, MODIFIED «Автоматический сторож границ пакетов»: `kitAllowlist` += `path`, правило импорта).
- Desktop и CLI кода не меняют. Для них — ручная приёмка отображения путей на Windows.

## Не входит

- Всё, что относится к агенту: модуль `HostPaths`, ACP-сервер, `LocalExecutionEnv`, адаптеры `codelab_agent_io` — change `unify-host-paths`.
- Ручная приёмка того, что встроенный агент на Windows работает (сессия, `read`, `edit`, список сессий), — задача 4.6 change `unify-host-paths`.
- Пути kit, которые по контракту POSIX и относительны (`normalizeRelativePath`, `IoProjectFiles`), и строки, которые не являются путями ФС (slash-команды, id моделей).
- `codelab_client_acp` (`fs_access.dart` уже использует `package:path`) и `codelab_client_io`: зависимость `path` у них уже есть, и они не меняются.

## Зависимость

Change идёт **после этапа 1 change `unify-host-paths`** (задачи 1–3 того change). Только после него агент на Windows отправляет пути в форме хоста. Код этого change от того не зависит, и тесты kit идут на любой ОС. Но приёмка на Windows (задачи 2.1, 2.2) без этапа 1 бессмысленна.

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `acp-client-kit` — ADDED «Стиль путей места вызова по cwd сессии», «Результат relativeToRoot».
- `workspace-architecture` — MODIFIED «Автоматический сторож границ пакетов»: `path` в allowlist `codelab_client_core`, `package:path/` в kit — только в `project_files_rules.dart` и `tool_row.dart`.

## Impact

- **Пакеты:**
  - `codelab_client_core` — зависимость `path`, `relativeToRoot`, `ToolRowFormatter`;
  - `codelab_architecture_tests` — `kitAllowlist`, правило в `rules.dart`.
- **Направление зависимостей не меняется**, новых пакетов и рёбер между пакетами монорепо нет. Граф в `README.md` не меняется. Kit остаётся web-безопасным.
- **Публичный API** не меняется: сигнатуры `relativeToRoot` и `ToolRowFormatter.format` прежние.
- **Пересечение дельт.** Требование «Автоматический сторож границ пакетов» меняют и `unify-host-paths` (PKG-2 ядра), и `align-cross-cutting-specs`. Тот change, что архивируется позже, переносит свою дельту поверх текста уже архивированных (задача 3.3).
