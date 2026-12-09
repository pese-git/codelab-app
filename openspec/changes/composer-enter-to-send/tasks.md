# Tasks — composer-enter-to-send

## Исполнители

- `[desktop]` — вся реализация: каталог и композер `packages/flutter/codelab_ui`, плитка «Keyboard» и тесты `apps/codelab_desktop` (разделы 1–3, 5).
- `[protocol]`, `[agent]`, `[client]`, `[site]` — задач нет: ACP-модели, транспорты, ядро агента, клиентский слой, CLI и сайт не меняются (design.md «Не входит»).

Документацию без метки выполняет указанный в задаче исполнитель: `codelab-architect` (`docs/architecture/`) или `docs-writer` (продуктовые документы).

TDD (`packages/dart/codelab_agent_core/AGENTS.md` §2): красный тест — отдельная задача до кода; задача реализации ссылается на свой красный тест. Коммит красного теста — отдельно и только по просьбе пользователя.

Проверки — только затронутое (`AGENTS.md` §21):
- `fvm dart format` изменённых файлов;
- `fvm flutter analyze` в `packages/flutter/codelab_ui` и `apps/codelab_desktop`;
- тесты изменённых пакетов (`fvm flutter test` в `codelab_ui` и `apps/codelab_desktop`, можно сузить до затронутых файлов);
- `guard` — если тронуты правила сторожа или импорты (не ожидается);
- `l10n:check` — только если меняется «Where» строки `send` (решение Q3; по умолчанию не меняется);
- `openspec validate composer-enter-to-send --strict`.

Все тесты — на Dart VM. Scripted-джоб `test:e2e:app:*` на `feature/*` не запускается (`AGENTS.md` §21). Отдельно от него — обязательный ручной прогон приложения исполнителем (5.1) до пометки задачи сделанной: его результат указывается в описании pull request. Это не CI-джоб и не условие merge в CI, но раздел 5 без него не считается выполненным.

Порядок: раздел 0 (одобрение решений Q1–Q4) → 1 (каталог) → 2 (композер) → 3 (страница «Keyboard») → 4 (документация) → 5 (ручная проверка).

## 0. Решения

- [x] 0.1 `codelab-architect`: получить от пользователя ответы на открытые вопросы Q1–Q4. Приняты 2026-12-09 по рекомендациям (Q1 да, Q2 нет, Q3 нет, Q4 да; зафиксировано в design.md «Принятые решения»).

## 1. Каталог `CodeLabShortcut` [desktop]

- [x] 1.1 Красный тест каталога: `packages/flutter/codelab_ui/test/codelab_shortcuts_test.dart` (и/или `codelab_shortcut_bindings_test.dart`). Проверить, что `CodeLabShortcut.send` содержит две комбинации — plain `enter` первой (с `alsoKeys: [numpadEnter]`, `!primary`) и `enter, primary: true` второй; что активаторы `send` принимают plain Enter, numpad Enter и Cmd/Ctrl+Enter, но НЕ Shift+Enter. Ссылка: spec agent-workbench-ui «Enter отправляет prompt…», design.md D1, D2, D5.
- [x] 1.2 Реализация: добавить в `send` комбинацию `CodeLabKeyCombo(enter, alsoKeys: [numpadEnter])` перед существующей `CodeLabKeyCombo(enter, primary: true)`. Закрывает 1.1.
- [x] 1.3 Красный тест numpad в палитре: проверить, что `CodeLabShortcut.commandMenuRun` принимает numpad Enter (комбинация с `alsoKeys: [numpadEnter]`). Ссылка: design.md D4 (ловушка 2).
- [x] 1.4 Реализация: добавить `alsoKeys: [numpadEnter]` в `commandMenuRun`. Закрывает 1.3.

## 2. Композер `CodeLabPromptComposer` [desktop]

- [x] 2.1 Красный тест «Enter отправляет» (ЗАМЕНА существующего инвертированного теста): `packages/flutter/codelab_ui/test/codelab_molecules_test.dart`. Тест `Enter outside the inline trigger is not hijacked` (строки ~306–334) сейчас утверждает, что plain Enter НЕ отправляет и текст остаётся `hello` — после change это неверно. Переписать: plain Enter при закрытой палитре отправляет prompt (`onSubmit` получает текст, поле очищается). Добавить тест на numpad Enter. Ссылка: spec «Enter в композере отправляет prompt», «Numpad Enter…».
- [x] 2.1a Красный тест-аудит остальных нажатий plain Enter: пройти по известным местам, где тест жмёт plain Enter при возможном фокусе в композере, и выверить ожидания после «Enter = отправка». Кандидаты из `grep -rn "LogicalKeyboardKey.enter"`: `apps/codelab_desktop/test/.../approval_focus_test.dart` (531, 645, 651, 734, 757, 1270), `workbench_shell_test.dart` (765, 884–889), `apps/codelab_desktop/integration_test/command_palette_flow_test.dart` (154), а также тесты `packages/flutter/codelab_ui/test` (первый grep их не охватывал). Для каждого: если фокус в композере с текстом — нажатие теперь отправляет вместо переноса строки, ожидание меняется; где фокус на полосе одобрения/в палитре/дереве — поведение прежнее. Ссылка: spec «Enter отправляет prompt…».
- [x] 2.2 Красный тест «Shift+Enter не отправляет»: Shift+Enter при закрытой палитре не вызывает `onSubmit` и не очищает поле (реальный перенос строки виджет-тест не воспроизводит — см. 5.1). Ссылка: spec «Shift+Enter переносит строку и не отправляет», design.md D5.
- [x] 2.3 Красный тест «пустой композер»: Enter при пустом/пробельном тексте не вызывает `onSubmit` И событие поглощается (пробный `Focus` над композером его не видит) — перенос строки не вставляется (newline из key-события виджет-тестом не наблюдается, поэтому проверяется через `handled`/поглощение). Ссылка: spec «Пустой композер — Enter ничего не отправляет и не переносит строку», design.md D3.
- [x] 2.4 Красный тест IME-guard: при валидном `composing` (установить через `tester.testTextInput.updateEditingValue` с `composing: TextRange(...)`) plain Enter не вызывает `onSubmit` И событие НЕ поглощается — оно всплывает к пробному `Focus` над композером (проверить, что его `onKeyEvent` увидел Enter). Ссылка: spec «Enter подтверждения IME не отправляет», design.md D3, D7 (ловушка IME).
- [x] 2.5 Красный тест «Cmd/Ctrl+Enter по-прежнему отправляет»: как существующий (строки ~75–90), оставить/подтвердить зелёным после change. Ссылка: spec «Cmd/Ctrl+Enter по-прежнему отправляет», design.md D2.
- [x] 2.6 Красный тест коллизии палитры — Enter: при открытой inline-палитре plain Enter выбирает подсвеченную команду, `onSubmit` НЕ вызывается (ужесточить существующий тест ~236). Ссылка: spec «Enter выбирает подсвеченную команду…», design.md D3 (ловушка 1).
- [x] 2.7 Красный тест коллизии палитры — numpad Enter: при открытой inline-палитре numpad Enter выбирает подсвеченную команду, `onSubmit` НЕ вызывается, перенос строки не вставляется. Ссылка: design.md D4 (ловушка 2).
- [x] 2.8 Реализация композера: обрабатывать plain/numpad Enter в `Focus.onKeyEvent` (сверка через `CodeLabShortcut.send`/`commandMenuRun` `combo.accepts`, без литералов активаторов — сторож D3 каталога): IME-композиция → `ignored`; открыта палитра → выбрать команду, `handled`; иначе (plain-комбинация совпала, палитра закрыта, без композиции) → `_submit` и `handled` **всегда**, в т.ч. на пустом тексте (`_submit` сам no-op; возврат `ignored` вставил бы пустую строку после `_controller.clear()`); Shift+Enter и прочее не совпадают с plain-комбинацией → `ignored` (`TextBox` вставит перенос строки). Cmd/Ctrl+Enter оставить в `CallbackShortcuts` (`send` primary-комбинация). Новый `Focus.onKeyEvent` ДОЛЖЕН жить в той же ветке `shortcutsEnabled`, что `shortcutBoundBody` (см. 2.9). Снять plain-Enter-привязку, полагающуюся на перезапись ключей map при открытой палитре. Закрывает 2.1–2.7. Ссылка: design.md D3, D4.
- [x] 2.9 Красный тест + проверка `shortcutsEnabled`: с `shortcutsEnabled: false` Enter не отправляет prompt (обработчик gated той же веткой, что `CallbackShortcuts`). Проверить (`grep -rn "shortcutsEnabled" apps packages`), что в lib композер нигде не получает `shortcutsEnabled: false` (false-значения относятся к `CodeLabApprovalPrompt`, другому виджету) — регрессии хоста нет. Ссылка: design.md D3.
- [x] 2.10 Проверка порядка комбинаций `send`: plain-комбинация теперь `combos.first`. Прогнать `grep -rn "CodeLabShortcut.send" packages/*/lib apps/*/lib` и убедиться, что ни один потребитель не берёт `send.combos.first`/индекс 0 для подсказки с расчётом на Cmd/Ctrl+Enter (сейчас `send` используется только `.bind(_submit)` в композере и как метка строки в `keyboard_page.dart`). Ссылка: design.md D1.

## 3. Страница «Keyboard» [desktop]

- [x] 3.1 Красный тест ожидаемой таблицы: обновить `apps/codelab_desktop/test/support/keyboard_rows.dart` — строка `send` показывает две альтернативы (`['⏎', '⌘', '⏎']`/`['Enter','Ctrl','Enter']` или как устроено разделение `/`, по образцу `file-tree-move`). Тесты `keyboard_page_test.dart`, `keyboard_shortcut_search_test.dart` — проверить ожидания по `send` (поиск `enter` находит `send`). Ссылка: spec app-settings «Строка «Send» показывает Enter и Cmd/Ctrl+Enter», «Поиск строки «Send» по Enter».
- [x] 3.2 Красный тест нажатий строк: `apps/codelab_desktop/test/features/settings/presentation/keyboard_bindings_test.dart` (сценарий «Каждая строка проверена нажатием») — строка `send` теперь проверяется и plain Enter, и Cmd/Ctrl+Enter. Убедиться, что харнес жмёт обе комбинации `send`. Ссылка: spec app-settings «Сочетания app и страница «Keyboard» не расходятся».
- [x] 3.3 Реализация страницы: строки `send` рендерятся из каталога автоматически (две комбинации). Проверить, что `keyboard_page.dart` показывает альтернативы `send` через `/` (если нужна правка — минимальная). Закрывает 3.1, 3.2.
- [ ] 3.4 (условно, по Q3) Если решено уточнить «Where» строки `send`: правка app ARB (`en`, `ru`), `keyboard_rows.dart` и `l10n:check`. По умолчанию — не делать (рекомендация design.md D6).

## 4. Документация

- [x] 4.1 `docs-writer`: `apps/codelab_desktop/doc/user/03-conversation.md` — строки 8 и 20 обновлены: Enter отправляет, Shift+Enter переносит строку, ⌘⏎ (Ctrl+Enter) тоже отправляет; при открытом меню команд Enter выбирает команду. Очередь и `/`-команды описаны как раньше.
- [x] 4.1a `docs-writer` (итерация ревью): `apps/codelab_desktop/doc/user/05-workbench-tools.md:122` — строка `send` справочной таблицы: `⌘⏎ | Ctrl+Enter` → `⏎ / ⌘⏎ | Enter / Ctrl+Enter` (находка MAJOR architecture-reviewer; зеркало страницы «Keyboard»).
- [x] 4.2 `codelab-architect`/review: отдельная заметка в `docs/architecture/` не нужна — architecture-reviewer подтвердил; решение фиксирует design.md change.

## 5. Ручная проверка

- [ ] 5.1 `[desktop]` (обязательно до завершения раздела 5): ручной прогон `fvm flutter run -d macos` — убедиться, что Shift+Enter вставляет перенос строки в поле ввода, Enter отправляет, numpad Enter отправляет, Enter подтверждения кандидата IME (CJK) не отправляет. Это то, что виджет-тесты не покрывают (design.md D5, D7); результат — в описании pull request. Если на какой-то платформе Shift+Enter НЕ вставляет перенос строки сам, многострочный ввод теряется — тогда применить запасной вариант D5 (запись каталога `shift: true` + явная вставка `\n`), что меняет рекомендацию Q2. Windows и Linux остаются непроверенными автоматически — отметить в описании pull request.

## Принятые решения (пользователь, 2026-12-09)

- Q1: Cmd/Ctrl+Enter — вторая комбинация отправки. **Принято: ДА** (design.md D2).
- Q2: отдельной строки Shift+Enter на странице «Keyboard» нет. **Принято: НЕТ** (design.md D5).
- Q3: «Where» строки `send` не уточняется. **Принято: НЕТ** → задача 3.4 не выполняется (design.md D6).
- Q4: approach IME — guard в `Focus.onKeyEvent` с `ignored` при валидном `composing`. **Принято: ДА** (design.md D3).
