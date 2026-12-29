# История изменений CodeLab

Здесь перечислены видимые изменения по выпускам: что изменилось для пользователя приложения, терминального клиента `codelab` и агента `codelab-agent`.

## Формат

- Разделы выпусков идут от нового к старому: `## <version> — YYYY-MM-DD`.
- Внутри раздела — подразделы «Добавлено», «Изменено», «Исправлено», «Удалено», «Безопасность». Пустые подразделы не пишутся.
- Пункт — одна строка о видимом изменении со ссылкой на архив OpenSpec change, если он есть (`openspec/changes/archive/…`).
- Раздел выпуска пишется в ветке `release/<version>` при подготовке выпуска, а не в каждой `feature/*` (`AGENTS.md` §22).
- Файл не публикуется на сайте. Новость выпуска на сайте (`site/src/content/news/<version>.md`) пишется по разделу выпуска и ссылается на этот файл.

## 0.1.1 — 2026-12-21

### Добавлено

- В Desktop и CLI можно открыть проект на машине агента без локальной копии. Перед сохранением удалённого профиля обновите оба клиента — старые версии не прочитают общий файл `profiles.json` с такой записью. [Подробнее](openspec/changes/archive/2026-12-18-add-client-remote-workspace/proposal.md)
- Агент поддерживает `serve --local-exec` с одним или несколькими `--workspace-root`. Корни ограничивают выбор рабочей папки, но не изолируют команды. [Подробнее](openspec/changes/archive/2026-12-18-add-agent-remote-exec/proposal.md)
- Агент может запускать команды в фоне и сообщать об их завершении. [Подробнее](openspec/changes/archive/2026-12-13-add-background-jobs/proposal.md)
- В Desktop можно следить за выводом фоновой команды и остановить её из ленты. [Подробнее](openspec/changes/archive/2026-12-16-stream-background-job-output/proposal.md)
- В боковой панели можно переименовать, закрепить, архивировать или удалить сессию. [Подробнее](openspec/changes/archive/2026-12-09-add-session-management-actions/proposal.md)
- Панель Files показывает изменения файлов локального проекта.

### Изменено

- В поле сообщения Enter отправляет текст, а Shift+Enter добавляет новую строку. При открытой палитре Enter выбирает команду. [Подробнее](openspec/changes/archive/2026-12-18-composer-enter-to-send/proposal.md)
- Панель Protocol показывает обмен сообщениями ACP. В релизной сборке доступны только метаданные сообщений. [Подробнее](openspec/changes/archive/2026-12-07-redesign-protocol-pane/proposal.md)
- При ошибке провайдера в ленте видна причина сбоя, если её удалось извлечь из ответа. [Подробнее](openspec/changes/archive/2026-12-16-log-provider-error-body/proposal.md)

### Исправлено

- В ленте больше не появляются пустые сообщения ассистента. [Подробнее](openspec/changes/archive/2026-12-01-skip-empty-assistant-message/proposal.md)
- При остановке команды клиент завершает и её дочерние процессы. [Подробнее](openspec/changes/archive/2026-12-16-add-client-process-tree-termination/proposal.md)

### Безопасность

- Правка конфигурации агента требует отдельного подтверждения. В режиме `codelab -p` даже `--approve allow-all` не разрешает её автоматически. [Подробнее](openspec/changes/archive/2026-12-18-mark-agent-config-edits-critical/proposal.md)
- Строка вызова `fetch` скрывает логин и пароль из адреса. [Подробнее](openspec/changes/archive/2026-11-30-strip-fetch-url-userinfo/proposal.md)

## 0.1.0 — 2026-11-29

Первый релиз CodeLab: desktop-приложение, терминальный клиент `codelab`, встраиваемый Dart-агент `codelab-agent` и протокольный слой ACP.

### Добавлено

- **Рабочее место**: подключение к агенту по ACP, несколько одновременных сессий, очередь промптов, панель подтверждения разрешений, встроенная в ленту сообщений ([redesign-workbench-shell](openspec/changes/archive/2026-10-27-redesign-workbench-shell), [embed-approval-in-thread](openspec/changes/archive/2026-09-03-embed-approval-in-thread), [add-multi-session-concurrency](openspec/changes/archive/2026-09-09-add-multi-session-concurrency)).
- **Онбординг и подключение**: выбор рабочей папки, первый запуск, подключение провайдеров, выбор агентов и режимов ([add-app-onboarding](openspec/changes/archive/2026-11-21-add-app-onboarding), [add-provider-setup-ui](openspec/changes/archive/2026-11-09-add-provider-setup-ui), [add-settings-agents-modes](openspec/changes/archive/2026-11-18-add-settings-agents-modes)).
- **Настройки приложения**: подключение, внешний вид, клавиатура, skills, юридические документы ([add-app-settings-shell](openspec/changes/archive/2026-11-05-add-app-settings-shell)).
- **Рабочее пространство**: встроенный терминал, предпросмотр и дерево файлов проекта, командная палитра, панель использования токенов, субагенты и задачи, локализация интерфейса ([add-integrated-terminal](openspec/changes/archive/2026-11-22-add-integrated-terminal), [add-file-preview-and-tree](openspec/changes/archive/2026-11-22-add-file-preview-and-tree), [add-command-palette-agent-commands](openspec/changes/archive/2026-10-27-add-command-palette-agent-commands), [add-desktop-usage-pane](openspec/changes/archive/2026-11-18-add-desktop-usage-pane), [add-subagents-and-tasks](openspec/changes/archive/2026-11-18-add-subagents-and-tasks), [add-desktop-localization](openspec/changes/archive/2026-11-20-add-desktop-localization)).
- **Терминальный клиент `codelab`**: интерактивный REPL, headless-режим, TUI и драйвер тестовых сценариев поверх общего клиентского слоя ([add-codelab-cli](openspec/changes/archive/2026-10-28-add-codelab-cli), [add-cli-tui](openspec/changes/archive/2026-10-28-add-cli-tui)).
- **Встраиваемый Dart-агент `codelab-agent`**: цикл с LLM, инструментами, политикой разрешений, сессиями и компакцией контекста; MCP-клиент; project context (`AGENTS.md`, команды, skills); режим в процессе клиента ([add-agent-core-llm-contract](openspec/changes/archive/2026-10-24-add-agent-core-llm-contract), [add-agent-core-loop-and-tools](openspec/changes/archive/2026-10-24-add-agent-core-loop-and-tools), [add-agent-core-permission-policy](openspec/changes/archive/2026-10-24-add-agent-core-permission-policy), [add-agent-core-sessions-and-compaction](openspec/changes/archive/2026-10-25-add-agent-core-sessions-and-compaction), [add-agent-mcp-client](openspec/changes/archive/2026-10-29-add-agent-mcp-client), [add-agent-skills](openspec/changes/archive/2026-11-18-add-agent-skills), [add-dart-agent-acp-server](openspec/changes/archive/2026-10-25-add-dart-agent-acp-server), [add-embedded-agent-mode](openspec/changes/archive/2026-11-02-add-embedded-agent-mode)).
- **ACP-протокольный слой**: типизированные модели протокола, транспорты stdio/WebSocket, клиентские `fs/*`/`terminal/*` методы, корпус golden-фикстур для conformance-тестов ([add-acp-fs-client-support](openspec/changes/archive/2026-09-04-add-acp-fs-client-support), [add-acp-terminal-client-support](openspec/changes/archive/2026-09-04-add-acp-terminal-client-support), [add-acp-golden-fixture-corpus](openspec/changes/archive/2026-10-23-add-acp-golden-fixture-corpus), [extract-acp-client-kit](openspec/changes/archive/2026-10-26-extract-acp-client-kit)).
- **Сайт CodeLab** (`site/`): главная, документация из репозитория, интерактивная витрина рабочего места ([add-astro-site](openspec/changes/archive/2026-11-18-add-astro-site), [redesign-site-showcase](openspec/changes/archive/2026-11-26-redesign-site-showcase)).
- **Сборка и дистрибуция**: добавлена конфигурация сборки и упаковки под macOS (DMG; публикация в Mac App Store ждёт поддержки App Sandbox), Windows (MSIX), Linux (ARM64, `.deb`/AppImage), Android (APK, Play Store), iOS (App Store) и Web — для будущих установщиков. Установщика пока нет: `codelab`, `codelab-agent` и app собираются из исходников; установщик появится с выпуском 1.0.
- Python-агент выведен из эксплуатации ([retire-python-agent](openspec/changes/archive/2026-11-10-retire-python-agent)); агент по умолчанию — встроенный Dart-агент.

### Изменено

- **Идентификатор приложения** теперь `com.openidealab.codelab` на всех платформах, а не значение шаблона Flutter `com.example.*`: bundle id на macOS и iOS, `applicationId` на Android, `APPLICATION_ID` и ярлык `.desktop` на Linux, `identity_name` MSIX и сведения о компании на Windows. Если вы собирали app из исходников до 0.1.0, настройки окна (раскладка панелей, язык, оформление, пройденный онбординг, последний проект) и журналы остались под старым идентификатором, поэтому после обновления приложение запустится как в первый раз. Проекты, профили и секреты в `$CODELAB_HOME` это не затрагивает. На macOS старые данные удаляются командами `defaults delete com.example.codelabApp` и `rm -rf ~/Library/Application\ Support/com.example.codelabApp`.

### Безопасность

- Сканирование секретов `gitleaks` и pre-commit-хук перед каждым коммитом.
