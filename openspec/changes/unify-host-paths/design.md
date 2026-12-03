## Context

Ядро агента работает только с POSIX-путями (`agent-core-architecture` §4.4; D3 change `add-agent-core-loop-and-tools`). На Windows `LocalExecutionEnv` переводит путь хоста в путь ядра и обратно (`C:\proj\a.txt` ↔ `/c/proj/a.txt`) функциями `toCorePath`/`toHostPath`. Инвариант держится ради containment: `BoundedEnv`, `normalizePath`, `isInside` сравнивают строки по сегментам `/`. Такое сравнение детерминировано и тестируется на любой ОС — это приоритет 1 (`AGENTS.md` §2).

Пробел в другом: не определено, **где** путь хоста становится путём ядра. Поэтому каждый вход решал это сам:

| Вход | Где сейчас | Что не так |
|---|---|---|
| `cwd` `session/new`/`load`/`list` | `agent_server.dart` `_isAbsolute` (регулярка, `f24481a9`) | проверяет, но не переводит: в ядро уходит `C:\proj` |
| пути методов `ExecutionEnv` | `LocalExecutionEnv._host`, ветка `_hostAbsolute` (`ebe11690`) | env принимает две формы — следствие строки выше |
| `$CODELAB_HOME`, `HOME` | `ProjectFilesLoader._corePathOrNull` (`f7630a3f`) | перевод по месту |
| `trusted_projects`, корень проекта | `ConfigLoader._withCanonicalTrust`, `_canonical` | остаются в форме хоста (по чтению кода) |
| пути PERM-11, корни навыков, `cwd` MCP | `agent_config_paths.dart`, `skill_roots.dart`, `stdio_process_transport.dart` | переводят `toCorePath`/`toHostPath` — правильно, но каждый сам |
| исходящие пути ACP | `event_projection.dart`, `acp_client_env.dart` | уходят в форме ядра `/c/…` |
| `CODELAB_CONFIG`, `--config`, `codelabHome` писателя, цель ссылки конфига | `isAbsoluteConfigPath` (своя регулярка, без UNC; принимает `C:\…` на любой ОС) | третье определение «абсолютного» |
| доверие и корень проекта внутри ядра | `codelab_agent_core/lib/src/config/key_path.dart`: `isAbsolutePath` (`/…`, `\…` и любое `X:` — в том числе `C:demo`), `pathComponents` (режет по `/` и `\`), `samePath`; вызовы — `resolve.dart` (`_trustedProjectsPaths`, сравнение с `projectRoot`), `core_config.dart` (`forSessionCwd`), `agent_runtime.dart` (выбор снимка папки, доверие, ключи логов) | четвёртое определение «абсолютного», и оно — в ядре: строка хоста `\work` или `C:work` проходит как абсолютная, а на POSIX `/x/a\b` совпадает с `/x/a/b` |
| корень дисков при подъёме к репозиторию | `skill_roots.dart` `projectLevels`: `topWindows = RegExp(r'^/[A-Za-z]$')` | знание формы ядра для Windows вне `HostPaths` |
| вид элемента `skills.extra_roots` (абсолютный, `~`, относительный) | `codelab_agent_core/lib/src/skills/skill_root_entry.dart`: `isAbsoluteSkillRoot = raw.startsWith('/') \|\| RegExp(r'^[A-Za-z]:[\\/]')`, от него `isRelativeSkillRoot`; вызовы — `skill_roots.dart` (`hostSkillRoot`, план корней), `agent_config_paths.dart` (`sessionSkillRootsFor`), `codelab_setup` `skills_list_edit.dart` | пятое определение «абсолютного», и снова в ядре: на Windows `\\server\share\skills` считается **относительным** и приклеивается к `cwd` сессии, а не отклоняется; на POSIX `C:\skills` считается абсолютным; решение — D6, «Вид корня навыков» |
| доверие и канонизация папки пользователя | `codelab_agent_io/lib/src/project/project_trust.dart` (`projectTrustAt`), `project_extensions.dart` (`loadProjectExtensions`), `codelab_setup/lib/src/io/agent_definition_rows_at.dart` | `LocalExecutionEnv(cwd: <папка пользователя>)` без проверки (UNC — `ArgumentError`), `realpath` вызывается с путём хоста; решение — D6, «Папка пользователя в адаптерах» |
| ссылки проектных слоёв конфига | `config_link_containment.dart`: `_separators`, `_isAbsolute`, `replaceAll(r'\', '/')`, разбор UNC в `resolveConfigLinks` | работает только с путями хоста (сравнение «цель внутри `<cwd>/.codelab`»), в форму ядра не переводит; решение — D6, «Пути хоста, которые остаются вне `HostPaths`» |

Что проверено в `path-1.9.1` (кэш pub; `pubspec.lock` — 1.9.1, ограничение в workspace — `^1.9.0`):
- в `lib/` нет `dart:io`; текущий каталог берётся через `Uri.base`;
- готовые контексты `p.posix`, `p.windows`, `p.url`; у `Context` есть `isAbsolute`, `isRootRelative`, `rootPrefix`, `split`, `normalize`, `canonicalize`, `isWithin`, `equals`;
- `p.windows.rootLength`: `/…` и `\…` (кроме `\\`) — 1, то есть `isAbsolute` **и** `isRootRelative`; `\\server\share\…` — длина корня до второго `\` после сервера; `C:\`/`C:/` — 3; `C:demo` — 0;
- `\\?\C:\x` для `p.windows` — UNC с «сервером» `?`: отдельной обработки префиксов `\\?\` и `\\.\` нет;
- `//server/share` для `p.windows` — путь от корня (первый символ `/` даёт длину корня 1), хотя Win32 считает его UNC. Поэтому префиксы `\\`, `//`, `\\?\`, `\\.\` (и смешанные `\/`) `HostPaths` проверяет сам до вызова `p.windows`, а `p.windows` использует для разбора диска, сегментов и нормализации;
- `p.windows.canonicalizePart` — `toLowerCase`, `codeUnitsEqual` считает `/` и `\` равными, `isWithin` сравнивает по сегментам без учёта регистра.

Проверено запуском (`path` 1.9.1, скрипт вне репозитория): `p.windows` считает `\??\C:\x`, `\/?/C:/x` и `//?/C:/x` путями от корня (длина корня 1), `\\?` и `\\.\C:\x` — UNC, а `Ä:\x` — относительным путём (буква диска — только ASCII).

Чего `path` не делает: не ходит на диск (symlink, junction, `realpath` остаются за `LocalExecutionEnv`), не определяет форму строк ядра, не знает зарезервированных имён Windows, 8.3 и альтернативных потоков. Зарезервированные имена и альтернативные потоки поэтому отклоняет сам `HostPaths` (D3, «Недопустимый сегмент»).

Обозначения: в code span `\` записан как есть, без экранирования (`\\?\C:\x` — четыре символа префикса `\`, `\`, `?`, `\`); `<NUL>` — символ U+0000.

## Goals / Non-Goals

**Goals:**
- Путь хоста становится путём ядра в одном модуле, правила которого заданы одной таблицей.
- В ядро, журналы, фабрики окружения и методы `ExecutionEnv` попадают только пути ядра.
- Клиент получает пути в форме своей ОС: ACP требует абсолютные пути, и `C:\…` — абсолютный путь на Windows.
- Containment не ослабевает: всё, что не переводится однозначно, отклоняется до обращения к диску — в обе стороны: путь хоста, который `toCore` не переводит, и путь ядра, сегмент которого Win32 понял бы иначе, чем ядро (`\` внутри сегмента, `:`, завершающая точка, зарезервированное имя; D3). Ошибка `realpath` существующего пути — отказ, а не лексическая проверка (D6, «Ошибка `realpath`»).
- Правила тестируются на Linux, а на Windows проходит сквозной тест.

**Non-Goals:** см. «Не входит» в `proposal.md`.

## Decisions

### D1. Модуль границы — `HostPaths` в `codelab_agent_core`

```dart
// packages/dart/codelab_agent_core/lib/src/env/host_paths.dart
enum HostPathRejection {
  empty, nul, notAbsolute, driveRelative, rootRelative, unc, device, invalidSegment,
}

final class HostPathError {
  const HostPathError(this.reason, this.path);
  final HostPathRejection reason;
  final String path;
}

final class HostPaths {
  static const posix = HostPaths._(windows: false);
  static const windows = HostPaths._(windows: true);
  final bool isWindows;

  /// Строгий перевод пути хоста в путь ядра (таблица D3).
  Result<String, HostPathError> toCore(String hostPath);

  /// Перевод результата ОС (`resolveSymbolicLinks`) в путь ядра (D3,
  /// «Результат realpath»); для ввода клиента и конфигурации не используется.
  Result<String, HostPathError> toCoreResolved(String osPath);

  /// Путь ядра → путь хоста; `null` — путь на этом хосте непредставим.
  String? toHost(String corePath);
}
```

Почему в ядре:
- модуль нужен `codelab_agent_acp` (без `dart:io`, allowlist закрыт) и `codelab_agent_io`;
- общий пакет у них один — ядро;
- модуль — чистые функции без IO, поэтому PKG-1 он не нарушает.

Инвариант «ядро работает только с путями ядра» сохраняется. Цикл, инструменты, `BoundedEnv` и журналы `HostPaths` не вызывают. Его вызывают только границы: ACP-сервер, адаптеры `codelab_agent_io`, `codelab_setup` и хосты.

Как вариант выбирается: явно, хостом. Ядро ОС не угадывает (`platform-integration.md` §48: «адаптеры принимают платформу швом теста, а не читают её скрыто»). PKG-6 здесь ни при чём: он про внедрение HTTP-клиента, часов и генератора id.

Два `const`-варианта вместо интерфейса с реализациями: поведение различается только таблицей, а интерфейс и `…Impl` здесь — церемония (`AGENTS.md` §13).

Альтернативы:
- **Модуль в `codelab_agent_io`, функция-порт в `AcpServerConfig`.** PKG-2 не меняется. Но тип порта всё равно пришлось бы объявить в ядре или в `codelab_agent_acp`, правила разошлись бы по двум пакетам, а тесты сервера зависели бы от IO-пакета. Отклонено.
- **Модуль в `codelab_agent_acp`.** `codelab_agent_io` от него не зависит и не должен. Отклонено.
- **Отдельный пакет `codelab_agent_paths`.** Один файл не оправдывает пакет, правило сторожа и строку allowlist у каждого потребителя (§13). Отклонено.
- **Ничего не менять, только латки.** Это шестое определение «абсолютного» и бесконечная охота за местами (таблица Context). Перевод `cwd` при входе в ядро и обратный перевод исходящих путей латкой по месту не делаются: нужен один владелец правила. Отклонено.

### D2. `package:path`: где и как

- **`codelab_agent_core`** — прямая зависимость `path: ^1.9.0`. PKG-2 становится `{http, meta, collection, async, crypto, path}`; правятся `coreAllowlist` в `pubspec_allowlist_test.dart`, PKG-2 в `codelab_agent_core/AGENTS.md`, §1.2 (allowlist в `pubspec.yaml`) и §1.5 (инвариант PKG-2) в `docs/architecture/proposals/agent-core/01-layers-and-packages.md` и spec workspace-architecture. Тест `reports a dependency outside the allowlist` в `pubspec_allowlist_test.dart` сейчас берёт `path` примером лишней зависимости ядра; после правки allowlist он стал бы красным по ложной причине, поэтому пример меняется на пакет вне allowlist (`yaml`, его ядру запрещает и CFG-5). `path` уже в транзитивном замыкании ядра (`http` → `http_parser` → `source_span` → `path`). Нового кода в сборку это не добавляет, а web-компиляцию не ломает: `path` web-безопасен.
- **Только явные контексты.** Ядру разрешены `p.posix` и `p.windows`. Верхнеуровневые функции (`p.join`, `p.normalize`, `p.current`, `p.context`, `p.style`) берут стиль из `Uri.base`, то есть ОС процесса. На Windows VM они дали бы `\` в путях ядра и скрыто прочитали бы платформу. Новое правило сторожа в `rules.dart`:

  ```dart
  PackageRule(
    'packages/dart/codelab_agent_core',
    forbidden: ['package:path/'],
    exclude: ['lib/src/env/host_paths.dart'],
    sealExclude: false,
  ),
  ```

  Путь в `exclude` — от каталога правила (`rule.dir`). Для правила на корень пакета сканер (`codelab_architecture_tests/test/support/import_scanner.dart`, `_rel` и `_excluded`) считает его от корня пакета, вместе с `lib/`, — как у существующего правила `codelab_acp_transports` (`exclude: ['lib/io.dart', 'lib/src/io/']`). Запись `src/env/host_paths.dart` не совпала бы ни с одним файлом, и сторож запретил бы импорт и самому модулю.

  Импорт `path` разрешён одному файлу, и только в виде

  ```dart
  import 'package:path/path.dart' as p show posix, windows, Context;
  ```

  `show` закрывает верхнеуровневые функции компилятором: `p.join`, `p.normalize`, `p.current` и `p.context` в файле не разрешатся. Тест таблицы ловит ошибку второй раз: на Linux неявный контекст — POSIX, и кейсы Windows упали бы. Отдельного правила сторожа для формы импорта нет: файл один, форму закрепляет ревью и doc-комментарий модуля.
- **`codelab_agent_acp`** — без `path` и без изменения allowlist. Он вызывает `HostPaths` ядра.
- **`codelab_agent_io`** — `path` уже в его allowlist (`ioAllowlist`), но в `pubspec.yaml` его нет. Добавляется только если задача этапа 2 работает с путями **хоста** (`p.join` над `dart:io`). Перевод форм всегда идёт через `HostPaths`.
- **`codelab_client_core` (kit)** — в этом change не меняется. Зависимость `path`, `kitAllowlist` и правило импорта для kit — в change `unify-client-host-paths` (решение Q5, D8).

### D3. Правила `HostPaths` — одна таблица

`HostPaths.windows.toCore(h)`. Проверки идут сверху вниз, первая сработавшая решает:

«Разделитель» ниже — `\` или `/`: Win32 их не различает.

| Вход | Результат | Почему |
|---|---|---|
| `''` | `Err(empty)` | |
| содержит `<NUL>` (например `C:\a<NUL>b`) | `Err(nul)` | обрезка пути в нижних слоях |
| два разделителя, затем `?` или `.`, затем разделитель или конец строки: `\\?\C:\x`, `\\.\pipe\x`, `\\.\C:\x`, `\/?/C:/x`, `//?/C:/x`, `\\?` | `Err(device)` | `p.windows` считает `\\?\…` UNC с сервером `?`, а `//?/…` и `\/?/…` — путём от корня; Win32 — пространством имён устройств (`\\?` и `\\.` без хвоста — корень этого пространства). Пространства имён устройств и путей без нормализации Win32 — вне модели, поэтому префикс проверяет `HostPaths` до вызова `p.windows` |
| два разделителя, иначе: `\\server\share\x`, `//server/share/x` | `Err(unc)` | Решение Q1: отклоняем, поддержка UNC — отдельный будущий change. Формы ядра для UNC нет: `normalizePath` схлопнет `//`, а `/server/share` неотличим от пути от корня |
| один разделитель в начале: `\foo`, `/foo`, `/c/proj`, `\??\C:\x` | `Err(rootRelative)` | на Windows это путь от корня **текущего** диска: смысл зависит от состояния процесса. Форма ядра `/c/proj` от клиента тоже отклоняется (решение Q2). `\??\` — префикс объектного пространства NT, для Win32 это обычный путь от корня текущего диска |
| ASCII-буква и `:` без разделителя: `C:demo`, `C:` | `Err(driveRelative)` | путь от текущего каталога диска |
| всё остальное без корня диска: `demo`, `.\demo`, `..\x`, `Ä:\x` | `Err(notAbsolute)` | буква диска — только ASCII `A–Z`/`a–z` (как у `p.windows`): `Ä:\x` — относительный путь с сегментом `Ä:` |
| корень диска `X:\`/`X:/`, но после `p.windows.normalize` хоть один сегмент недопустим (ниже, «Недопустимый сегмент»): `C:\proj\x.`, `C:\proj\x ` (пробел в конце), `C:\a:b`, `C:\proj\CON`, `C:\proj\nul.txt`, `C:\proj\a*b` | `Err(invalidSegment)` | Win32 понял бы такой сегмент не так, как ядро: снял бы точку и пробел, открыл бы альтернативный поток или устройство. Без этой строки круг (ниже) нарушился бы, а `toHost` отклоняет те же сегменты |
| `C:\proj`, `c:/proj`, `C:\proj\`, `C:/a\b` | `Ok('/c/proj')`, `Ok('/c/proj')`, `Ok('/c/proj')`, `Ok('/c/a/b')` | буква диска — в нижнем регистре (как D3 `add-agent-core-loop-and-tools`), разделители `/` и `\` равны |
| `C:\` | `Ok('/c')` | корень диска |
| `C:\Proj\Src` | `Ok('/c/Proj/Src')` | регистр сегментов сохраняется (D4) |
| `C:\a\.\b\..\c`, `C:\..\x` | `Ok('/c/a/c')`, `Ok('/c/x')` | лексическая нормализация `p.windows.normalize`. На Windows она совпадает с семантикой ОС: Win32 (`GetFullPathName`) вычисляет `..` лексически, а `..` у корня диска остаётся корнем |

Ожидания строк `device`, `unc`, `rootRelative`, `notAbsolute` сверены с `p.windows` 1.9.1 запуском (Context): расходятся с `p.windows` только префиксы устройств и `//server/share`, их `HostPaths` проверяет до `p.windows`.

`HostPaths.posix.toCore(h)`: `''` → `empty`; `<NUL>` → `nul`; не начинается с `/` → `notAbsolute`; иначе `Ok(h)` **без изменений**.

POSIX-вход не нормализуется: на POSIX `..` после symlink ядро ОС вычисляет не лексически, а ядро агента и так нормализует сам и проверяет `realpath` (§4.4). Поэтому поведение на POSIX-хосте остаётся прежним. Асимметрия с Windows намеренная: там нормализация лексическая и у ОС.

Ещё одно следствие: `C:\proj` на POSIX-хосте — `notAbsolute`, как до `f24481a9`.

`HostPaths.windows.toHost(c)` возвращает путь хоста, только если выполнено всё:
- `c` нормализован: `normalizePath('/', c) == c` (нет пустых сегментов, `.`, `..`, завершающего `/`);
- первый сегмент — одна строчная ASCII-буква (форма `toCore`): `/c/a/b` → `C:\a\b`, `/c` → `C:\`;
- ни один следующий сегмент не недопустим (ниже).

Иначе — `null`: `/`, `/foo`, `/server/share`, `/C/proj`, путь не от `/`, `/c/proj/a\..\..\x`, `/c/proj/x.`, `/c/proj/f:s`, `/c/proj/CON`, `/c/proj/nul.txt`.

**Недопустимый сегмент** (одно правило для `toCore` после нормализации и для `toHost`). Сегмент недопустим, если:
- содержит `\`, `/`, `:`, `<NUL>`, любой из `<`, `>`, `"`, `|`, `?`, `*` или символ с кодом 1–31;
- оканчивается на `.` или пробел;
- совпадает без учёта регистра с зарезервированным именем устройства — `CON`, `PRN`, `AUX`, `NUL`, `COM0`–`COM9`, `LPT0`–`LPT9`, `COM¹`, `COM²`, `COM³`, `LPT¹`, `LPT²`, `LPT³`, `CONIN$`, `CONOUT$` — сам или с расширением: сравнивается часть до первой `.` без завершающих пробелов (`nul.txt`, `CON.tar.gz`, `aux .md`).

Почему это правило есть и почему это **не** «поддержка» таких имён. Ядро режет путь только по `/` (`normalizePath`, `isInside` в `posix_path.dart`). Сегмент `a\..\..\x` для ядра — одно имя внутри корня, а Win32 после склейки читает `\` как разделитель и `..` — как подъём: запись нового файла уходит за корень сессии. `BoundedEnv._resolve` такую цель не ловит: для нового файла он поднимается к существующему предку (`/c/proj`) и приклеивает остаток как есть. Так же завершающая точка (`config.local.yaml.`) и `\` в сегменте (`.codelab\config.local.yaml`) дают другой файл, чем сравнивает PERM-11, — обход защиты конфигурации. `:` открывает альтернативный поток NTFS, зарезервированное имя — устройство. Поэтому направление ядро → хост **fail-closed**: `toHost` отказывает, `LocalExecutionEnv` возвращает `Err(FileError(unsupported))` до обращения к диску (D6). Такие имена в этом change не поддерживаются ни в одну сторону.

Список зарезервированных имён шире перечня, который обычно цитируют (`COM0`, `LPT0`, надстрочные цифры, `CONIN$`/`CONOUT$`): лишний отказ безопасен, пропущенное устройство — нет. Источник списка — документация Win32 «Naming Files, Paths, and Namespaces»; это правило ОС, а не чужой код, поэтому запись в `THIRD_PARTY_NOTICES.md` не нужна.

`HostPaths.posix.toHost(c)` — `c`.

Свойство круга, проверяется на всей таблице: для каждого `h` с `toCore(h) == Ok(c)` верно `toHost(c) != null` и `toCore(toHost(c)!) == Ok(c)`. Строка `invalidSegment` в таблице `toCore` нужна и для круга: иначе `C:\proj\x.` давал бы `/c/proj/x.`, а `toHost` — `null`.

**Результат `realpath` (`toCoreResolved`).** `resolveSymbolicLinks` на Windows может вернуть путь с префиксом `\\?\`; поведение Dart на подключённых дисках, junction и томах без буквы не проверено (Risks). Разбор вынесен в чистую функцию, чтобы проверять его таблицей на Linux:

| Результат ОС | `HostPaths.windows.toCoreResolved` | Почему |
|---|---|---|
| `C:\x` | `Ok('/c/x')` | как `toCore` |
| `\\?\C:\x` | `Ok('/c/x')` | префикс `\\?\` перед корнем диска снимается: это тот же путь без нормализации Win32; дальше — `toCore`, в том числе отказ `invalidSegment` |
| `\\?\UNC\s\sh\x`, `\\s\sh\x` | `Err(unc)` | подключённый сетевой диск разрешается в UNC; UNC отклоняется (Q1) |
| `\\?\Volume{…}\x`, прочие `\\?\…`, `\\.\…` | `Err(device)` | том без буквы диска непредставим в ядре |

`HostPaths.posix.toCoreResolved` совпадает с `toCore`. Ввод клиента и конфигурации идёт только через `toCore`: там `\\?\C:\x` — по-прежнему `device` (Q1).

### D4. Регистр и containment

Буква диска приводится к нижнему регистру, сегменты — нет. Почему не `canonicalize`:
- приведение всего пути к нижнему регистру изменило бы пути, которые видят пользователь и модель;
- на Windows бывает регистрозависимость по каталогам (WSL, `fsutil … setCaseSensitiveInfo`);
- обратный перевод перестал бы быть тождественным.

Влияние на безопасность — fail-closed:
- `BoundedEnv` сравнивает с учётом регистра. Путь `/c/PROJ/x` при корне `/c/proj` **отклоняется**, лишнего он не пропустит;
- защита конфигурации агента (`AgentConfigPaths`, PERM-11) уже сравнивает без учёта регистра на macOS и Windows (`platform-integration.md` §70). Запрет, наоборот, срабатывает шире — это безопасная сторона;
- корень сессии и `trusted_projects` канонизируются `realpath` (`resolveSymbolicLinks` на Windows возвращает фактический регистр). Обе стороны сравнения приходят в одной форме.

Цена: `C:\Proj` и `C:\proj` без `realpath` дают разные слаги каталога журналов. Такая сессия «теряется» для `session/list` с другим написанием. Это не регресс: так было и раньше, и так же на macOS.

### D5. `normalizePath`/`isInside` на `p.posix` не переводятся

Оценка:
- **Польза мала.** Функции — 20 строк, их поведение закреплено таблицей §4.4 и сценариями spec agent-execution-env.
- **Семантика `p.posix` другая**, и каждая разница — место для ошибки в примитиве containment:
  - `isWithin('/proj', '/proj')` — `false`, а `isInside` — `true`;
  - `normalize` оставляет ведущие `..` у относительного пути;
  - правила `~` нет вовсе.
- **Риск без выигрыша в поведении** противоречит приоритету 1.

Вместо переписывания — дифференциальный тест `posix_path_differential_test.dart`: на таблице и сгенерированных путях (сегменты из `a`, `.`, `..`, `''`, `~`) `normalizePath('/r', x)` совпадает с `p.posix.normalize(p.posix.join('/r', x))`, кроме оговорённых случаев (`~`). Это ловит расхождение, если кто-то поменяет `posix_path.dart`. Зависимость `path` в ядре для теста не нужна сверх D2.

### D6. Где переводятся пути: список границ

Входящие пути (хост → ядро, `toCore`; отказ — значение, до любого IO):

| Вход | Кто вызывает | Отказ |
|---|---|---|
| `cwd` `session/new`, `session/load` | `_Connection._checkCwd` | `-32602`: `cwd must be an absolute path`; для `unc`/`device` — `cwd is not supported: UNC and device paths`; для `invalidSegment` — `cwd is not supported: invalid Windows path segment`; каталог существует, а `realpath` не удался, — `cwd is not supported: cannot resolve real path` («Ошибка `realpath`» ниже) |
| `cwd` `session/list` | `_sessionList` | так же |
| `Directory.current.path` хоста | хост (`apps/codelab_agent`, `localEmbeddedAgentOpener`) до загрузки конфига и до `LocalExecutionEnv` | ошибка хоста — «Рабочий каталог хоста» ниже |
| `$CODELAB_HOME`, `HOME`/`USERPROFILE`, `trusted_projects`, корень проекта, `skills.extra_roots`, пути PERM-11 | адаптеры `codelab_agent_io`, хост | как у входа сейчас: `ConfigUsageException`, диагностика `unresolved_root`, проблема конфига. Исключение: UNC или `\\?\` в `trusted_projects` — абсолютный путь, который агент не поддерживает. Он отбрасывается с предупреждением `config.trusted_projects.unsupported_path` и не делает конфиг невалидным, чтобы запись, которая и раньше ни с чем не совпадала, не ломала запуск агента; так же — элемент с недопустимым сегментом (`invalidSegment`). Порядок шагов для `trusted_projects` — «Доверие: порядок перевода» ниже. Пути PERM-11 — наоборот, fail-closed без пропуска («Ошибка `realpath`» ниже) |

Дальше ядро получает только путь ядра:
- `SessionSpec.cwd`, `loadSession(cwd:)`, `listSessions(cwd:)`;
- `SessionHeader.cwd` и, значит, `cwdSlug` — ответ на половину вопроса §16.3;
- `localEnv(cwd)`/`localListing(cwd)`;
- аргументы `stat`/`realpath` в `_checkCwd`;
- `CoreConfig.trustedProjects` и `projectRoot` (этап 2); обратно в адаптер — `ProjectConfigLoader.loadForProject(canonicalCwd)`, где адаптер переводит путь `toHost` («Форма `cwd` загрузчика конфигурации» ниже).

**Ошибка `realpath` — отказ, а не лексическая проверка.** Сегодня ошибка `realpath` в трёх местах молча заменяется лексическим путём:
- `_Guard._resolve` (`codelab_agent_core/lib/src/env/bounded_env.dart`): если `stat(prefix)` прошёл, а `realpath(prefix)` вернул `Err`, возвращается `abs`, и `isInside` проверяет лексический путь;
- `_checkCwd` (`codelab_agent_acp/lib/src/agent_server.dart`): при `Err` от `realpath` `stat` идёт по `cwd` как есть, и сессия открывается;
- `BoundedEnv.wrap`: при `Err` от `realpath` корня `realRoot` остаётся лексическим.

До этого change это было безопасно: путь, который `realpath` не разрешал (UNC), был и лексически вне корня (`/server/share/x`). После него `LocalExecutionEnv.realpath` на результат вида UNC или `\\?\Volume{…}` возвращает `Err(FileError(unsupported))` (`toCoreResolved`, D3). Если оставить лексический откат, junction или подключённый диск внутри корня, ведущий на UNC, пройдёт проверку как путь внутри корня: это fail-open. Поэтому:
- `_Guard._resolve` возвращает `String?`: `stat(prefix)` прошёл, а `realpath(prefix)` — `Err` (любой код, в том числе `unsupported`) → `null`, и цель отклоняется `outsideWorkspace` (ENV-3, до операции над целью). Подъём к предку при `Err` от `stat` и лексический результат при недоступном `/` не меняются: несуществующий путь разрешать нечем. То же действует для корней только для чтения (`target` зовёт тот же `_resolve`);
- следствие для корня: если `realpath` корня не удался, а корень существует, подъём от любой цели доходит до существующего префикса с той же ошибкой — цель отклоняется. Отдельного правила в `wrap` не нужно, лексический `realRoot` больше ничего не пропускает;
- следствие для висячей ссылки внутри корня: `stat` видит саму запись-ссылку, а `realpath` падает `notFound`, потому что цели нет. Цель отклоняется `outsideWorkspace` для **любой** операции: чтения, `stat`, записи, `exec` с таким `cwd`. Раньше проверка откатывалась к лексическому `abs`. Чтение проходило и давало «файла нет», а запись через ссылку (`writeText` следует ссылке) создала бы файл там, куда она ведёт, в том числе вне корня. Это допустимо:
  - приоритет 1 (безопасность) выше удобства;
  - для чтения это диагностика, а не потеря данных: читать по висячей ссылке нечего. Загрузчик файлов проекта (`ProjectFilesLoader`) вместо молчания даёт предупреждение `outside_root` с путём ссылки, содержимое не читается (`project_context_loader_test.dart`, «the boundary of reading (D2)»; capability `agent-project-context`, сценарий «Висячая ссылка в корне»);
  - отличить безопасную висячую ссылку от опасной на уровне `BoundedEnv` нельзя. `PathResolver` даёт только `realpath`, без чтения цели ссылки. `notFound` не говорит, куда ссылка ведёт: внутрь корня, наружу или на недоступный UNC-ресурс, чей `realpath` даёт тот же отказ.

  Отвергнутая альтернатива — «`notFound` от `realpath` → лексическая проверка `abs`» (прежнее поведение для этого кода). Она оставляет запись через висячую ссылку наружу: `writeText('AGENTS.md')`, где `AGENTS.md` ведёт на `/outside/new.md`, создал бы внешний файл, хотя лексически путь внутри корня. Разрешать цель ссылки самим `BoundedEnv` (новый метод чтения ссылки в `PathResolver`) — расширение порта ради редкого случая; без нужды пользователя оно не вводится;
- `_checkCwd`: `realpath(cwd)` вернул `Err`, а `stat(cwd)` — существующая запись типа `directory` **или** `link` → `-32602` `cwd is not supported: cannot resolve real path`, лог `acp.cwd.rejected` с `reason: realpath`. Тип `link` нужен для junction или ссылки на UNC: `stat` такой записи может вернуть ссылку, а не каталог, и без этой ветки ответ был бы `cwd does not exist` — неверная причина при той же отвергнутой сессии, а в логе не было бы `reason: realpath`. Сессия не открывается, а не работает с лексическим `realRoot`. Если `stat` не прошёл или вернул файл — прежний `cwd does not exist`;
- PERM-11 (`agentConfigPathsFor`, `sessionSkillRootsFor` в `codelab_agent_io/lib/src/config/agent_config_paths.dart`; функция выбора формы `protectedCorePath`). Каноническая форма (`canonicalPath` — результат `resolveSymbolicLinks` самого глубокого существующего предка, на Windows может начинаться с `\\?\`) переводится `toCoreResolved`: `toCore` отклонил бы `\\?\C:\…` как `device` и без причины уронил бы защиту на лексическую форму. Лексическая форма (`File(p).absolute.path` — путь конфигурации или окружения, а не результат ОС) переводится `toCore`. Если отказала каноническая, в список кладётся лексическая; элемент не отбрасывается. Если отказала и она (`$CODELAB_HOME`, `HOME`/`USERPROFILE` или абсолютный корень навыков — UNC или путь с недопустимым сегментом), сборка хоста завершается `ConfigUsageException` с ключом источника: агент без защиты своей конфигурации не запускается. Хосты переводят это исключение в ошибку использования, а не в сбой процесса («Ошибка пути PERM-11 у хоста» ниже). Пропуск с диагностикой здесь недопустим, в отличие от `trusted_projects`: там отказ лишает доверия (fail-closed), а здесь лишил бы защиты (fail-open);
- корни навыков сессии (`ProjectFilesLoader._sessionRoots`: `sessionSkillRootsFor` плюс абсолютные и `~`-элементы `skills.extra_roots` папки сессии) считаются **при открытии сессии**, и `ConfigUsageException` здесь — не отказ сборки, а исключение порта `skillFiles`. Рантайм ловит его как сбой фазы (`_PhaseFailed` в `agent_runtime.dart`) и открывает сессию с `_SkillsLoad.none` — **без всех** корней навыков сессии, в том числе `<cwd>/.codelab/skills`, которые к сбойному элементу отношения не имеют. Это fail-open. Поэтому `_sessionRoots` не бросает: элемент, у которого отказали обе формы, кладётся в список как есть (строка корня), а остальные корни сохраняются. Строка, которую `toCore` не переводит, не совпадает ни с одним путём ядра, но и окружению такой путь недостижим: `toHost` никогда не выдаёт UNC, устройство или недопустимый сегмент (D3, круг), поэтому защищать там нечего, а потери защиты остальных корней нет. Загрузчик добавляет диагностику `unresolved_root` уровня `warning`; путь диагностики — элемент, как он записан в конфиге (это строка пользователя, а не непроверенный ввод клиента). При сборке хоста (`agentConfigPathsFor`) правило прежнее — `ConfigUsageException`: там отказ виден пользователю до старта, а не теряется в фазе сессии;
- `AgentConfigScope.canonicalForm` (`codelab_agent_core/lib/src/permissions/agent_config_paths.dart`) уже держит лексическую форму рядом с канонической (`resolve` кладёт обе), а при `Err` от `realpath` поднимается к предку. Код не меняется; поведение закрепляется характеризационным тестом с фейковым `PathResolver`, где `realpath` даёт `Err(unsupported)`.

**Доверие: порядок перевода.** Сегодня `ConfigLoader._withCanonicalTrust`/`_canonicalEntry` (`codelab_agent_io/lib/src/config/config_loader.dart`) раскрывают элемент `Directory(entry).resolveSymbolicLinksSync()` до любой проверки, а ядро (`_trustedProjectsPaths`, `resolve.dart`) проверяет «абсолютность» уже результата. Поэтому существующий каталог по строке, которая абсолютным путём не является, раскрывается от состояния процесса и становится доверенным:
- на Windows `C:work` — от текущего каталога диска `C:`, `\work` — от корня текущего диска;
- на Windows `\\?\C:\proj` даёт `C:\proj` и доверяет проекту, хотя spec требует отбросить элемент;
- на POSIX относительный `proj` — от текущего каталога процесса. Это было и до change: комментарий `_trustedProjectsPaths` считает, что относительный путь отсекает ядро, но к ядру он приходит уже абсолютным.

Решение — один порядок шагов для каждого строкового элемента `trusted_projects` глобального слоя. Шаги — чистая функция адаптера `canonicalTrustedEntry(entry, home:, hostPaths:, resolve:)`, где `resolve` — шов «раскрыть ссылки пути хоста» (в рабочем коде — `Directory(p).resolveSymbolicLinksSync()`, `FileSystemException` — «не существует»):
1. раскрыть `~` и `~/…` (`HOME`, затем `USERPROFILE`), как сейчас;
2. `hostPaths.toCore` по строке шага 1 — **до** обращения к диску. Отказ `unc`, `device` или `invalidSegment` — элемент отбрасывается с предупреждением `config.trusted_projects.unsupported_path`; любой другой отказ (`empty`, `nul`, `notAbsolute`, `rootRelative`, `driveRelative`) — проблема загрузки `expected an absolute path` с ключом `trusted_projects[i]` и позицией элемента, тем же текстом и видом (`ConfigIssueKind.value`), что у ядра. `resolve` в обоих случаях не вызывается;
3. только после `Ok` — `resolve` исходной строки шага 1. **Любая** ошибка `resolve` (`FileSystemException`: каталога нет, нет доступа, ссылка не раскрывается) — элемент остаётся лексическим путём ядра шага 2. Это осознанное решение, а не только ветка «каталога нет» (ниже);
4. результат `resolve` — через `hostPaths.toCoreResolved`. `Ok` — канонический путь ядра. Отказ — элемент отбрасывается с предупреждением `config.trusted_projects.unsupported_path` (fail-closed: доверия нет). Текст предупреждения — по причине отказа, как в шаге 2: `unc`/`device` (junction на UNC, том без буквы) — `ignored: UNC and device paths are not supported`, `invalidSegment` — `ignored: invalid Windows path segment`; любая другая причина (результат ОС не абсолютен — например, `rootRelative`) — `ignored: the resolved path is not an absolute path` (фактический текст `canonical_trusted_entry.dart`; через `hostPathRejectionText` он не строится, потому что описывает отброшенный элемент, а не отказ каталога — «Тексты причин отказа» ниже).

**Лексический путь при ошибке `resolve` — осознанно терпимо.** Шаг 3 при любой ошибке `resolveSymbolicLinksSync` оставляет элемент лексическим путём ядра, тогда как PERM-11 и `_checkCwd` при ошибке `realpath` существующего пути отказывают («Ошибка `realpath`» выше). Разница в направлении ошибки:
- в `trusted_projects` лексический элемент не расширяет доверие: он совпадает только с `cwd` сессии, у которого после канонизации тот же путь ядра (`samePath`). Сессионный `cwd` канонический (`_checkCwd` раскрыл ссылки, а при ошибке `realpath` существующего каталога сессию не открыл), поэтому совпасть с лексической строкой он может, только если каталог и есть этот путь без ссылок;
- если элемент — ссылка, которую ОС не раскрыла, лексическая строка не равна каноническому `cwd`, и доверие не возникает (fail-closed);
- отбрасывание элемента при любой ошибке потребовало бы различать «нет каталога» (запись заранее, обычный случай) и «нет доступа» без выигрыша в безопасности.

Цена: элемент с ошибкой доступа молча остаётся лексическим, без предупреждения. Для доверия это безопасная сторона; диагностика такого случая — не в этом change.

Порядок важен для безопасности: проверка формы до диска не даёт состоянию процесса (текущий каталог, текущий диск) решать, какому каталогу агент доверяет. Функция чистая, поэтому порядок проверяется таблицей на Linux с `HostPaths.windows` и фейковым `resolve`, который записывает вызовы: для `C:work`, `\work`, `\\?\C:\proj` и POSIX-относительного `proj` он не вызывается ни разу. На Windows то же подтверждает `config_loader_windows_test.dart` на настоящих каталогах.

Проблему `expected an absolute path` для элемента, отклонённого `toCore`, выдаёт адаптер, а не ядро: только адаптер знает стиль хоста. Отклонённый элемент в дерево слоя не попадает. Ядро сохраняет свою проверку `_trustedProjectsPaths` второй линией для слоёв, которые придут не через `ConfigLoader` (сейчас таких хостов нет), но уже в узком смысле — «Абсолютный путь внутри ядра» ниже.

**Абсолютный путь внутри ядра (`key_path.dart`).** `isAbsolutePath` ядра сегодня принимает `/…`, `\…` и любую строку с `X:` в начале (`C:demo`), а `pathComponents` режет по `/` и `\`. Ядро так «понимает» строки хоста — ещё одно определение абсолютного пути вне `HostPaths`. Решение:
- `isAbsolutePath` сужается до путей ядра: строка начинается с `/`. После шага 2 «Доверия» строки хоста в ядро не приходят, а если придут (новый хост без адаптера), то `\work`, `C:work` и `C:\proj` получат `expected an absolute path` от ядра — fail-closed;
- `pathComponents` режет только по `/`, как `normalizePath` и `isInside` (`posix_path.dart`). Сегмент `a\b` — одно имя, как в D3;
- `samePath` не меняется по коду и сравнивает пути ядра по сегментам `/`. Влияние:
  - `C:\proj` против `/c/proj`: и до, и после — «разные» (до: сегменты `C:` и `c` различаются; после: первая строка не абсолютна). Доверие по-прежнему не совпадает, пока адаптер не перевёл обе стороны; совпадение даёт только перевод этапа 2;
  - на POSIX `/x/a\b` против `/x/a/b`: до — «один путь» (разрезы по `\` совпали), после — разные. До change доверие к `/x/a/b` распространялось на соседний каталог с именем `a\b`; после — нет. Это сужение, fail-closed;
  - на Windows путь ядра с `\` в сегменте непредставим (`toHost` → `null`, D3), поэтому для него разница не наблюдаема;
  - ключи логов `config.session.outside_root` и `config.session.project` (`pathComponents(cwd).join('/')`) для путей ядра не меняются.

Красный тест первым: `key_path_test.dart` ядра — `isAbsolutePath(r'\work')`, `isAbsolutePath('C:work')`, `isAbsolutePath(r'C:\proj')` — `false`; `samePath('/x/a\\b', '/x/a/b')` — `false`; `samePath('/c/proj', '/c/proj/')` — `true`; и `CoreConfig.fromLayers` с `trusted_projects: ['C:work']` в слое `user` — проблема `expected an absolute path`.

**Форма `cwd` загрузчика конфигурации.** `ConfigLoader` — адаптер `dart:io`, поэтому `ConfigLoader.load(cwd:)` и `loadWithLayers(cwd:)` принимают **путь хоста**. Кто что передаёт:
- `FileConfigSource.load()` — `cwd` конструктора: хост передаёт `Directory.current.path` (`apps/codelab_agent`) или папку запуска открывателя (`codelab_embedded`). Это путь хоста, перевода нет;
- `FileConfigSource.loadForProject(canonicalCwd)` — порт ядра `ProjectConfigLoader`: рантайм (`_projectScope`, `agent_runtime.dart`) передаёт канонический `cwd` сессии в **форме ядра** (`/c/work/proj`). Сегодня он уходит в `ConfigLoader.load` как есть, а `_canonical` отдаёт его `dart:io`: на Windows `/c/work/proj` — это `\c\work\proj` от корня текущего диска. Проектный `.codelab/config.yaml` читается не оттуда или не читается вовсе, и сессия теряет проектный `permissions.deny` (приоритет 1).

Решение: `FileConfigSource` получает `hostPaths` (по умолчанию `localHostPaths`) и в `loadForProject` переводит `canonicalCwd` через `hostPaths.toHost` до вызова загрузчика. `null` — путь непредставим на хосте: загрузчик не вызывается, результат — `ConfigLoadResult` с проблемой `ConfigIssue(kind: ConfigIssueKind.value, key: '', source: 'project folder', message: 'the project folder is not representable on this host')`, без пути (так в `file_config_source.dart`: значение — папка сессии, а не содержимое проектного файла, поэтому `value`, а источник — `project folder`, а не `project config`). Рантайм на любую проблему отказывает сессии `ProjectConfigException` (fail closed, как сейчас): проектный слой не подменяется пустым, потому что пустой слой означал бы сессию без проектных запретов. Внутри загрузчика корень проекта `_canonical(cwd)` — путь хоста для `dart:io`; в `CoreConfig.fromLayers(projectRoot:)` он уходит через `toCoreResolved` (результат `resolveSymbolicLinks`) или `toCore` (лексический откат для несуществующего каталога). Отказ — проблема загрузки `the project root is not supported: <причина>` (тексты причин — как у `-32602` для `cwd`), а не корень в форме хоста.

**`isAbsoluteConfigPath`.** Сегодня — регулярка `^/` или `^[A-Za-z]:[\\/]` на любой ОС. Она становится `isAbsoluteConfigPath(path, {HostPaths hostPaths = localHostPaths})` = «`hostPaths.toCore(path)` — `Ok`». Вызывающие (весь `lib/`, функция внутренняя, в барель не экспортируется):

| Вызов | Что проверяет | Изменение поведения |
|---|---|---|
| `config_loader.dart` `checkConfigEnvPath` (вызывают `ConfigLoader.loadWithLayers`, `SecretCommands`, `secret_migrator.dart`) | `CODELAB_CONFIG` абсолютный | POSIX: `CODELAB_CONFIG=C:\x.yaml` — теперь `ConfigUsageException` `CODELAB_CONFIG must be an absolute path`, код `64` (раньше читался файл с именем `C:\x.yaml` в текущем каталоге процесса). Windows: путь с недопустимым сегментом (`C:\cfg\nul.yaml`) — тоже `64`; UNC и `\foo` отклонялись и раньше |
| `config_loader.dart` `_isAbsolute` | `--config` абсолютный, иначе от корня | POSIX: `--config C:\x.yaml` склеивается с корнем (`<root>/C:\x.yaml`); раньше читался относительно текущего каталога процесса — на POSIX это тот же каталог, кроме запуска по symlink |
| `file_config_source.dart` конструктор | относительный `--config` фиксируется от корня запуска | то же, что строкой выше |
| `agent_config_paths.dart` `watchedConfigFiles` | путь явного файла в списке наблюдения и PERM-11 | то же, что строкой выше: наблюдаемый и защищаемый путь совпадает с читаемым |
| `config_writer.dart` конструктор | `codelabHome` абсолютный, иначе `Directory(…).absolute` | POSIX: `C:\x` теперь привязывается к каталогу процесса, как любая относительная строка |
| `config_link_containment.dart` `_isAbsolute` | цель ссылки абсолютная | заменяется `linkTargetKind`, «Цель ссылки проектного слоя» ниже |

На Windows для `C:\…` и `C:/…` поведение прежнее. Сценарий — spec agent-configuration «Абсолютный путь файла конфигурации по стилю хоста».

**Пути хоста, которые остаются вне `HostPaths`.** Требование «ядро и адаптеры не переводят пути в обход `HostPaths`» (spec agent-execution-env) говорит о переводе **между формой хоста и формой ядра**. Чтобы оно выполнялось в момент архивации, места из таблицы Context решены так:
- `skill_roots.dart` `projectLevels` — переводится. `topWindows` удаляется: подъём останавливается, когда родитель текущего каталога непредставим на хосте (`hostPaths.toHost(parent) == null`). На Windows родитель `/c` — `/`, он непредставим; на POSIX подъём, как и сейчас, кончается на `/`. Параметр `windows:` заменяется на `hostPaths:`. Знание «корень диска — один сегмент» остаётся только в `HostPaths`;
- `config_link_containment.dart` — **остаётся** на путях хоста, с одной правкой. Модуль сравнивает два пути хоста (`realpath` слоя и `<cwd>/.codelab`), в форму ядра их не переводит и ядру не отдаёт. `_separators`, `replaceAll(r'\', '/')` и разбор UNC в `resolveConfigLinks` — приведение разделителей **хоста** для сравнения строк хоста, это не перевод. Перевод модуля на `p.windows` или `HostPaths` поменял бы проверку containment проектных слоёв (8.5 change `add-config-writer-and-reload`) без выигрыша в этом change; это отдельная работа вместе с поддержкой UNC (Q1). Правка — только классификация цели ссылки («Цель ссылки проектного слоя» ниже). Комментарий модуля называет это исключение и ссылается на D6.

  **Цель ссылки проектного слоя (исправлено по ревью этапа 2).** Первая редакция D6 говорила: отказ `toCore` с причиной `unc`, `device` или `invalidSegment` — `ConfigLinkException`, «прочие отказы — относительная цель, как сейчас». Ревью этапа 2 показало, что «как сейчас» неверно: до change `_isAbsolute` на Windows считал абсолютной цель с ведущим разделителем (`/foo`, `\foo`), то есть разбор начинался от корня. После перевода на `toCore` такая цель — `rootRelative`, и её приклеивание к пройденному пути (`C:\proj\.codelab\foo`) — регресс: загрузчик проверил бы на вхождение и прочитал не тот файл, который откроет ОС (ОС поймёт `\foo` от корня текущего диска), а писатель записал бы не в тот файл. Склеивать такую цель нельзя ни с пройденным путём, ни с корнем диска: её смысл зависит от текущего диска процесса (D3, `rootRelative`). Так же — `C:foo` (`driveRelative`, от текущего каталога диска `C:`).

  Ещё две формы приходят от `Link.targetSync` на Windows. Win32 хранит цель символической ссылки в форме NT (`\??\…`), а Dart снимает с неё только `\??\` (проверено пробой на хосте Windows для UNC):
  - цель `\\server\share\x` возвращается как `UNC\server\share\x`;
  - цель на том без буквы диска (`\??\Volume{guid}\x`) возвращается как `Volume{guid}\x`.

  Для `toCore` обе строки — `notAbsolute`, то есть относительная цель, и ссылка на UNC или том приклеивалась бы к пройденному пути вместо отказа.

  Решение — **fail-closed**: цель ссылки классифицирует чистая функция `config_link_containment.dart`

  ```dart
  enum LinkTargetKind { absolute, relative, unsupported }

  LinkTargetKind linkTargetKind(String target, HostPaths hostPaths);
  ```

  Правила сверху вниз, первое сработавшее решает:

  | Цель (`HostPaths.windows`) | Вид | Почему |
  |---|---|---|
  | первый сегмент — `UNC` без учёта регистра (за ним `\` или `/`): `UNC\server\share\x` | `unsupported` | форма UNC-цели после снятия `\??\` |
  | первый сегмент — `Volume{…}` без учёта регистра: `Volume{0a1b…}\x` | `unsupported` | форма цели на томе без буквы после снятия `\??\`; том непредставим в ядре (D3, `toCoreResolved`) |
  | `toCore` — `Ok`: `C:\x`, `C:/x` | `absolute` | разбор от корня диска, как сейчас |
  | `toCore` — `unc`, `device`, `invalidSegment`: `\\server\share\x`, `\\?\C:\x`, `C:\a\nul` | `unsupported` | как в первой редакции |
  | `toCore` — `rootRelative`, `driveRelative`: `\foo`, `/foo`, `\??\C:\x`, `C:foo` | `unsupported` | исправление ревью: смысл зависит от текущего диска процесса |
  | `toCore` — `empty`, `nul` | `unsupported` | пустой цели и `<NUL>` в цели у настоящей ссылки нет; лишний отказ безопасен |
  | `toCore` — `notAbsolute`: `config.yaml`, `..\shared\config.yaml`, `Ä:\x` | `relative` | как сейчас |

  `HostPaths.posix`: правила `UNC` и `Volume{…}` не действуют (`UNC/x` — обычная относительная цель); `toCore` — `Ok` (`/…`) → `absolute`, `notAbsolute` → `relative`, `empty`/`nul` → `unsupported`. Поведение на POSIX не меняется.

  `unsupported` — `ConfigLinkException('unsupported symbolic link target')`: у загрузчика — проблема с путём слоя без цели ссылки, у писателя — ошибка записи. `_isAbsolute` заменяется вызовом `linkTargetKind(target, localHostPaths)`; знание форм `UNC\…` и `Volume{…}\…` остаётся в `config_link_containment.dart`, а не в `HostPaths`: это форма ответа `Link.targetSync`, а не путь хоста, который пользователь или клиент передаёт агенту, и `toCore`/`toCoreResolved` её не получают.

  Цена:
  - ложный отказ относительной ссылки в каталог с именем `UNC` или `Volume{…}` рядом со слоем: по строке цели эти случаи неразличимы;
  - ссылка проектного слоя с целью от корня текущего диска (`\shared\config.yaml`), которая раньше читалась, на Windows теперь отклоняется. Обходной путь — цель с буквой диска (`C:\shared\config.yaml`).

  Оба случая — fail-closed: слой отклоняется, а не читается из другого файла. Чтение цели через другой API (`resolveSymbolicLinks`) поменяло бы проверку containment проектных слоёв, которую этот change не трогает (абзац выше). Классификация проверяется таблицей с `HostPaths.windows` и `HostPaths.posix` на Linux (D9); настоящие ссылки на UNC — `config_link_containment_test.dart` с `@TestOn('windows')`.

**Рабочий каталог хоста.** Конструктор `LocalExecutionEnv` на отказе `toCore` бросает `ArgumentError`, а хост вызывает его с `Directory.current.path` (`apps/codelab_agent/lib/src/host/agent_host.dart`). Запуск из UNC-каталога (`\\server\share\proj`) или каталога с недопустимым сегментом уронил бы процесс без диагностики. Решение — хост проверяет каталог сам, до загрузки конфига:
- `apps/codelab_agent` (`serve`): `localHostPaths.toCore(Directory.current.path)` в `runCodelabAgent` перед `loadServeConfig`. Отказ — stderr `codelab-agent: the working directory is not supported: <причина>` и код `64` (`usageExit`, как у ошибок конфигурации и `CODELAB_HOME`). Причины — `UNC and device paths`, `invalid Windows path segment`, иначе `not an absolute path`; их даёт одна функция ядра («Тексты причин отказа» ниже). Путь не печатается: пользователь знает свой каталог, а stderr может уйти в журнал службы (D10). Отдельного события лога нет: проверка идёт до создания логгера (его уровень и файл берутся из конфига), а строки stderr для диагностики достаточно;
- `localEmbeddedAgentOpener` (`codelab_embedded/io.dart`): та же проверка `cwd` открывателя до `ConfigLoader().load`. Отказ — `EmbeddedAgentConfigException` с проблемой `source: 'cwd'`, текст `the working directory is not supported: <причина>`; app и CLI показывают её, как другие ошибки открытия;
- `ArgumentError` конструктора `LocalExecutionEnv` остаётся защитой от ошибки программиста (хост забыл проверку), а не путём для пользователя.

Сценарии — spec agent-binary «Рабочий каталог бинаря вне модели путей», spec embedded-agent «Папка запуска встроенного агента вне модели путей».

**Тексты причин отказа.** Отказ `toCore` объясняют пользователю четыре места: `-32602` сервера для `cwd` (`_translateCwd` в `codelab_agent_acp/lib/src/agent_server.dart`), stderr бинаря и проблема открывателя (`workingDirectoryProblem` в `codelab_agent_io/lib/src/env/working_directory.dart`), проблема загрузки `the project root is not supported: <причина>` (этап 2) и папка пользователя в адаптерах (ниже). Реализация этапа 1 держит `switch` по `HostPathRejection` дважды — в `_translateCwd` и в `workingDirectoryProblem`: `codelab_agent_acp` не зависит от `codelab_agent_io`, поэтому функция адаптера серверу недоступна, и тексты разойдутся при первой правке. Решение — одна чистая функция в ядре рядом с `HostPathRejection` (`lib/src/env/host_paths.dart`, экспорт из бареля):

```dart
/// Причина отказа для сообщения пользователю, без пути (D10).
String hostPathRejectionText(HostPathRejection reason) => switch (reason) {
  HostPathRejection.unc || HostPathRejection.device => 'UNC and device paths',
  HostPathRejection.invalidSegment => 'invalid Windows path segment',
  _ => 'not an absolute path',
};
```

Вызывающие оборачивают текст своим префиксом: `workingDirectoryProblem` — `the working directory is not supported: <текст>`, загрузчик — `the project root is not supported: <текст>`. Сервер сохраняет два вида `-32602`, закреплённых spec agent-acp-server: для `unc`, `device`, `invalidSegment` — `cwd is not supported: <текст>`, для остальных — прежнее `cwd must be an absolute path` (его ждут существующие клиенты и фикстуры). Предупреждения `trusted_projects` (`ignored: UNC and device paths are not supported`, spec agent-configuration) описывают отброшенный элемент, а не отказ каталога, и остаются своими. Функция — часть `HostPaths`, а не новый слой: это та же таблица причин, только в словах.

Альтернатива — функция в `codelab_agent_io`, а сервер оставляет свою копию: отклонено, это ровно то расхождение, которое функция убирает. Функция в `codelab_agent_acp`: `codelab_agent_io` от него не зависит и не должен (D1).

**Папка пользователя в адаптерах.** Кроме хоста, `LocalExecutionEnv` создают от папки, которую задал пользователь или клиент, ещё три места:
- `projectTrustAt` (`codelab_agent_io/lib/src/project/project_trust.dart`) — доверие и канонизация папки для `config check` и моста настроек (SETUP-8);
- `loadProjectExtensions` (`project_extensions.dart`) — чтение файлов проекта и навыков папки для `config check` и страницы расширений; он же вызывает `projectTrustAt`;
- `agentDefinitionRowsAt` (`codelab_setup/lib/src/io/agent_definition_rows_at.dart`) — строки определений агентов страницы настроек; вызывает `projectTrustAt` и создаёт свой `LocalExecutionEnv` от канонического `cwd` или `$CODELAB_HOME`.

Пробелы этапа 1:
- папка UNC или с недопустимым сегментом даёт `ArgumentError` конструктора. `loadProjectExtensions` ловит его общим `on Object` и показывает пользователю имя типа `ArgumentError`, а `projectTrustAt` из `agentDefinitionRowsAt` пробрасывает исключение клиенту;
- `projectTrustAt` вызывает `local.realpath(shown)` с путём **хоста**. Методы `LocalExecutionEnv` принимают только пути ядра (D6 «`LocalExecutionEnv`»), поэтому на Windows `C:\proj` считается относительным сегментом, `realpath` всегда отказывает, и любая папка недоверенная. Это fail-closed, но доверие на Windows не работает вовсе, и `config check` расходится с сессией.

Решение:
- `projectTrustAt(…, hostPaths:)` (по умолчанию `localHostPaths`) проверяет папку `workingDirectoryProblem(folder, hostPaths)` **до** конструктора `LocalExecutionEnv`. Проблема — результат «недоверенная, без канонизации»: `ProjectTrust` получает поле `problem` (текст причины без пути), `cwd` — `null`, `trusted` — `false`. Файлы проекта по такой папке не читаются: пути ядра для неё нет;
- `realpath` вызывается с путём ядра `local.cwd`, а не с `shown`;
- `loadProjectExtensions` при `problem` возвращает результат с `preparationError` — текстом причины (а не именем типа `ArgumentError`), обе фазы не читаются; `agentDefinitionRowsAt` — строки без проектного уровня, `projectTrusted: false` и диагностику с текстом причины. Путь в тексте не повторяется: пользователь видит его рядом в интерфейсе;
- `ArgumentError` в этих функциях больше не возникает; общий `on Object` в `loadProjectExtensions` остаётся для сбоев, которых нельзя предвидеть.

Сравнение канонического пути с `trusted_projects` (`r.replaceAll('\\', '/') == value` в `projectTrustAt`) после этапа 1 на Windows не совпадает никогда (`trusted_projects` ещё в форме хоста): это fail-closed и снимается этапом 2 — элементы приходят путями ядра, а сравнение становится `samePath` без `replaceAll` (задача 4.2).

**Ошибка пути PERM-11 у хоста.** `agentConfigPathsFor` бросает `ConfigUsageException`, если путь защиты непредставим («Ошибка `realpath`» выше). В реализации этапа 1 его никто не переводит в ошибку пользователя:
- `apps/codelab_agent`: исключение выходит из `AgentHost.build` мимо `on UsageError` и уходит в `serve.failed` с кодом сбоя, а не `64`;
- `localEmbeddedAgentOpener`: вызов внутри `try` после создания HTTP-клиента и источника конфигурации; `catch` закрывает ресурсы и пробрасывает сырое `ConfigUsageException`, а не `EmbeddedAgentConfigException`.

Решение:
- `AgentHost.build` переводит `ConfigUsageException` из `agentConfigPathsFor` в `UsageError(error.message)` — тем же приёмом, что уже есть в `agent_host.dart` для других ошибок конфигурации. Итог — лог `serve.usage` и код `64`;
- открыватель вычисляет `agentConfigPathsFor` до создания ресурсов (HTTP-клиента, журналов, источника конфигурации), сразу после проверки конфигурации, и переводит исключение в `EmbeddedAgentConfigException([_usageIssue(error.source, error.message)])`, как уже делает для `CODELAB_HOME`. Ресурсов к этому моменту нет, закрывать нечего;
- текст `ConfigUsageException` пути не содержит (только ключ источника), поэтому в stderr, лог и баннер клиента путь не попадает (D10).

**Вид корня навыков (`skill_root_entry.dart`).** `isAbsoluteSkillRoot` ядра — регулярка `^/` или `^[A-Za-z]:[\\/]` на любой ОС, `isRelativeSkillRoot` — «не абсолютный, не `~…`, не `<scheme>://`». Последствия:
- на Windows `\\server\share\skills` и `\work` — «относительные»: элемент приклеивается к `cwd` сессии (`/c/proj/\\server\share\skills`), а не отклоняется; при сборке хоста он не попадает в `agentConfigPathsFor` (там только абсолютные и `~`), и `ConfigUsageException` для UNC-корня, которое обещает «Ошибка `realpath`», не возникает;
- на POSIX `C:\skills` — «абсолютный» и читается как файл `C:\skills` в текущем каталоге процесса (как `isAbsoluteConfigPath` до change).

Решение — вид элемента определяется по `HostPaths` хоста, а не регуляркой. Функция остаётся в `skill_root_entry.dart` ядра, но получает вариант стиля от вызывающего: `isAbsoluteSkillRoot(raw, hostPaths)` и `isRelativeSkillRoot(raw, hostPaths)`. Ядро стиль не выбирает и само эти функции не вызывает: признак вычисляют адаптер `codelab_agent_io` (`hostSkillRoot`, план корней `skill_roots.dart`, `sessionSkillRootsFor`) и мост `codelab_setup` (`skillsListEdit`) со стилем своего хоста. Правило:
- абсолютный — `hostPaths.toCore(raw)` дал `Ok` **или** отказ с причиной, отличной от `notAbsolute` и `empty` (`unc`, `device`, `rootRelative`, `driveRelative`, `invalidSegment`, `nul`). Такой элемент — путь хоста, который пользователь записал как абсолютный; если он непредставим, его отклоняет PERM-11: при сборке хоста — `ConfigUsageException` с ключом `skills.extra_roots` (`protectedCorePath`), в сессии — диагностика `unresolved_root` («Ошибка `realpath`» выше);
- `~` и `~/…` — как сейчас;
- относительный — `notAbsolute`, не `~…` и не `<scheme>://`; пустая строка — не корень (как сейчас её отсекает проверка конфигурации).

**Чтение абсолютного корня, который `toCore` отверг (исправлено по ревью этапа 2).** План корней читает абсолютный элемент `skills.extra_roots` по пути ядра: `ProjectFilesLoader._readablePath` переводит его `toCore`. Первая реализация при отказе `toCore` оставляла строку элемента как есть, рассчитывая, что окружение её отклонит как `unsupported`. Для `unc`, `device`, `invalidSegment` так и есть: строка хоста не начинается с `/` и путём ядра не является. Но на Windows элемент `/c/skills` (или `/skills`) — `rootRelative`: `isAbsoluteSkillRoot` называет его абсолютным, `toCore` отвергает, а строка как есть — **корректный путь ядра** `/c/skills`. `LocalExecutionEnv` прочитал бы `C:\skills`, хотя пользователь записал путь от корня текущего диска, а `toCore` этот путь отклонил (решение Q2: форма ядра от пользователя на Windows не принимается).

Решение: абсолютный элемент, который `toCore` отверг (любая причина), **не читается** как корень: он помечается непредставимым — диагностика `unresolved_root` уровня `warning` с путём элемента, как он записан в конфиге, и корень не попадает в список читаемых. Корни навыков сессии для PERM-11 (`_sessionRoots`) обрабатывают тот же элемент по прежнему правилу («Ошибка `realpath`» выше: элемент как есть плюс `unresolved_root`); одна диагностика на элемент, без дубля. На POSIX `toCore` абсолютного корня не отказывает (кроме `<NUL>`), поведение прежнее.

Почему функция в ядре, а не в адаптере: правило нужно и web-безопасному мосту `codelab_setup` (`skillsListEdit` решает, можно ли выдать согласие на относительный корень у недоверенного проекта), а `codelab_agent_io` ему недоступен; две копии правила разошлись бы — ровно та причина, по которой файл уже живёт в ядре (`AGENTS.md` §14). Стиль мост получает от вызывающего: io-часть `codelab_setup` передаёт `localHostPaths`, как уже делает `extensionsInHostForm`. У функций ядра (`isAbsoluteSkillRoot`, `isRelativeSkillRoot`) параметр обязательный.

**`skillsListEdit`: необязательный стиль — осознанное временное решение этапа 2.** У `skillsListEdit` (`codelab_setup/lib/src/extensions/skills_list_edit.dart`) параметр `hostPaths` необязательный, умолчание — `HostPaths.posix`. Обязательный параметр сломал бы около 70 вызовов в тестах `codelab_setup` и вызов в `apps/codelab_desktop/lib/features/settings/application/skills_settings_cubit.dart`. Исправить desktop-вызов в этом change нельзя: мост `codelab_setup` не экспортирует ни `HostPaths`, ни `localHostPaths` (ни основной барель, ни `io.dart`), а импорт `package:codelab_agent_*` в desktop запрещён (`AGENTS.md` §5). К тому же это правка клиента, а клиент вынесен в `unify-client-host-paths` (D8). Следствие:
- io-часть моста (`agent_extensions_reader.dart`) передаёт `localHostPaths` и решает верно на любой ОС;
- desktop вызывает `skillsListEdit` без стиля. На Windows выдача согласия на элемент `skills.extra_roots` вида `C:\skills` у недоверенного проекта отклоняется как для относительного корня (`SkillsListUntrustedProject`). Это fail-closed: лишний отказ, а не лишнее согласие. Но это функциональный пробел: абсолютный корень навыков на Windows из desktop включить нельзя, только правкой файла конфигурации;
- для ключа `skills.disabled` стиль не влияет, переключатели навыков работают.

Исправление — в клиентском change `unify-client-host-paths`: мост `codelab_setup` экспортирует стиль хоста (или обёртку `skillsListEdit` с `localHostPaths` в `io.dart`), desktop передаёт его в вызов. После этого умолчание СЛЕДУЕТ убрать или оставить только для web-части с doc-комментарием; решение — в том change. До тех пор doc-комментарий `skillsListEdit` называет умолчание и почему оно fail-closed.

Альтернатива — ядро получает готовый булев признак (`isRelativeSkillRoot(raw, {required bool absolute})`), а вычисляет его адаптер: тогда вычисление «абсолютности по `HostPaths`» пришлось бы повторить в `codelab_agent_io` и в `codelab_setup`. Отклонено по той же причине.

Изменение на POSIX: `C:\skills` в `skills.extra_roots` становится относительным — читается от `cwd` и только у доверенного проекта, как любой относительный элемент. На Windows UNC-корень при сборке хоста — код `64` / `EmbeddedAgentConfigException` («Ошибка пути PERM-11 у хоста»). Сценарии — spec agent-configuration «Вид элемента skills.extra_roots по стилю хоста». Задачи — этап 2 (4.10а, 4.10б): правка меняет поведение конфигурации, а не границу ACP.

Исходящие пути (ядро → хост, `toHost`):

| Поле | Где | `toHost == null` |
|---|---|---|
| `SessionInfo.cwd` (`session/list`) | `_sessionList` | значение как есть (журнал сборки этой ветки, D6 «Данные») и лог `acp.path.unrepresentable` |
| `ToolCallLocation.path`, `Diff.path` в `session/update` | `event_projection.dart` (`acpLocations`, `acpDiff`) | значение как есть и лог `acp.path.unrepresentable`. Пути под корнем сессии всегда представимы; такое возможно только для пути вне корней, а его `BoundedEnv` не пропускает |
| `Diff.path` и `locations` в `session/request_permission` | `acp_permission_gate.dart` (те же `acpDiff`, `acpLocations`) | как строкой выше |
| `ToolCallLocation.path`, `Diff.path` при повторе истории `session/load` | `replay.dart` | как строкой выше |
| `fs/read_text_file`, `fs/write_text_file` `path`; `terminal/create` `cwd` | `AcpClientExecutionEnv` | `Err(FileError(unsupported, path))` / `Err(ExecError(spawnFailed))` **без запроса клиенту**, лог `acp.path.unrepresentable` |
| пути в расширениях `_codelab/*` | проекция расширений | как у `SessionInfo.cwd`. Инвентаризация 2.3: сейчас расширения путей не несут; правило — для полей, которые появятся (задача 7.3) |

Форма буквы диска исходящего пути под корнем сессии — D14.

`AcpServerConfig.hostPaths` по умолчанию — `HostPaths.posix`. Хост, который забыл задать стиль на Windows, получает поведение до `f24481a9`: `C:\…` → `-32602`. Это fail-closed, а не молчаливая порча путей.

Тест `absolute_cwd_test.dart` из `f24481a9` проверяет `C:\` без настройки. Он переписывается на `hostPaths: HostPaths.windows`, а для умолчания добавляется отказ.

**`LocalExecutionEnv`.**
- Методы принимают только пути ядра. Ветка `_hostAbsolute` удаляется.
- Конструктор принимает `cwd` хоста (`Directory.current.path`, `Directory.systemTemp…`) или ядра (начинается с `/`; так приходит из `localEnv(cwd)`). Это единственное место с двумя формами. Причина: хосты и тесты передают путь ОС, а сервер — путь ядра. Правило проверяемо: на Windows путь ядра всегда начинается с `/`, а путь хоста, который принимает `toCore`, — никогда.
- Пробный вызов фабрики с `/` (spec agent-acp-server «Локальное окружение сессии от хоста») по-прежнему без побочных эффектов: `LocalExecutionEnv(cwd: '/')` только запоминает `cwd`.
- Путь, для которого `toHost == null`, даёт `FileError(unsupported)` / `ExecError(spawnFailed, 'path is not representable on this host')` до обращения к диску. Это последний рубеж для сегментов с `\`, `:`, завершающей точкой и зарезервированными именами (D3): `BoundedEnv` и PERM-11 сравнивают такой путь как одно имя внутри корня, а до диска он не доходит.
- `realpath` переводит результат `resolveSymbolicLinks` через `hostPaths.toCoreResolved`; отказ — `Err(FileError(unsupported, path))`, а для `BoundedEnv` и `_checkCwd` это отказ цели или сессии («Ошибка `realpath`» выше).
- `listDir` переводит путь каждой записи каталога `hostPaths.toCore` и **пропускает** запись, которую путь ядра не выражает: имя с завершающей точкой или пробелом, с `:`, зарезервированное имя (`nul.txt`, `CON`) — такие записи создают программы через `\\?\` в обход нормализации Win32. Запись не попадает в результат, ошибки нет, диагностики нет. Почему пропуск, а не ошибка всего листинга: одна такая запись иначе сломала бы `ls`, `search` и `glob` всего каталога. Почему пропуск, а не запись «как есть»: модель адресовала бы её путём ядра, который `toHost` отклоняет, — любая операция с ней дала бы `unsupported`. Запись невидима модели и недостижима, и это согласовано: ни один метод окружения к ней не ведёт (D3, круг). На POSIX-хосте `toCore` абсолютного пути записи не отказывает (кроме `<NUL>`, которого в имени файла не бывает), поведение не меняется. Сценарий — spec agent-execution-env «Запись каталога вне модели путей».
- Новый параметр `hostPaths` (по умолчанию `localHostPaths`) — шов теста вместо скрытого `io.Platform.isWindows`.
- Отказ `toCore` в конструкторе — `ArgumentError`: это ошибка программиста, пользовательский путь сюда приходит только после проверки хоста («Рабочий каталог хоста» выше).

**Данные.** Журналы, созданные сборками этой ветки после `f24481a9` на Windows, имеют `SessionHeader.cwd` в форме хоста и слаг от неё. Новые сессии той же папки ложатся в другой каталог. При `session/load` такой сессии с `cwd` запроса один раз запишется `codelab.cwd_changed`. Миграции нет: до `f24481a9` создать сессию на Windows было нельзя, выпущенных журналов такого вида нет.

### D7. Стиль — путей хоста агента, а не формы строки

Сервер не угадывает стиль по виду `cwd` («есть буква диска — значит Windows»). Причины:
- на POSIX-агенте `C:\proj` превратился бы в настоящий путь `/c/proj` его машины. Это подмена смысла и сюрприз безопасности: клиент на другой машине указывал бы каталоги агента, сам того не зная;
- `cwd` в ACP — каталог там, где работает агент (или клиент, если `fs/*` идут через клиента; это тот же хост для stdio и встроенного режима).

Хосты:
- `apps/codelab_agent` — `localHostPaths`;
- `codelab_embedded`:
  - `EmbeddedAgentConfig.hostPaths` в web-безопасном бареле, по умолчанию `HostPaths.posix` — web-профиль работает с `MemoryExecutionEnv` в путях ядра;
  - `localEmbeddedAgentOpener` (`io.dart`) и `scriptedEmbeddedAgentOpener` (`testing.dart`) — `localHostPaths`, потому что сценарный открыватель работает с настоящим `LocalExecutionEnv`.

`localHostPaths` — верхнеуровневая константа-геттер в `codelab_agent_io` (`io.Platform.isWindows ? HostPaths.windows : HostPaths.posix`). Отдельный класс не нужен.

**Один стиль на хост.** Стиль задаётся в нескольких местах: `AcpServerConfig.hostPaths` (сервер), `LocalExecutionEnv(hostPaths:)` (базовое окружение и фабрики `localEnv`/`localListing`), `StdioMcpTransportFactory(hostPaths:)`, `agentConfigPathsFor(hostPaths:)`; с этапа 2 — `FileConfigSource(hostPaths:)`, `ConfigLoader`, `ProjectFilesLoader` (задачи 4.4, 4.8, 4.10). Если они разойдутся (сервер — `windows`, окружение — `posix`), сервер передаст ядру `/c/proj`, а окружение отдаст его `dart:io` как `\c\proj`. Поэтому хост берёт значение один раз (`final hostPaths = localHostPaths;` в `AgentHost.build`, в `localEmbeddedAgentOpener` и `scriptedEmbeddedAgentOpener`) и передаёт этот экземпляр во все места явно, а не полагается на умолчания параметров.

`ConfigLoader` и `FileConfigSource` (исправлено по ревью этапа 2). Первая реализация 4.4 давала `FileConfigSource` параметр `hostPaths`, но загрузчик по умолчанию создавала без стиля (`loader ?? ConfigLoader()`), то есть с `localHostPaths`: стиль `trusted_projects`, `projectRoot` и `--config` загрузчика мог разойтись со стилем источника, а тест со швом `HostPaths.windows` проверял бы перевод `cwd` в одном стиле и загрузку в другом. Фактическое состояние после исправления:
- `ConfigLoader` получает стиль хоста явно (`ConfigLoader(hostPaths:)`), и все его проверки путей хоста (`trusted_projects`, корень проекта, `--config`, `CODELAB_CONFIG`) идут в этом стиле;
- `FileConfigSource` создаёт загрузчик по умолчанию с тем же экземпляром стиля, что получил сам (`loader ?? ConfigLoader(hostPaths: _hostPaths)`); переданный снаружи загрузчик (шов теста) — ответственность вызывающего;
- хосты передают в `FileConfigSource` тот же экземпляр, что в сервер и окружение (выше). Тест хоста (бинаря и открывателей) проверяет, что `AcpServerConfig.hostPaths` и `hostPaths` базового окружения и окружения сессии из фабрики — один и тот же вариант (`identical`).

**Шов теста `onAssembled`.** У бинаря проверить «один экземпляр» можно по объектам `AgentHost`. Открыватели встроенного агента (`localEmbeddedAgentOpener`, `scriptedEmbeddedAgentOpener`) отдают наружу только `EmbeddedAgent`, а `EmbeddedHostServices` (базовое окружение, фабрика `localEnv`) уходят внутрь `createEmbeddedAgent` и снаружи не видны. Поэтому у открывателей есть необязательный параметр `onAssembled(EmbeddedAgentConfig, EmbeddedHostServices)`: открыватель вызывает его один раз, после сборки конфигурации и служб и до `createEmbeddedAgent`. Шов допустим при условиях:
- только наблюдение: колбэк ничего не возвращает и не подменяет службы, поведение открывателя от его наличия не зависит;
- предназначен только для теста «один стиль путей у сервера и окружения» (spec embedded-agent); doc-комментарий параметра называет его швом теста, рабочий код (app, CLI) его не передаёт. Пометка `@visibleForTesting` к параметру функции не применяется, поэтому правило закрепляет doc-комментарий и ревью;
- исключение колбэка обрабатывается тем же `catch` открывателя, что и сбой сборки: ресурсы закрываются.

Альтернативы — геттеры служб у `EmbeddedAgent` (расширение публичного API ради теста) или фабрика служб параметром (подмена, а не наблюдение) — отклонены: обе шире задачи.

Агент и клиент на разных ОС (`serve --ws`) этим не решаются и не ломаются: `cwd` проверяется по ОС агента.

### D8. Клиент — отдельный change `unify-client-host-paths`

Решение Q5. Правка клиента вынесена в change `unify-client-host-paths`: `relativeToRoot` и `ToolRowFormatter._relative` в `codelab_client_core`, `path` в kit, `kitAllowlist`, правило сторожа для kit и приёмка отображения путей в desktop и CLI. Там же записано, почему стиль места вызова берётся по форме `cwd` сессии, хотя D7 угадывание на агенте запрещает.

Связь с этим change: клиенту нужны исходящие пути в форме хоста (D6), поэтому тот change идёт после этапа 1. Пока его нет, на Windows строка инструмента покажет абсолютный путь `C:\proj\…` вместо относительного. Это только отображение: containment и открытие файла от него не зависят.

### D9. Тесты и падения на Windows

- **Таблица.** `packages/dart/codelab_agent_core/test/env/host_paths_cases.dart` — одна таблица `(стиль, метод, вход, ожидание)` по D3: оба стиля, регистр диска, `/` и `\`, UNC, префиксы устройств (`\\?\`, `\\.\`, `//?/`, `\\?` без хвоста), `\??\C:\x`, `Ä:\x`, `..`, `C:demo`, `/foo` и `/c/proj` на Windows, `C:\proj` на POSIX; недопустимые сегменты для `toCore` и `toHost` (`\` внутри сегмента, `:`, завершающие точка и пробел, зарезервированные имена с расширением и без); разбор результата ОС `toCoreResolved`. Таблица гоняется в `host_paths_test.dart` вместе со свойством круга. Это чистые функции, поэтому тест одинаков на Linux (CI) и на Windows.
- **Сервер.** Тесты с `hostPaths: HostPaths.windows`, fake runtime и `MemoryExecutionEnv` в путях ядра (`/c/proj`) идут на Linux: перевод на границе не зависит от ОС процесса.
- **Сквозной тест.** `codelab_embedded/test/host_paths_session_test.dart` создаёт сессию сценарного открывателя во `Directory.systemTemp.createTempSync()` с `cwd` в форме ОС. Сценарий: `read` и `write` относительного пути, ответ `session/list`, путь в `ToolCallLocation`. На Linux тест проверяет, что POSIX не сломан, на Windows — всю цепочку. Тестов с `@TestOn('windows')` минимум: только там, где нужен настоящий `dart:io` Windows (`realpath` диска, `trusted_projects` в `ConfigLoader`).
- **Что проверяется на Linux, а что — только на хосте Windows.** Джоба Windows в CI нет (Q4), поэтому каждое защитное решение этого change вынесено в чистую функцию и проверяется таблицей на Linux:
  - `toCore`, `toHost`, `toCoreResolved` и свойство круга (D3) — `host_paths_test.dart`;
  - отказ при ошибке `realpath` — `bounded_env_test.dart` и `host_paths_server_test.dart` с фейковым `PathResolver` (D6);
  - выбор формы пути PERM-11 «каноническая → лексическая → `ConfigUsageException`» — `agent_config_paths_test.dart` с `HostPaths.windows`;
  - порядок шагов доверия (`toCore` до диска) — `canonicalTrustedEntry` с фейковым `resolve`, который записывает вызовы («Доверие: порядок перевода»);
  - `isAbsolutePath` и `samePath` ядра — `key_path_test.dart`;
  - перевод `cwd` в `loadForProject` — `FileConfigSource` с `HostPaths.windows` и фейковым `ConfigLoader`, который записывает `cwd`;
  - буква диска исходящих путей (D14) и отказ непредставимого пути до запроса клиенту — тесты сервера с `HostPaths.windows`;
  - отказ `LocalExecutionEnv` до обращения к диску — `local_execution_env_test.dart` с `HostPaths.windows` и `IOOverrides`;
  - остановка подъёма к репозиторию на корне диска — `projectLevels` с `HostPaths.windows` и фейковым `typeOf`;
  - вид цели ссылки проектного слоя (`absolute`, `relative`, `unsupported`) — таблица `linkTargetKind` с `HostPaths.windows` и `HostPaths.posix` (D6, «Цель ссылки проектного слоя»);
  - отказ читать абсолютный корень навыков, который `toCore` отверг (`/c/skills` на Windows), — план корней `ProjectFilesLoader` с `HostPaths.windows` (D6, «Чтение абсолютного корня, который `toCore` отверг»).

  Только на хосте Windows проверяется то, что зависит от настоящего `dart:io` и Win32: какую форму возвращает `resolveSymbolicLinks` (`\\?\`, UNC для подключённого диска, раскрытие junction и коротких имён 8.3), что `cmd.exe` и `File` делают с путём на самом деле (`nul.txt`, завершающая точка), `Directory.current.path` в UNC-каталоге и чтение `trusted_projects` по существующим каталогам (`config_loader_windows_test.dart`, `@TestOn('windows')`). Эти проверки — **подтверждение** допущений о Win32 (Risks), а не единственная защита: если `resolveSymbolicLinks` вернёт непредусмотренную форму, `toCoreResolved` её отклонит, и сработает отказ D6 «Ошибка `realpath`». Их проводят сквозной тест 3.3 на Windows, `@TestOn('windows')`-тесты и ручная приёмка 4.12.
- **Связь с существующими падениями.** По отчёту пользователя на Windows падают 75 тестов `codelab_agent_io/test/project` и 79 conformance `codelab_agent_acp` (`cwd does not exist: …`). Часть из них — этот класс багов: `cwd` в форме хоста в ядре, `home` вне корня. Они должны уйти после этапов 1–2. Другая часть — собственные допущения тестов (`'$dir/x'`, `/tmp`, `sh -c`, `chmod`). Change снимает базовую линию на Windows до этапа 1, после этапа 1 и после этапа 2 (задачи 0.2, 3.7, 4.11) и называет оставшиеся категории с числами. Чинить их в этом change не нужно, если они не про пути на границе. Джоб Windows в CI и починка тестов с допущениями POSIX — отдельный будущий change (решение Q4).

### D10. Наблюдаемость

- Отказ `cwd` — лог `acp.cwd.rejected` уровня `info` с `method`, `request_id` (id JSON-RPC запроса; `_onRequest` передаёт его в `_checkCwd` и `_sessionList`) и `reason` (имя `HostPathRejection` или `realpath`, если не удался `realpath` существующего `cwd`). Сам путь в лог не пишется: это непроверенная строка клиента, которую агент отверг (имя сервера UNC, имя пользователя `C:\Users\<имя>`, управляющие символы), а для диагностики хватает причины и `request_id`.
- Непредставимый исходящий путь — `acp.path.unrepresentable` уровня `warning` с `field` (`SessionInfo.cwd`, `ToolCallLocation.path`, `Diff.path`, `fs/read_text_file.path`, `fs/write_text_file.path`, `terminal/create.cwd`, поле расширения) и `session_id`, без пути. Это же событие пишет `AcpClientExecutionEnv`, когда отказывает до запроса клиенту: у него есть `session_id` своей сессии.
- **Исключение для уже существующих событий.** `acp.session.project_config_invalid` (`agent_server.dart`), `config.session.project`, `config.session.restart_pending` и `config.session.outside_root` (`agent_runtime.dart`) пишут `cwd` сессии целиком; change их не меняет (`AGENTS.md` §19). Разница с новыми событиями — в происхождении строки: там `cwd` уже принят и переведён, он — идентификатор корреляции сессии (§16), а в `acp.cwd.rejected` — отвергнутый ввод. После change `cwd` событий рантайма на Windows — в форме ядра (`/c/Users/x/proj`), а `acp.session.project_config_invalid` — по-прежнему `cwd` запроса (форма хоста). Маскирование имени пользователя в путях логов — общий вопрос наблюдаемости, а не путей хоста; он остаётся за пределами change.

### D11. Пакеты, направление зависимостей, сторож, граф

- **Схема ADR-0002 не меняется:** `codelab_agent_core` (core), `codelab_agent_io` (io), `codelab_agent_acp` (acp), мосты `codelab_setup` и `codelab_embedded`. Клиентские пакеты в этом change не меняются.
- **Направление прежнее:** acp → core, io → core, мосты → agent_*. Новых рёбер между пакетами монорепо нет.
- **Сторож:**
  - `coreAllowlist` += `path`;
  - в `rules.dart` — одно правило `package:path/` с `exclude` для ядра;
  - spec workspace-architecture — MODIFIED;
  - kit — в `unify-client-host-paths`.
- **Граф `README.md`** не меняется: внешние пакеты на нём не показаны.
- **Web-безопасность:** `codelab_agent_core`, `codelab_agent_acp` и основной барель `codelab_embedded` остаются без `dart:io`. `path` web-безопасен. После этапа 1 запускается `melos run web-compile`.

### D12. Внешний ориентир: публичная документация Claude Code

Источник — публичная документация Claude Code (`code.claude.com/docs`), не его код: реализация закрыта, и ниже только то, что в документации написано. Страницы `errors.md`, `settings-reference.md` и часть `troubleshoot-install.md` при сверке прочитаны не полностью.

Что совпадает с решениями этого change:
- **Сравнение путей в POSIX-форме.** Правила разрешений на Windows нормализуют путь перед сопоставлением: `C:\Users\alice` → `/c/Users/alice` (`permissions.md`, «How path patterns match»). Это та же форма, что `toCore` (D1, D3), и довод за POSIX-инвариант ядра: сравнение и containment выполняются в одной форме, а не в формате хоста.
- **UNC не принимается как рабочий каталог.** Документация запрещает добавлять `\\server\share` (хост может получить учётные данные) и советует подключить шару к букве диска (`--add-dir Z:\`); чтение по UNC требует отдельного разрешения, которое не снимают ни allow-правила, ни hooks, ни auto mode (`permissions.md`, «Working directories», «Network paths»). Это довод за Q1: отклонять UNC в этом change, а не поддерживать его.

Что у Claude Code строже, чем в этом change, и вынесено за его рамки:
- **Симлинки и junction.** Проверяются и запрошенный путь, и файл, на который он указывает, включая directory junction на Windows: allow срабатывает, только если подходят оба пути, deny — если подходит любой (`permissions.md`, «Symlinks»). `BoundedEnv` проверяет только реальный путь (§4.4 документа ядра). Усиление containment — отдельный change, к границе путей хоста оно не относится.

Где документация молчит, ориентира нет, решения остаются собственными (D3, D4):
- принимаемые формы путей файловых инструментов и требование абсолютных путей;
- перевод путей между формами Windows и POSIX в Bash-инструменте;
- регистр диска и символов, поведение `..` в правилах;
- выбор начального `cwd` процесса оболочки на Windows.

### D13. Внешний ориентир: открытый проект OpenCode

Источник — исходный код `sst/opencode` (HEAD `1de8c049`, 2026-12-01), прочитанный субагентом; код не запускался, наш автор его построчно не перепроверял. Код проекта не копируется (`AGENTS.md` §5): берутся только идеи. Если реализация позже близко воспроизведёт его алгоритм, источник указывается в комментарии и добавляется запись в `THIRD_PARTY_NOTICES.md`.

Как решено там:
- **Нет единого внутреннего вида.** Работают нативные пути хоста через `node:path`; мост `FSUtil.windowsPath` односторонний, только на входе: переписывает `/c/x`, `/cygdrive/c/x`, `/mnt/c/x` в `C:/x`, буква диска — заглавная. Ветки `process.platform === "win32"` разбросаны по десяткам мест.
- **Containment лексический:** `FSUtil.contains` через `path.relative` с отказом на `..` и на абсолютный результат; регистр сравнивает `path.win32.relative`. Выход за cwd и проект — запрос разрешения `external_directory`. `realpath` проверяется только при чтении файла по HTTP API; в остальных инструментах нет.
- **Оболочка** на Windows: `pwsh`, `powershell`, Git Bash, `cmd.exe`; `cygpath` нет, пути между формами в командах не переводятся.
- **Модель видит нативный путь хоста** (`Working directory: C:\…`).
- **UNC** разбирается `path.win32` и не отклоняется; `\\?\` не обрабатывается; диск без корня (`C:sub`) отклоняется.

Сравнение с решениями этого change:

| | OpenCode | этот change |
|---|---|---|
| Внутренний вид | нативный путь хоста | POSIX `/c/proj` (D1, D3) |
| Перевод | односторонний, на входе | двусторонний, один модуль |
| Ветвление по ОС | `win32` во многих местах | только в `HostPaths` |
| UNC и `\\?\` | UNC принимается | отклоняются (решение Q1) |
| Регистр диска | повышается | понижается, сегменты не меняются (D4) |
| Что видит модель | `C:\proj` | `/c/proj` (решение Q3) |

Что совпадает с нашими решениями: отказ на `C:sub` (`driveRelative`, D3). Что ценно как идея: `contains` через `relative` с проверкой `..` и абсолютного результата; в нашем ядре эту роль уже играет `isInside` по сегментам (D5), поэтому замены не требуется. Хостовые защиты — `realpath` в `BoundedEnv` (§4.4) и сохранение регистра сегментов (D4) — в этом change уже есть и из OpenCode не заимствуются.

Расхождения сознательные: единая граница вместо ветвления по ОС и отказ от UNC. Не проверено: что `write` и `edit` OpenCode делают с путями (субагент их детально не читал).

### D14. Буква диска исходящих путей под корнем сессии

Проблема. `toHost` всегда выдаёт заглавную букву диска (`/c/a/b` → `C:\a\b`). Клиентская проверка containment `fs/*` (`codelab_client_acp/lib/src/domain/fs_access.dart`, `resolveWithinWorkingDirectory`) нормализует разделители `package:path`, но сравнивает строки с учётом регистра (`startsWith`). Клиент, открывший сессию с `cwd` `c:\proj`, получил бы `fs/write_text_file` с `C:\proj\a.dart` и отказал бы как пути вне рабочей папки. То же со строкой инструмента и переходом к месту вызова: клиент сравнивает пути со своим `cwd`.

Решение. Сервер запоминает для каждой сессии **корень сессии в форме хоста** — `toHost(cwd ядра)`, в котором буква диска взята в том регистре, в каком её прислал клиент в `cwd` запроса, открывшего сессию (`session/new` или `session/load`). Остальные части корня — как у `toHost`: разделители `\`, `.` и `..` вычислены, завершающий разделитель снят, регистр сегментов сохранён `toCore` (D4). Исходящий путь ядра `c`:
- `toHost(c) == null` — непредставим, правило D6 (отказ или «как есть» с логом). Проверка сегментов не обходится;
- `c` внутри корня сессии по сегментам (`isInside`) — `toHost(c)`, у которого буква диска заменена буквой корня сессии. Это то же, что «корень сессии + `\` + остаток», без отдельной склейки строк;
- иначе — `toHost(c)` без изменений (заглавная буква).

На POSIX-хосте `toHost` тождественен, правило ничего не меняет.

Где действует:
- `ToolCallLocation.path`, `Diff.path` (`session/update`, `session/request_permission`, повтор истории `session/load`) — корень сессии, к которой относится событие;
- `AcpClientExecutionEnv` (`fs/*` `path`, `terminal/create` `cwd`) — корень его сессии. Пути вне корня сессии клиент отклонит и так, но буква у них заглавная;
- `SessionInfo.cwd` в `session/list` — если в запросе есть `cwd` и путь ядра сессии совпадает с переведённым `cwd` запроса, отдаётся корень в форме запроса (буква запроса); иначе — `toHost`. Так «Две записи одной папки» (`C:\proj` и `c:/proj/`) обе возвращаются как `C:\proj` при запросе `C:\proj`;
- расширения `_codelab/*` — по корню сессии, если поле относится к сессии; иначе `toHost`.

Круг сохраняется: `toCore` приводит букву к нижнему регистру, поэтому `toCore(исходящий путь) == c` для любой буквы. Клиентский change `unify-client-host-paths` сравнивает пути `p.windows` без учёта регистра и от регистра буквы не зависит; правило D14 нужно для проверки containment `fs/*` в `codelab_client_acp`, которую тот change не меняет.

Владелец значения — мост сессии (`_wire`/`SessionBridge` в `codelab_agent_acp`): корень вычисляется один раз при `session/new` или `session/load`, а исходящие пути сессии переводит одна функция пакета, которую вызывают проекция, шлюз разрешений, повтор истории и `AcpClientExecutionEnv`. Нового публичного API нет. Для этого не нужен «запомненный исходный текст» `cwd`: хранится только буква, остальное восстанавливает `toHost`. Поэтому `C:\a\.\b` от клиента даёт корень `C:\a\b`, а не неприведённую строку с `.`.

Альтернативы:
- **Сравнивать без учёта регистра на клиенте.** Требует правки `codelab_client_acp` (зона клиента) и не помогает сторонним ACP-клиентам, которые сравнивают строки как есть. Отклонено.
- **`toHost` с нижним регистром буквы.** Ломает клиентов, приславших `C:\…` (самый частый случай: desktop, `Directory.current.path`). Отклонено.
- **Хранить исходную строку `cwd` и склеивать «исходный cwd + остаток».** Сохраняет неприведённые `.`, `..` и смешанные разделители клиента в каждом исходящем пути и требует второй проверки сегментов для склейки. Хранение одной буквы даёт тот же результат для проверки клиента. Отклонено.

## Risks / Trade-offs

- **[Ослабление containment]** → Вход отклоняется, если перевод неоднозначен (UNC, `\\?\`, `/foo`, `C:demo`, недопустимый сегмент). Регистр сегментов сохраняется, поэтому `BoundedEnv` сравнивает строже, а не мягче (D4). Таблица `BoundedEnv` с путями `/c/…` уже есть в spec agent-execution-env («Пути Windows после приведения») и остаётся.
- **[Сегмент пути ядра, который Win32 читает иначе]** → `a\..\..\x`, `x.`, `f:s`, `nul.txt`: ядро сравнивает их как одно имя внутри корня, а Win32 — как подъём за корень, другой файл, поток или устройство. Без правила D3 запись нового файла вышла бы за корень сессии, а запись `.codelab\config.local.yaml` или `config.local.yaml.` обошла бы PERM-11. `toHost` отказывает, `LocalExecutionEnv` возвращает `unsupported` до диска (D3, D6). Модель может получить отказ вместо запроса разрешения на такой путь; это ошибка инструмента, а не обход.
- **[`resolveSymbolicLinks` на Windows вернёт `\\?\…` или UNC]** → `toCoreResolved` снимает только `\\?\` перед буквой диска, UNC и тома без буквы отклоняет (D3). `LocalExecutionEnv.realpath` тогда — `Err(unsupported)`. Сегодня `_Guard._resolve` и `_checkCwd` при ошибке `realpath` существующего пути откатываются к лексическому пути, и это стало бы fail-open: junction внутри корня на UNC прошёл бы как путь внутри корня. Поэтому change меняет `_Guard._resolve` (ошибка `realpath` после успешного `stat` → `outsideWorkspace`) и `_checkCwd` (ошибка `realpath` существующего `cwd` → `-32602`), а PERM-11 при отказе канонической формы держит лексическую (D6, «Ошибка `realpath`»). Цена: проект на подключённом сетевом диске (`Z:\proj` → UNC) на Windows не открывается, пока нет поддержки UNC (Q1). Гонка «файл удалён между `stat` и `realpath`» тоже даёт отказ — безопасная сторона. Поведение Dart на junction, подключённых дисках и томах без буквы проверяет ручная приёмка (задача 4.12).
- **[Доверие начнёт работать]** → После этапа 2 `trusted_projects` на Windows станут совпадать: из «никогда не доверен» (fail-closed) проект перейдёт в «доверен, если записан». Это задуманное поведение §15.3, но оно расширяет права проектной конфигурации. Сценарий spec проверяет совпадение по каноническим путям ядра и несовпадение соседнего каталога `C:\proj_evil`.
- **[Доверие по строке, которая не абсолютна]** → Сегодня `C:work`, `\work`, `\\?\C:\proj` на Windows и относительный `proj` на POSIX становятся доверенными, если такой каталог существует: загрузчик раскрывает их от состояния процесса до проверки. Порядок «`toCore` до диска» (D6, «Доверие: порядок перевода») это закрывает, а сужение `isAbsolutePath` ядра — вторая линия. Наблюдаемое изменение на POSIX: относительный элемент `trusted_projects` существующего каталога теперь — проблема `expected an absolute path`, как и обещает spec.
- **[Проектный слой папки читается не оттуда]** → `loadForProject` получал путь ядра и отдавал его `dart:io`; на Windows проектный `permissions.deny` терялся. После change путь переводится `toHost`, а непредставимый — отказ сессии, а не пустой слой (D6, «Форма `cwd` загрузчика конфигурации»).
- **[Регистр буквы диска]** → Клиент сравнивает пути `fs/*` с учётом регистра; исходящий путь под корнем сессии берёт букву из `cwd` клиента (D14). Пути вне корня — заглавная буква; клиент их отклонит и так.
- **[`skillsListEdit` в desktop без стиля хоста]** → Умолчание `HostPaths.posix` у `skillsListEdit` — осознанное временное решение этапа 2 (D6, «`skillsListEdit`: необязательный стиль»). На Windows desktop отказывает в согласии на абсолютный `skills.extra_roots` (`C:\skills`) как на относительный: fail-closed, но функциональный пробел. Исправление — `unify-client-host-paths` (экспорт стиля мостом, вызов desktop со стилем).
- **[Цель ссылки проектного слоя]** → До change цель `/foo`/`\foo` на Windows была абсолютной; простой перевод на `toCore` сделал бы её `rootRelative` и приклеил к `.codelab` — загрузчик проверил бы и прочитал, а писатель записал бы не тот файл, который откроет ОС. `Link.targetSync` к тому же отдаёт UNC-цель как `UNC\server\share\x`, а цель на томе без буквы — как `Volume{guid}\x`. Решение — fail-closed: `linkTargetKind` даёт `unsupported` для `rootRelative`, `driveRelative`, `unc`, `device`, `invalidSegment`, `UNC\…` и `Volume{…}\…`, и слой отклоняется `ConfigLinkException` (D6, «Цель ссылки проектного слоя»). Цена: ложный отказ относительной ссылки в каталог `UNC` или `Volume{…}` и отказ ссылки с целью от корня текущего диска, которая раньше читалась (обход — цель с буквой диска).
- **[Абсолютный корень навыков в форме ядра на Windows]** → `/c/skills` в `skills.extra_roots` — `rootRelative`, но строка совпадает с путём ядра; без правки план корней прочитал бы `C:\skills`. Такой корень не читается, диагностика `unresolved_root` (D6, «Чтение абсолютного корня, который `toCore` отверг»).
- **[Ошибка `resolve` в `trusted_projects`]** → Любая ошибка раскрытия ссылок оставляет элемент лексическим путём ядра, а не отбрасывает его. Доверие этим не расширяется: канонический `cwd` сессии совпадает с лексической строкой, только если каталог и есть этот путь без ссылок (D6, «Лексический путь при ошибке `resolve` — осознанно терпимо»).
- **[Хост забыл `hostPaths`]** → Умолчание `posix` даёт `-32602` на Windows (D6), ошибка видна сразу. Расхождение стилей между сервером и окружением исключает один экземпляр на хост и тест хоста (D7, «Один стиль на хост»).
- **[Запуск из UNC-каталога]** → Хост проверяет свой каталог до сборки и завершается кодом `64` с причиной (D6, «Рабочий каталог хоста»), а не `ArgumentError` без диагностики.
- **[Модель видит `/c/proj`, а оболочка — `cmd.exe`]** → Команды `exec` с путями ядра на Windows могут не работать. Это не регресс этапа: сейчас файловые инструменты, по-видимому, не работают вовсе (Why). Временно принято (решение Q3), решение — отдельный будущий change.
- **[Race, отмена, поздние события]** → Перевод — синхронная чистая функция на входе запроса и при проекции. Новых подписок, таймеров и состояний нет. Отказ `cwd` происходит до `createSession`, сессия не создаётся, поэтому поздних событий нет. `AcpClientExecutionEnv` с непредставимым путём не отправляет запрос, и ждать ответа или отменять нечего.
- **[Forward compatibility ACP]** → Методы, поля и коды не добавляются. `-32602` уже используется для `cwd`, добавляются только тексты сообщений: UNC и устройства, недопустимый сегмент, неразрешимый `realpath` (D6). Регистр буквы диска (D14) — выбор представления абсолютного пути, который ACP не регламентирует (`01-Overview.md` требует только абсолютность).
- **[Пересечение дельт с `align-cross-cutting-specs`]** → Тот change тоже меняет (MODIFIED) требование «Автоматический сторож границ пакетов» и переписывает его структуру. Тот change, что архивируется вторым, переносит свои правки поверх текста первого (задача 7.4). Смысловых противоречий нет: этот change добавляет `path` в allowlist ядра и одно правило импорта. Третий change, который меняет то же требование, — `unify-client-host-paths` (allowlist и правило kit).
- **[Разница с `codelab_acp_protocol`]** → Протокол считает UNC абсолютным, агент на Windows его отклоняет. Это ограничение агента: оно записывается строкой §13.15, а протокольная проверка не меняется.

## Migration Plan

1. Этап 1 (ядро, сервер, `LocalExecutionEnv`, хосты) — одним PR: пока сервер не переводит `cwd`, удалять ветку `_hostAbsolute` нельзя.
2. Этап 2 — отдельным PR после этапа 1. Сужение `isAbsolutePath` ядра (D6, «Абсолютный путь внутри ядра») идёт в нём после перевода `trusted_projects` в `ConfigLoader`: раньше оно сделало бы `C:\proj` в `trusted_projects` на Windows проблемой конфига и не дало бы агенту стартовать.
3. Клиент — change `unify-client-host-paths`, после этапа 1, независимо от этапа 2.

Откат каждого этапа — revert PR. Формат данных не меняется, кроме слага журналов на Windows (D6).

## Принятые решения по открытым вопросам

Решения пользователя, 2026-12-01:

- **Q1. UNC и `\\?\` как `cwd` на Windows** — отклоняются в этом change: `-32602` с сообщением `cwd is not supported: UNC and device paths`, строка §13.15 (D3, D6; задачи 0.1, 7.4). Поддержка UNC — отдельный будущий change.
- **Q2. `/c/proj` как `cwd` на Windows-хосте** — отклоняется как `rootRelative` (D3; сценарий «Отказы cwd на Windows-хосте»).
- **Q3. Пути, которые видит модель** — временно принято: модель видит `/c/proj`, оболочка — `cmd.exe` (proposal, «Не входит»; Risks). Пути хоста для модели и вопрос оболочки — отдельный будущий change.
- **Q4. Windows в CI и тесты с допущениями POSIX** — в этом change не делаются. Остаются таблица кейсов путей на Linux (чистые функции, задача 1.3) и базовая линия на Windows (задачи 0.2, 3.7, 4.11). Джоб Windows и починка тестов — отдельный будущий change.
- **Q5. Клиент** — выделен в change `unify-client-host-paths`, который идёт после этапа 1 (D8). Туда ушли дельта `acp-client-kit`, `path` и `kitAllowlist` для kit, правило сторожа для kit, задачи клиента и приёмка отображения путей. Здесь остались ручная приёмка работы агента на Windows (задача 4.12) и базовая линия.
- **Q6. R5 change `add-agent-remote-exec`** — здесь не правится, его обновит исполнитель того change. При архивации пересечение проверяет задача 7.5.
