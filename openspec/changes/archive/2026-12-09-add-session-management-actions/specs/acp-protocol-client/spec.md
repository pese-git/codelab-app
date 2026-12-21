## ADDED Requirements

### Requirement: Объявление и вызов session actions

`codelab_client_acp` SHALL добавлять в `InitializeRequest.clientCapabilities._meta.codelab` расширение `sessionActions: {"version": 1}` (по образцу `tasks`/`subagents`/`usage`, design.md change `add-subagents-and-tasks` D9/D21, change `add-usage-extension` D3). Клиент SHALL считать расширение доступным, только если агент подтвердил его в `agentCapabilities._meta.codelab.sessionActions` с `version`, равным целому `1` (строгое сравнение, терпимый разбор блока `_meta.codelab`, как у прочих расширений). Одно согласование покрывает все три by-id метода. Других полей вне `_meta` для этого клиент НЕ SHALL добавлять.

При доступном расширении клиент SHALL уметь отправлять клиент→агент запросы `_codelab/session/rename {sessionId, cwd, title}`, `_codelab/session/archive {sessionId, cwd, archived}` и `_codelab/session/delete {sessionId, cwd}` и возвращать вызывающему успех или типизированную ошибку с `data.codelab.reason` (включая `sessionBusy`). Запросы SHALL привязываться к текущему поколению соединения; при недоступном расширении клиент SHALL NOT отправлять эти методы. Параметры строятся как сырой map, без добавления полей в стандартные типы ACP (design.md D2).

Клиент SHALL читать признак `archived` из `_meta.codelab` и SHALL трактовать отсутствие (или не-`bool`) ключа `archived` по-разному в зависимости от типа кадра (design.md D20):

- **элемент `session/list` — полный снимок:** отсутствие ключа `archived` означает `archived: false` (авторитетное значение из `summarize`, перечитанного из журнала);
- **`session_info_update` — дельта-кадр:** отсутствие ключа `archived` означает **«без изменений»** — прежнее значение признака сохраняется, не сбрасывается в `false`. Дельта-семантику для ключа расширения `_meta.codelab.archived` задаёт само расширение `sessionActions` **по аналогии** с частичным обновлением ACP `SessionInfoUpdate` (`17-Schema.md`: «All fields are optional to support partial updates» — относится к объявленным полям `title`/`updatedAt`); для `_meta` ACP предписывает не делать допущений о значениях (`15-Extensibility.md`), поэтому правило «нет ключа → без изменений» для этого ключа определяет расширение, а не базовый ACP.

Единое правило «нет ключа → `false`» для обоих кадров НЕ SHALL применяться: title-only `session_info_update` (например при переименовании) не несёт ключа `archived`, и трактовка «нет ключа → `false`» разархивировала бы сессию при rename. Признак `archived` из `session/list` авторитетен только при согласованном `sessionActions`; без него он в списке отсутствует и `isArchived` выводится из client-local `archivedLocal` (acp-client-kit).

#### Scenario: Расширение объявлено в initialize

- **WHEN** клиент посылает `initialize`
- **THEN** `clientCapabilities._meta.codelab` содержит `sessionActions: {"version": 1}` среди согласованных расширений, остальные поля `clientCapabilities` не меняются

#### Scenario: Доступность по подтверждению агента

- **WHEN** агент отвечает `agentCapabilities._meta.codelab.sessionActions: {"version": 1}`
- **THEN** клиент считает переименование, архивирование и удаление доступными и отправляет соответствующие `_codelab/session/*` запросы

#### Scenario: Агент не подтвердил расширение

- **WHEN** агент не вернул `sessionActions` в `agentCapabilities._meta.codelab`
- **THEN** клиент считает переименование, архивирование и удаление недоступными и не отправляет `_codelab/session/rename`, `_codelab/session/archive` и `_codelab/session/delete`

#### Scenario: Апдейт без ключа archived не разархивирует

- **WHEN** сессия архивирована (`isArchived` истинно), и приходит title-only `session_info_update` без ключа `_meta.codelab.archived` (например после переименования)
- **THEN** признак `archived` сессии сохраняется (остаётся истинным), кадр без ключа трактуется как «без изменений», а не как `archived: false`

#### Scenario: Элемент списка без ключа archived — не архивная

- **WHEN** в элементе `session/list` при согласованном `sessionActions` нет ключа `_meta.codelab.archived`
- **THEN** клиент трактует сессию как `archived: false` (авторитетный снимок)
