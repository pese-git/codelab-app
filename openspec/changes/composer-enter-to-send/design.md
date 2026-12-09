# Design — composer-enter-to-send

## Контекст

- Каталог сочетаний: `packages/flutter/codelab_ui/lib/src/atomics/codelab_shortcuts.dart`. Запись `send` = `CodeLabKeyCombo(LogicalKeyboardKey.enter, primary: true)` (Cmd/Ctrl+Enter). Литералы активаторов вне каталога запрещены сторожем (`add-app-keyboard-page`, D3).
- Композер: `packages/flutter/codelab_ui/lib/src/molecules/codelab_prompt_composer.dart`. Отправка идёт через `CallbackShortcuts` (`_shortcutBindings` → `CodeLabShortcut.send.bind(_submit)`), не через `TextBox.onSubmitted` (на desktop при `maxLines: 4` он фактически не срабатывает). При открытой inline-палитре (`showInlinePalette`) plain Enter привязан к `commandMenuRun` (выбор подсвеченной команды), стрелки — к `commandMenuMove`, Esc — к `commandMenuClose`.
- Плитка «Keyboard»: `apps/codelab_desktop/lib/features/settings/presentation/keyboard_page.dart`; строки — из каталога; ожидаемая таблица тестов — `apps/codelab_desktop/test/support/keyboard_rows.dart`.

Проверенные факты Flutter SDK 3.47.7 (`packages/flutter/lib/src/widgets/shortcuts.dart`):
- `CallbackShortcuts` возвращает `KeyEventResult.handled`, как только совпал любой активатор (строка `result = _applyKeyEventBinding(...) ? handled : result`). Коллбэк не может вернуть `ignored`: что бы ни сделал `_submit`, клавиша поглощена. Значит, guard IME внутри `_submit` остановит отправку, но съест Enter подтверждения кандидата.
- `SingleActivator._shouldAcceptModifiers` сверяет каждый модификатор точно (`shift == pressed...isNotEmpty` и т.д.). Поэтому активатор plain Enter (`shift: false`) не принимает Shift+Enter — Shift+Enter проваливается в `TextBox`.

## Решения

### D1. Plain Enter — отправка; запись `send` получает вторую комбинацию
`CodeLabShortcut.send` = `[CodeLabKeyCombo(enter, alsoKeys: [numpadEnter]), CodeLabKeyCombo(enter, primary: true)]`. Plain-комбинация идёт первой: это теперь основное действие, и альтернативы строки страницы показываются в порядке списка (`⏎ / ⌘ ⏎`).

Почему две записи, а не замена: пользователь просил добавить Enter, не убирать Cmd/Ctrl+Enter (см. D2). Почему `alsoKeys` numpad — см. D4.

Альтернатива (отклонена): отдельная запись каталога `sendPlain`. Дала бы вторую строку на странице «Keyboard» для одного и того же действия «Send» — лишняя строка и расхождение с правилом «строка = действие». Отклонено в пользу второй комбинации у одной записи (так уже устроены `file-tree-move`, `command-menu-move`).

### D2. Cmd/Ctrl+Enter остаётся отправкой
Рекомендация: сохранить. Причины:
1. Пользователь просил добавить Enter, а не заменить сочетание.
2. `openspec/specs/agent-workbench-ui/spec.md` прямо фиксирует «Cmd/Ctrl+Enter остаётся отправкой композера» (требование «Одобрение получает клавиатурный фокус только по действию пользователя») и сценарии одобрения проверяют, что Cmd/Ctrl+Enter отправляет композер, а НЕ отвечает на одобрение. Убрать его — каскад правок чужих спецификаций.
3. `app-settings` сценарий «Отправка и одобрение на разных клавишах» и e2e/виджет-тесты, шлющие Cmd/Ctrl+Enter, продолжают работать.

Вынесено открытым вопросом Q1 на одобрение.

### D3. Guard IME и маршрутизация Enter — на уровне события, не через `CallbackShortcuts`
Plain Enter и numpad Enter обрабатываются в `Focus.onKeyEvent` композера (как дерево Files сверяет событие через `combo.accepts`), а не привязкой `CallbackShortcuts`. Обработчик для Enter/numpad Enter ветвится явно:
- идёт композиция IME (`_controller.value.isComposingRangeValid` / валиден `composing`) → вернуть `KeyEventResult.ignored`, чтобы Enter подтвердил кандидата в системе ввода;
- открыта inline-палитра → выбрать подсвеченную команду, вернуть `handled`;
- иначе (plain/numpad Enter совпал с plain-комбинацией, палитра закрыта, без композиции) → вызвать `_submit` и вернуть `handled` **всегда**, даже если текст пуст. `_submit` на пустом/пробельном тексте уже ничего не делает (ранний выход). Возвращать `handled` безусловно, а не только при непустом тексте: иначе Enter на пустом поле провалился бы в `TextBox` и вставил перенос строки (а после отправки `_controller.clear()` поле как раз пусто — повтор/двойной Enter дал бы пустую строку);
- Shift+Enter и прочие модификаторы на Enter не совпадают с plain-комбинацией (`combo.accepts` сверяет модификаторы точно) → `ignored`, `TextBox` вставит перенос строки.

Совпадение клавиш берётся из каталога: `CodeLabShortcut.send.combosFor(platform)` для plain-комбинации (у неё `!primary`) через `combo.accepts(event, HardwareKeyboard.instance)`; литералов активаторов в композере нет (сторож D3 каталога).

Cmd/Ctrl+Enter (primary-комбинация) МОЖЕТ оставаться в `CallbackShortcuts`: модификаторные сочетания не подтверждают кандидата IME, поэтому guard композиции им не нужен. Так явный обработчик держит только plain/numpad Enter, а primary-отправка, Esc, стрелки меню — прежним механизмом.

Эта же ветвь снимает ловушку коллизии «plain Enter есть и в `send`, и в `commandMenuRun`»: при открытой палитре обработчик сам выбирает команду и не вызывает `onSubmit`, вместо того чтобы полагаться на перезапись ключей в map `CallbackShortcuts`.

Альтернатива (отклонена): оставить всё в `CallbackShortcuts`, а IME-guard сделать внутри `_submit`. `CallbackShortcuts` возвращает `handled` при совпадении активатора (проверено по SDK) — Enter подтверждения кандидата был бы проглочен, IME его не увидел бы. Отклонено.

### D4. Numpad Enter
Numpad Enter действует как Enter в обоих режимах:
- у `send` — `alsoKeys: [numpadEnter]` (иначе numpad Enter вставит перенос строки вместо отправки);
- у `command-menu-run` — тоже `alsoKeys: [numpadEnter]` (иначе numpad Enter при открытой палитре вставит перенос строки вместо выбора команды).

`alsoKeys` не создаёт отдельных нотаций на странице «Keyboard» (как у `file-tree-open`: показан только `⏎`), поэтому строки `send` и `command-menu-run` не меняют обозначений из-за numpad.

### D5. Shift+Enter — перенос строки
Shift+Enter не перехватывается: активатор plain Enter имеет `shift: false`, а `SingleActivator`/`combo.accepts` сверяют модификаторы точно. Событие доходит до `TextBox` и вставляет перенос строки стандартной правкой многострочного поля. Отдельной строки на странице «Keyboard» нет: app-settings требует не показывать стандартное поведение элементов управления (правка текста в полях).

Проверяемость: виджет-тест доказывает только, что Shift+Enter не отправил prompt (`tester.enterText` не вставляет текст из key-событий, поэтому реальный перенос строки из нажатия клавиши виджет-тестом не воспроизводится). Фактическую вставку `\n` подтверждает ручной прогон приложения на macOS (`fvm flutter run -d macos`). Windows и Linux остаются непроверенными автоматически (риск).

Альтернатива (запасная, не реализуется сейчас): завести запись каталога с `shift: true` и явно вставлять `\n` в позицию курсора. Нужна только если на какой-то платформе `TextBox` не вставляет перенос строки сам; тогда рекомендация Q2 (нет строки на странице) меняется, потому что появится привязка.

### D6. Строка `send` страницы «Keyboard»
Строка `send` показывает две альтернативы: macOS `⏎ / ⌘ ⏎`, Windows/Linux `Enter / Ctrl Enter` (как `file-tree-move` показывает `↑ / ↓`). Число строк таблицы остаётся 24. Колонка «Where» остаётся `Composer` — рекомендация, чтобы не плодить правку ARB; `send` теперь делит `⏎` со строками `command-menu-run` и `file-tree-open`, но они различаются колонкой «Where» (несколько строк с `⏎` на странице уже есть). Поиск по `enter`/`⏎`/`ctrl enter` теперь находит и `send` — ожидаемо.

Вынесено открытым вопросом Q3: уточнять ли «Where» у `send` (например, `Composer, command menu closed`). Рекомендация — не уточнять (минимум правки l10n).

### D7. Риск IME
Guard композиции (D3) снимает отправку при подтверждении кандидата, но то, что Enter подтверждения кандидата вообще доходит до Flutter с валидным `composing`, — платформенный факт, который виджет-тест не доказывает. Остаётся в рисках и открытых вопросах; проверяется ручным прогоном с IME (CJK) на macOS.

## Затронутые пакеты и границы

- `packages/flutter/codelab_ui` (зона `[desktop]`): каталог `CodeLabShortcut` (`send`, `command-menu-run`), композер `CodeLabPromptComposer`. Flutter-пакет — Flutter разрешён.
- `apps/codelab_desktop` (зона `[desktop]`): плитка «Keyboard» и её тесты, тест нажатий строк, если он перечисляет комбинации.
- `apps/codelab_cli`, `codelab_client_*`, `codelab_agent_*`, `codelab_acp_*` — не затронуты (ACP и протокол не меняются).

Направление зависимостей не меняется: композер — presentation-виджет кита; каталог — атомик кита. Нового пакета нет.

## Сторож и тесты каталога

- Нового правила сторожа в `codelab_architecture_tests/test/support/rules.dart` не нужно: границ пакетов и allowlist зависимостей change не трогает.
- Сторож литералов активаторов (`codelab_shortcuts` D3) требует, чтобы композер сверял Enter только через каталог (`combo.accepts`), без литералов `LogicalKeyboardKey.enter` в обработчике. Это ограничение реализации, не новое правило.
- Тест каталога (`codelab_shortcut_table_test.dart`, `codelab_shortcut_bindings_test.dart`) и сторож «Сочетания app и страница «Keyboard» не расходятся» проверяют, что у `send` две комбинации и что plain Enter отправляет. Обновляется ожидаемая таблица `keyboard_rows.dart` (строка `send` → две альтернативы).

## Влияние на граф `README.md`

Нет: пакеты и их связи не меняются.

## Принятые решения (утверждены пользователем 2026-12-09)

Вопросы Q1–Q4 вынесены на одобрение и приняты пользователем по рекомендациям:
- Q1 — Cmd/Ctrl+Enter сохраняется как вторая комбинация отправки. **Принято: да** (D2).
- Q2 — отдельной строки Shift+Enter на странице «Keyboard» нет. **Принято: нет** (D5).
- Q3 — «Where» строки `send` не уточняется. **Принято: нет** (D6).
- Q4 — approach IME: guard в `Focus.onKeyEvent` с `ignored` при валидном `composing`. **Принято: да** (D3).
