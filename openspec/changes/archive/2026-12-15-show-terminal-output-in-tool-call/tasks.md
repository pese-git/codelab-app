# Tasks — show-terminal-output-in-tool-call

## Исполнители

- `[client]` — `codelab_client_acp`, `codelab_client_io`, `codelab_client_core`, тест-страж `apps/codelab_cli` (разделы 1, 2, 3, 4; задачи 9.1, 9.2, 9.5, 9.6).
- `[protocol]` — фейки порта в `codelab_acp_testing` (задачи 1.3–1.4, 9.3–9.4).
- `[desktop]` — `packages/flutter/codelab_ui`, `apps/codelab_desktop` (раздел 5).
- `[agent]`, `[site]` — задач нет: агентская сторона и сайт не меняются (proposal.md «Не входит»; блок терминала у обычного `exec` — Q1 design.md).

Документацию без метки выполняет указанный в задаче исполнитель: `codelab-architect` (`docs/architecture/`) или `docs-writer` (продуктовые документы).

TDD (`packages/dart/codelab_agent_core/AGENTS.md` §2): красный тест — отдельная задача до кода; задача реализации ссылается на свой красный тест. Коммит красного теста — отдельно и только по просьбе пользователя. Тесты потоков детерминированные: `Completer`, управляемый `FakeTerminalProcessHandle`, `terminalOutputInterval: Duration.zero` или короткое окно и явная прокачка очереди; `Future.delayed` для синхронизации не используется (`docs/architecture/testing.md` §20). Тест, который зелёный с первого запуска, — тест-страж: это отмечается в задаче.

База: ветка начинается от `feature/add-background-jobs-terminal` (итерация 3 `add-background-jobs`); pull request в `develop` — только после merge итерации 3 (design.md «Зависимость от итерации 3»).

Порядок: 0 → 1 (порт) → 2 (ядро клиента) → 3 (kit) → 4 (CLI) и 5 (desktop) параллельно → 6 (документация) → 7 (проверки) → 8 (ревью) → 9 (ограниченное чтение хвоста, по замечанию ревью; после 9 — повторное ревью 8.1 по разделу 9).

## 0. Решения

- [x] 0.1 `codelab-architect`: получить от пользователя ответы на Q1–Q5 design.md; зафиксировать в design.md («Открытые вопросы» → решения). Без ответа на Q2 реализация берёт рекомендованные значения.

## 1. Порт `TerminalProcessHandle.changes`

- [x] 1.1 `[client]` Красный тест `packages/dart/codelab_client_io/test/platform/terminal_process_runner_changes_test.dart` на настоящем процессе: вывод в stdout и stderr и выход дают сигналы `changes`, после последнего `state` — `exited(exitCode: 0)`, поток закрыт; подписка после выхода сразу получает `done`. Ссылка: spec acp-terminal-client «Сигнал изменений terminal-процесса» (оба сценария), design.md D3.
- [x] 1.2 `[client]` Реализация 1.1: член `Stream<void> get changes` в `TerminalProcessHandle` (`packages/dart/codelab_client_acp/lib/src/domain/terminal_access.dart`, doc-комментарий по-русски: почему, для чего, как); `_IoTerminalProcessHandle` (`codelab_client_io/lib/src/platform/terminal_process_runner.dart`) — broadcast-контроллер, сигнал на порцию stdout/stderr и выход, закрытие после дочитывания; фейки тестов `codelab_client_acp/test/application/dispose_shutdown_test.dart`, `terminal_stale_response_test.dart`. Закрывает 1.1.
- [x] 1.3 `[protocol]` Красный тест `packages/dart/codelab_acp_testing/test/fake_terminal_process_runner_test.dart` (новый или существующий файл): `appendOutput` и `exit` у `FakeTerminalProcessHandle` дают сигнал `changes`, после `exit` поток закрыт. Ссылка: design.md D3, D5.
- [x] 1.4 `[protocol]` Реализация 1.3: `changes` у `FakeTerminalProcessHandle` (`lib/src/fake_terminal_process_runner.dart`); конформанс-раннер `lib/src/fixtures/client_conformance.dart` создаёт тот же класс и отдельной правки не требует. Закрывает 1.3.

## 2. Снимки вывода в ядре клиента `[client]` (`codelab_client_acp`)

- [x] 2.1 Красный тест `packages/dart/codelab_client_acp/test/application/terminal_output_test.dart` на `FakeAcpTransport` и `FakeTerminalProcessRunner`:
  - `terminal/create` создаёт снимок `running` с пустым текстом и публикует сессию сразу;
  - живой `tool_call_update` с блоком терминала записывает в `shownIn` пару `toolCallId → id хода` (раздел 10);
  - вывод обновляет `text`; выход — статус `exited` (код и сигнал) публикуется сразу;
  - `terminal/release` оставляет снимок с выводом и `released: true`, а `terminal/output` после release по-прежнему отвечает "unknown terminal";
  - хвост: 200 000 символов строками по 80 → текст ≤ 65 536 символов, начинается с начала строки, `truncated: true`; `truncated` адаптера переносится в снимок;
  - изменение снимка не меняет `turns` (тот же объект хода) и `status` сессии.
  Ссылка: spec acp-terminal-client «Снимок вывода встроенного терминала» («Вывод виден после release», «Хвост большого вывода»), design.md D1, D4, D6.
- [x] 2.2 Реализация 2.1: `TerminalOutput` (freezed, `lib/src/domain/`), `AcpSession.terminals` (`domain_models.dart`, `@Default({})`), снимки и подписки в `AcpClientApplication` (создание при регистрации в `terminal/create`, привязка в обработке живых `session/update`, обновление по `changes`, release); экспорт через барель. Закрывает 2.1.
- [x] 2.3 Красный тест привязки и поздних событий (тот же файл или `terminal_output_binding_test.dart`), принудительный порядок через `Completer`:
  - блок `terminal` в реплее `session/load` не привязывается; позже созданный терминал с тем же `terminalId` привязан только к новому вызову;
  - блок с неизвестным `terminalId` не создаёт снимок, лог `terminal.output.unbound` с `session_id` и `tool_call_id`, без `terminalId`;
  - Reconnect, пока процесс прежнего соединения выходит после `SIGTERM`, и новый терминал с тем же `terminalId`: выход старого процесса не меняет новый снимок;
  - release процесса, который не вышел к ответу (`kill()` вернулся, `state` ещё `running`): снимок получает `signal: SIGKILL` после выхода.
  Ссылка: spec acp-terminal-client «Привязка снимка терминала к вызову» (все сценарии), «Снимок вывода…» («Release процесса, игнорирующего SIGTERM»), design.md D4, D5.
- [x] 2.4 Реализация 2.3: проверка владельца снимка и поколения в обработчике сигнала, подписка до закрытия `changes` после release, запись `terminal.output.unbound`. Закрывает 2.3.
- [x] 2.5 Красный тест склейки и очистки (`terminal_output_limits_test.dart`):
  - три порции вывода внутри окна после первой публикации → одна публикация в конце окна со всеми порциями; выход внутри окна → публикация без ожидания;
  - `dispose` во время окна → публикаций после `dispose` нет;
  - 33 освобождённых терминала → 32 снимка, первого нет, `terminal.output.dropped` с `reason: limit`, `count: 1`;
  - `session/load` удаляет освобождённые снимки и снимает привязки живых;
  - Reconnect удаляет все снимки, `terminal.output.dropped` с `reason: connection_changed`; обрыв без Reconnect оставляет снимок со статусом выхода.
  Ссылка: spec acp-terminal-client «Склейка публикаций вывода терминала», «Пределы и очистка снимков терминала» (все сценарии), design.md D5, D6, D12.
- [x] 2.6 Реализация 2.5: параметр конструктора `terminalOutputInterval` (по умолчанию 100 мс), таймер окна на сессию, отмена при смене соединения и `dispose`; предел 32 и хвост 64 Ki — константы рядом с реестром; `terminal.output.dropped`. Закрывает 2.5.
- [x] 2.7 Тест conformance: дополнить проверку состояния `acp/tool-exec-terminal-embed` в `packages/dart/codelab_client_acp/test/fixtures/client_fixture_conformance_test.dart` (`_stateChecks`): снимок терминала `released`, текст `hi\n`, `exitCode: 0`, привязан к `call_1`. Тест-страж после 2.2. Ссылка: spec acp-terminal-client «Вывод виден после release».

## 3. Проекция в kit `[client]` (`codelab_client_core`)

- [x] 3.1 Красный тест `packages/dart/codelab_client_core/test/transcript/terminal_output_view_test.dart`: `ToolCallView.terminals` — `available` с `running`; `exited` с кодом и с сигналом после release; порядок блоков и один элемент на повторный `terminalId`; `content`, заменённый текстом, → `terminals` пуст, `textOutput` прежний; непривязанный снимок и отсутствующий снимок → `unavailable`. Ссылка: spec acp-client-kit «Вывод терминала в элементе вызова» (сценарии «Работающий терминал в вызове», «Завершённый и освобождённый терминал», «Блок убран заменой content», «Терминал недоступен»), design.md D2, D7.
- [x] 3.2 Реализация 3.1: `TerminalOutputView`, `TerminalStatusView` (freezed, `transcript_item.dart`, барель), поле `ToolCallView.terminals`, построение в `_callView` по `AcpSession.terminals`. Закрывает 3.1.
- [x] 3.3 Красный тест свойства: в `test/transcript/transcript_projector_terminals_test.dart` — последовательности снимков, где между изменениями ходов меняются только снимки терминалов; на каждом шаге инкрементальная проекция равна проекции с нуля; ход без терминалов не перепроецируется (тот же объект элемента). Ссылка: spec acp-client-kit «Свойство на изменениях терминала», «Инкрементальная проекция транскрипта», design.md D2.
- [x] 3.4 Реализация 3.3: проектор помнит снимки терминалов прошлого `apply` и перепроецирует ходы с изменившимися терминалами. Закрывает 3.3.
- [x] 3.5 Красный тест `test/transcript/terminal_text_test.dart`: CSI-цвет и OSC-заголовок удалены; `10%\r50%\r100%\ndone\n` → `100%\ndone\n`; `\r\n` → `\n`; `\b`; C0 (кроме `\t`, `\n`), DEL, C1; U+202E и U+2066–U+2069; незавершённая ESC-последовательность в конце. Ссылка: spec acp-client-kit «Очистка текста терминала» (все сценарии), design.md D8.
- [x] 3.6 Реализация 3.5: `terminalDisplayText` в `lib/src/transcript/terminal_text.dart`; проектор применяет её к тексту `available`. Закрывает 3.5.
- [x] 3.7 Красный тест `ClientWorkspace` (`test/workspace/terminal_output_workspace_test.dart`): изменение только снимков терминалов неактивной сессии без хода даёт новый `revision`, но не меняет `status`, `isUnread` и не вызывает запись `WorkspaceSnapshotStore`. Ссылка: spec acp-client-kit «Вывод фоновой сессии не делает её непрочитанной», design.md D7.
- [x] 3.8 Реализация 3.7 (если тест красный): правило `isUnread` и записи снимка восстановления не реагируют на изменения только `AcpSession.terminals`. Закрывает 3.7. Не потребовалась: 3.7 зелёный как страж.
- [x] 3.9 Тест conformance фонового сценария: дополнить существующую проверку состояния `acp/tool-exec-background-terminal` (итерация 3) в `packages/dart/codelab_client_acp/test/fixtures/client_fixture_conformance_test.dart` — у `call_1` `content` `[terminal, text]`, снимок терминала привязан к `call_1`, текст `ready\n`, `released: true`, статус `exited(signal: SIGTERM)` (фейк, `terminal/kill`). Красный до 2.2. Ссылка: spec acp-terminal-client «Вывод виден после release», design.md D10.
- [x] 3.10 Тест проекции на той же фикстуре в `packages/dart/codelab_client_core/test/transcript/terminal_output_view_test.dart` (или проверкой состояния kit, если корпус играется там): `ToolCallView.terminals` вызова `call_1` — один `available` со статусом `exited(signal: SIGTERM)` и текстом `ready\n`; строк ленты с `toolCallId` `call_1` — одна. Красный до 3.2. Ссылка: spec acp-client-kit «Завершённый и освобождённый терминал», agent-workbench-ui «Фоновая команда после завершения вызова», design.md D10.

## 4. CLI `[client]` (`apps/codelab_cli`)

- [x] 4.1 Тест-страж `apps/codelab_cli/test/render/terminal_renderer_test.dart` и TUI `test/tui/…/transcript_lines_test.dart` (существующие файлы): пять публикаций `SessionView`, где меняется только `ToolCallView.terminals` вызова `exec`, — REPL ничего не печатает, строки TUI не меняются. Ссылка: spec codelab-cli «Вывод терминала вызова в CLI», design.md D11.
- [x] 4.2 Реализация 4.1 — только если тест красный: печать строки вызова по изменению статуса, а не по любому изменению элемента. Закрывает 4.1. Не потребовалась: страж 4.1 зелёный.

## 5. Desktop `[desktop]`

- [x] 5.1 Красный виджет-тест `packages/flutter/codelab_ui/test/codelab_tool_call_terminal_test.dart`: `CodeLabToolCallRow` с `terminals` — свёрнутая строка с работающим терминалом показывает заголовок и три последние строки; со вышедшим — ничего, но строка раскрываемая; раскрытая — заголовок, пометка обрезки и весь текст в блоке не выше 16 строк, прокрутка у конца, после прокрутки вверх новый текст её не сбрасывает; заголовок `unavailable`. Ссылка: spec agent-workbench-ui «Вывод терминала в строке вызова», design.md D9.
- [x] 5.2 Реализация 5.1: `CodeLabToolCallTerminal` (данные), `CodeLabToolCallRow.terminals`, `isExpandable`, отрисовка в `CodeLabToolCallTile`; экспорт через барель `organisms.dart`; превью в `codelab_organism_previews.dart`, если там есть строки вызова. Закрывает 5.1.
- [x] 5.3 Красный тест маппера `apps/codelab_desktop/test/features/workbench/application/ui_mappers_test.dart` и `ui_mappers_l10n_test.dart`: `TerminalOutputView` → `CodeLabToolCallTerminal` — «Running», «Exited with code 2», «Terminated by SIGTERM», «Output unavailable», «Earlier output omitted» (en и ru), деление текста на строки без хвостовой пустой строки. Ссылка: spec agent-workbench-ui «Вывод терминала в строке вызова», design.md D9.
- [x] 5.4 Реализация 5.3: маппер `ui_mappers.dart`, строки в `apps/codelab_desktop/lib/l10n/app_en.arb` и `app_ru.arb` по `docs/architecture/l10n-glossary.md`, генерация локализации. Закрывает 5.3.
- [x] 5.5 Красный виджет-тест ленты `apps/codelab_desktop/test/features/workbench/application/transcript_rows_test.dart` (или рядом): через фейковый бэкенд — живой вывод обновляет ту же строку без новых строк ленты и без смены тега; вызов `completed` с работающим терминалом (фоновый `exec`) — одна строка «Done» с блоком «Running»; загруженная сессия с блоком терминала — «Output unavailable». Ссылка: spec agent-workbench-ui сценарии «Живой вывод команды», «Код выхода после release», «Фоновая команда после завершения вызова», «Терминал загруженной сессии»; design.md D9, D10.
- [x] 5.6 Реализация 5.5 (проводка, если тест красный). Закрывает 5.5.
- [ ] 5.7 Ручная проверка исполнителем: desktop с профилем stdio `codelab-agent serve --stdio` (без `--local-exec`), промпт с командой вида `for i in 1 2 3 4 5; do echo step $i; sleep 1; done` — строки появляются по мере вывода; команда с цветом (`ls --color=always` или `printf '\033[31mred\033[0m\n'`) — без мусора; `exit 2` — код выхода, пока блок в `content`. Фоновый сценарий (итерация 3): с `jobs.enabled: true` промпт, запускающий `exec` с `run_in_background: true` долгой командой с выводом (например, `for i in $(seq 1 30); do echo tick $i; sleep 1; done`) — одна строка вызова с тегом «Done», под ней блок «Running», хвост обновляется после завершения хода; затем просьба остановить задачу (`job_kill`) — блок «Terminated by SIGTERM» (или код выхода), вывод остаётся; дублей строки нет. Результат — в описании pull request.
  **Перенос (2026-12-15, решение пользователя):** задача остаётся открытой и переносится в ручную приёмку ближайшей ветки `release/<version>` (корневой `AGENTS.md` §21–§22): change архивирован без неё, сценарии выше выполняются как есть и дополняются потоком вывода фоновой задачи change `stream-background-job-output` (итерации 1 и 2, PR #632, #633), результат — в описании pull request `release/<version>` → `master`. Отдельного чек-листа ручной приёмки выпуска в `docs/` нет, поэтому перенос записан только здесь.

## 6. Документация

- [x] 6.1 `codelab-architect`: `docs/architecture/streaming.md` §12 (снимки терминалов: владелец `AcpClientApplication`, время жизни, очистка), §13 (лимиты 64 Ki символов и 32 снимка), §15 (склейка 100 мс в ядре клиента); `docs/architecture/observability.md` — события `terminal.output.unbound`, `terminal.output.dropped`. Ссылка: design.md D5, D6, D12.
- [x] 6.2 `docs-writer` по `.claude/skills/codelab-docs/SKILL.md`:
  - `packages/dart/codelab_client_acp/README.md` и `doc/03-agent-requests-fs-terminal.md` — снимок вывода, `AcpSession.terminals`, порт `changes`, `terminalOutputInterval`;
  - `packages/dart/codelab_client_io/README.md` (и `doc/`, если описан `IoTerminalProcessRunner`) — `changes`;
  - `packages/dart/codelab_acp_testing/doc/` — `changes` у фейка;
  - `packages/dart/codelab_client_core/doc/07-transcript.md` — `ToolCallView.terminals`, `TerminalOutputView`, очистка текста;
  - `packages/flutter/codelab_ui/README.md` — `CodeLabToolCallTerminal`, если таблица виджетов перечисляет данные строки;
  - `apps/codelab_desktop/doc/user/03-conversation.md` — вывод команды в строке вызова, «Output unavailable», почему у обычного `exec` Dart-агента после завершения остаётся текст результата (Q1).

## 7. Проверки (`AGENTS.md` §21, только затронутое)

- [x] 7.1 `fvm dart format --set-exit-if-changed` изменённых файлов; `fvm dart run build_runner build --delete-conflicting-outputs` в `codelab_client_acp` и `codelab_client_core` после изменения freezed-моделей.
- [x] 7.2 `fvm dart analyze` в `codelab_client_acp`, `codelab_client_io`, `codelab_client_core`, `codelab_acp_testing`, `apps/codelab_cli`; `fvm flutter analyze` в `packages/flutter/codelab_ui`, `apps/codelab_desktop` (изменён public API `codelab_client_acp` и `codelab_client_core` — анализируются и зависимые).
- [x] 7.3 Тесты: `fvm dart test` в `codelab_client_acp`, `codelab_client_io`, `codelab_client_core`, `codelab_acp_testing`, `apps/codelab_cli`; `fvm flutter test` в `codelab_ui`, `apps/codelab_desktop`.
- [x] 7.4 Скрипты Melos: `conformance:client` (клиентский ACP-слой и фейки); `protocol-conformance` (изменён `codelab_acp_testing`); `conformance:embedded` и `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent` (изменён клиентский слой, через который работает CLI); `web-compile` (`codelab_client_acp`, `codelab_client_core`); `l10n:check` (ARB desktop); `guard` — только если изменились `pubspec.yaml` или импорты между пакетами (не ожидается).
- [x] 7.5 `openspec validate show-terminal-output-in-tool-call --strict`.

## 8. Ревью

- [x] 8.1 `/codelab-review show-terminal-output-in-tool-call`: `architecture-reviewer` (границы, слои, проектор, D1–D11) и `acp-safety-reviewer` (поздние события, гонки release/выход/Reconnect, лимиты памяти, очистка текста, журнал без вывода — D4–D8, D12); исправления — исполнителем зоны.

## 9. Ограниченное чтение хвоста (ревью)

Замечание ревью безопасности (MEDIUM): при агенте без `outputByteLimit` (ACP это допускает) и непрерывном выводе каждое окно склейки читало `TerminalProcessHandle.output` — копию и `utf8.decode` всего буфера, O(N) в изоляте UI каждые 100 мс. Решение Q4 пересмотрено: порт получает `({String text, bool cut}) outputTail(int maxBytes)`, ядро клиента строит снимок из `outputTail(terminalOutputReadLimit)` (4 × `terminalOutputTailLimit` = 262 144 байт), полный `output` остаётся для `terminal/output` (design.md D3, D5, D6, Q4).

Порядок: 9.1 и 9.3 (красные) → 9.2 и 9.4 одной точкой сборки → 9.5 → 9.6 → 9.7 → 9.8. Новый член порта ломает все пять реализаций: после 9.2 `codelab_acp_testing` (`FakeTerminalProcessHandle`) не компилируется, пока не сделана 9.4, а вместе с ним — тесты `codelab_client_acp`, `codelab_client_io` и конформанс-раннер; поэтому тесты 9.2 запускаются после 9.4, а исполнители `[client]` и `[protocol]` согласуют момент.

- [x] 9.1 `[client]` Красный тест `packages/dart/codelab_client_io/test/platform/terminal_process_runner_output_tail_test.dart` на настоящем процессе (`IoTerminalProcessRunner`, как в `terminal_process_runner_changes_test.dart`):
  - буфер короче `maxBytes` → `text == output`, `cut: false`;
  - вывод длиннее `maxBytes` (ASCII) → `utf8.encode(text).length <= maxBytes`, `output.endsWith(text)`, `cut: true`;
  - строка из двух- и трёхбайтовых символов, где граница `maxBytes` попадает внутрь символа → результат начинается с целого символа (нет U+FFFD), не длиннее `maxBytes` байт, `output.endsWith(text)`;
  - с `outputByteLimit` → хвост берётся из уже обрезанного буфера; `truncated` адаптера от `outputTail` не зависит, а `cut` — `false`, если обрезанный буфер не длиннее `maxBytes`;
  - `outputTail` не меняет `output` (тот же объект строки при повторном чтении без нового вывода — кеш `_decodedOutput` не сброшен) и `truncated`;
  - `outputTail(0)` → `ArgumentError`.
  Ссылка: spec acp-terminal-client «Ограниченное чтение хвоста вывода terminal-процесса» («Хвост буфера по границе символа»), design.md D3.
- [x] 9.2 `[client]` Реализация 9.1:
  - член `({String text, bool cut}) outputTail(int maxBytes)` в `TerminalProcessHandle` (`packages/dart/codelab_client_acp/lib/src/domain/terminal_access.dart`; doc-комментарий по-русски: почему — ревью, O(N) без `outputByteLimit`; для чего — снимок вывода, `cut` против `truncated`; как — предел в байтах, выравнивание по UTF-8, `ArgumentError`); обновить doc-комментарий `changes` («подписчик читает `outputTail`…»);
  - `_IoTerminalProcessHandle` (`codelab_client_io/lib/src/platform/terminal_process_runner.dart`): вывод хранится так, чтобы хвост собирался с конца без копирования всего буфера (например, список кусков и общий размер вместо `BytesBuilder`); выравнивание начала — то же правило, что у `_trimOutput`; обрезка по `outputByteLimit` СЛЕДУЕТ переводить на то же хранение (отбрасывать куски с начала, без `toBytes()` всего буфера на каждый кусок); `output` и кеш `_decodedOutput` сохраняют поведение; комментарий `_decodedOutput` обновить (снимок больше не читает `output`, кеш нужен повторным `terminal/output`). Существующие тесты обрезки по `outputByteLimit` остаются зелёными;
  - фейки тестов `codelab_client_acp`: `_ManualKillHandle` (`test/application/dispose_shutdown_test.dart`), `_GatedHandle` (`test/application/terminal_stale_response_test.dart`), `ManualTerminalHandle` (`test/application/terminal_output_harness.dart`). `ManualTerminalHandle` получает счётчики чтений `output` и последнего `maxBytes` у `outputTail` — они нужны 9.5.
  Закрывает 9.1. Тесты запускаются после 9.4.
- [x] 9.3 `[protocol]` Красный тест `packages/dart/codelab_acp_testing/test/fake_terminal_process_runner_test.dart`: `outputTail` у `FakeTerminalProcessHandle` — буфер короче предела → весь `output`, `cut: false`; длиннее → последние `maxBytes` байт, `cut: true`; после обрезки по `outputByteLimit` — хвост обрезанного буфера; не-ASCII на границе → начало по границе символа; `outputTail(0)` → `ArgumentError`. Ссылка: spec acp-terminal-client «Ограниченное чтение хвоста вывода terminal-процесса», design.md D3.
- [x] 9.4 `[protocol]` Реализация 9.3: `outputTail` у `FakeTerminalProcessHandle` (`lib/src/fake_terminal_process_runner.dart`) по контракту D3; фейк МОЖЕТ кодировать буфер целиком (O(N) у тестового двойника допустим), doc-комментарий по-русски. Конформанс-раннер `lib/src/fixtures/client_conformance.dart` создаёт тот же класс и правки не требует. Закрывает 9.3.
- [x] 9.5 `[client]` Красный тест ядра клиента `packages/dart/codelab_client_acp/test/application/terminal_output_tail_read_test.dart` на `ManualTerminalHandle` (обвязка `terminal_output_harness.dart`):
  - терминал без `outputByteLimit`, процесс дописывает 1 MiB строками по 80 символов → снимок: текст ≤ 65 536 символов, начинается с начала строки, кончается последней строкой, `truncated: true`; при обновлениях снимка `output` не читается, а `outputTail` вызван с `terminalOutputReadLimit` (262 144);
  - агент вызывает `terminal/output` → ответ содержит весь вывод (1 MiB) и `truncated: false`;
  - 300 000 трёхбайтовых символов строками по 40 → текст снимка ≤ 65 536 символов, начинается с начала строки, `truncated: true` (проверяет выбор 4×, design.md D6);
  - `outputTail.cut: true` при `handle.truncated: false` и тексте, который `terminalOutputTail` не режет (фейк возвращает короткий хвост с `cut: true`) → `truncated: true`.
  Ссылка: spec acp-terminal-client «Ограниченное чтение хвоста вывода terminal-процесса» («Большой буфер без outputByteLimit», «Трёхбайтовые символы не ломают выравнивание по строке»), «Снимок вывода встроенного терминала» («Хвост большого вывода»), design.md D5, D6.
- [x] 9.6 `[client]` Реализация 9.5: константа `terminalOutputReadLimit = 4 * terminalOutputTailLimit` в `lib/src/domain/terminal_output.dart` (doc-комментарий: почему 4×, design.md D6; экспорт через барель рядом с `terminalOutputTailLimit`); `_refreshTerminalOutput` в `acp_client_application.dart` читает `handle.outputTail(terminalOutputReadLimit)`, режет `terminalOutputTail`, `truncated = handle.truncated || tail.cut || textTail.cut`; ответ на `terminal/output` не меняется. Существующие тесты раздела 2 и проверки состояния фикстур (2.7, 3.9) остаются зелёными. Закрывает 9.5.
- [x] 9.7 `docs-writer` по `.claude/skills/codelab-docs/SKILL.md`:
  - `packages/dart/codelab_client_acp/README.md` и `doc/03-agent-requests-fs-terminal.md` — член порта `outputTail`, снимок строится из хвоста 256 KiB, `terminal/output` — из полного `output`;
  - `packages/dart/codelab_client_io/README.md` и `doc/` (где описан `IoTerminalProcessRunner`) — `outputTail`, стоимость O(`maxBytes`), кеш `output`;
  - `packages/dart/codelab_acp_testing/doc/02-drivers.md` — `outputTail` у `FakeTerminalProcessHandle`.
  `docs/architecture/streaming.md` §13, §15 уже обновлены `codelab-architect` вместе с этим разделом tasks.md (сверить с кодом после 9.6).
- [x] 9.8 Проверки (`AGENTS.md` §21, только затронутое): `fvm dart format --set-exit-if-changed` изменённых файлов; `fvm dart analyze` в `codelab_client_acp`, `codelab_client_io`, `codelab_acp_testing` и зависимых от изменённого порта `codelab_client_core`, `codelab_embedded`, `apps/codelab_cli`; `fvm flutter analyze` в `apps/codelab_desktop`; `fvm dart test` в `codelab_client_acp`, `codelab_client_io`, `codelab_acp_testing`; Melos: `conformance:client`, `protocol-conformance`, `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent`, `web-compile`; `guard` не нужен (импорты и `pubspec.yaml` не меняются); `openspec validate show-terminal-output-in-tool-call --strict`. Затем повторное ревью 8.1 по разделу 9 (`acp-safety-reviewer` — закрытие замечания MEDIUM).

## 10. Привязка к ходу и кеш очистки (ревью)

Замечания ревью: после reconnect и `session/load` Dart-агент повторяет `toolCallId` (`call_$index`) и клиент — `terminalId`, и строка реплея показывала вывод нового процесса; очистка текста терминала шла на каждый фрагмент `agent_message_chunk`. Решения — design.md D2, D4, D8.

- [x] 10.1 `[client]` Красные тесты: `packages/dart/codelab_client_acp/test/application/terminal_output_binding_test.dart` — «a repeated toolCallId and terminalId after reconnect and replay is bound to the live turn, not to the replayed one (D4)», «a terminal block in a frame of session B does not bind the process of session A»; `packages/dart/codelab_client_core/test/transcript/terminal_output_view_test.dart` — «a snapshot bound to the same toolCallId in another turn is unavailable here (replay after reconnect, D4)». Ссылка: spec acp-terminal-client «Привязка снимка терминала к вызову» (сценарий «Повтор toolCallId и terminalId после reconnect и реплея не показывает чужой вывод»), acp-client-kit «Вывод терминала в элементе вызова» (сценарий «Тот же toolCallId в другом ходе»), design.md D4.
- [x] 10.2 `[client]` Реализация 10.1: `TerminalOutput.shownIn: Map<ToolCallId, PromptTurnId>` (`codelab_client_acp/lib/src/domain/terminal_output.dart`); `_bindTerminalOutputs` записывает ход живого кадра (без активного хода — не привязывает); проектор `codelab_client_core` передаёт id хода в `_callView`/`_terminalViews` и показывает снимок при `shownIn[toolCallId] == turn.id`; проверки состояния фикстур в `client_fixture_conformance_test.dart` и тесты раздела 2–3 приведены к новому типу. Закрывает 10.1.
- [x] 10.3 `[client]` Красный тест `packages/dart/codelab_client_core/test/transcript/terminal_output_view_test.dart` — «an unchanged snapshot gives the identical cleaned text on repeated projections (D8: no re-cleaning per chunk)». Ссылка: design.md D8.
- [x] 10.4 `[client]` Реализация 10.3: `Expando<TerminalOutputViewAvailable>` в `transcript_projector.dart` — очищенное представление по идентичности объекта снимка; привязка проверяется до обращения к кешу. Закрывает 10.3.
- [x] 10.5 Закрыта 2026-12-15 по зелёному CI pull request #628 (затронутое, в том числе `conformance:client` и `web-compile`) и итоговым проверкам затронутого перед merge (решение пользователя); правки раздела 10 вошли в #628 (коммиты `39be6ed7`, `4dc9dd66`), отдельной записи о повторном ревью по разделу 10 в tasks.md нет. Исходный состав проверки:  (`AGENTS.md` §21, только затронутое): `fvm dart run build_runner build --delete-conflicting-outputs` в `codelab_client_acp` (freezed `TerminalOutput`); `fvm dart format --set-exit-if-changed` изменённых файлов; `fvm dart analyze` в `codelab_client_acp`, `codelab_client_core` и зависимых (`codelab_client_io`, `codelab_embedded`, `apps/codelab_cli`), `fvm flutter analyze` в `apps/codelab_desktop` (изменён публичный тип `TerminalOutput.shownIn`); `fvm dart test` в `codelab_client_acp`, `codelab_client_core`; Melos: `conformance:client`, `web-compile`; `openspec validate show-terminal-output-in-tool-call --strict`. Затем повторное ревью 8.1 по разделу 10.
