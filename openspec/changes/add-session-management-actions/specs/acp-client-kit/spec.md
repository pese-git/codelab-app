## ADDED Requirements

### Requirement: Провайдер session-операций

`codelab_client_core` SHALL предоставлять единый интерфейс `SessionOperationsProvider` для агент-сторонних операций над сессией, резолвящийся по `ConnectionProfile` текущего соединения и работающий поверх ACP одинаково во всех режимах соединения (встроенный агент через `InProcessAcpLink`, локальный процесс через stdio, удалённый агент через WebSocket). Провайдер SHALL нести операции `list`, `load`, `rename`, `archive` и `delete` и SHALL оставлять место для операций волны 2 (`fork`/`branch`/`rewind`/`label`), не меняя контракта при их добавлении (design.md change `add-session-management-actions`, D12).

Ни одна операция провайдера НЕ SHALL обращаться к файловой системе клиента и НЕ SHALL строить локальный путь к журналу: по проводу идут только `sessionId`, `cwd` (абсолютный на хосте агента), заголовок и аргументы; отображение в путь хранилища — забота агента (D13). Для встроенного агента это тот же ACP-путь через `InProcessAcpLink`, а не прямой доступ к хранилищу журнала.

Провайдер SHALL быть фасадом над существующим соединением (`AcpClientApplication`) и НЕ SHALL вести собственный источник истины для списка сессий и `SessionView`: ими владеет рабочее пространство, провайдер лишь исполняет операции и возвращает результат или типизированную ошибку. `renameSession`/`deleteSession` рабочего пространства — операции этого провайдера, а не параллельный путь.

Все операции провайдера SHALL работать над сессией по `sessionId` **без её загрузки** (design.md D14): `rename(sessionId, title)`, `archive(sessionId, archived)` и `delete(sessionId)` действуют над любой сессией из списка, в том числе фоновой, не открывая её транскрипт и не делая активной. `rename` идёт расширением `_codelab/session/rename`, `archive` — `_codelab/session/archive`, `delete` — `_codelab/session/delete`; загрузка (`load`) остаётся отдельной операцией открытия транскрипта и для действий над сессией не требуется.

Провайдер SHALL публиковать на текущем соединении набор доступных операций («session operations capabilities»), вычисляемый из объявлений агента и пересчитываемый на каждом поколении соединения:

- `rename`, `archive` и `delete` — доступны, когда агент подтвердил расширение `_meta.codelab.sessionActions` (acp-protocol-client): одно согласование на все три by-id метода;
- `list`/`load` — по `sessionCapabilities.list`/`loadSession`;
- организация (pin/unread) — всегда (клиентская возможность, capability «Организация сессий клиента»);
- архив как состояние сессии на агенте доступен только при подтверждённом `sessionActions`; без него провайдер SHALL деградировать к client-local «скрыть только здесь» через `SessionOrganizationStore.archivedLocal` (design.md D4), а не слать `_codelab/session/archive`.

Разные режимы и агенты МОГУТ давать разный набор; потребитель (UI) SHALL деградировать корректно — операция без возможности не предлагается. Интерфейс провайдера SHALL быть точкой расширения: иной транспорт (например REST-реализация, D15) SHALL добавляться как альтернативный бэкенд провайдера без изменения потребителя; волна 1 REST не вводит.

#### Scenario: Один путь операций во всех режимах

- **WHEN** рабочее пространство подключено к встроенному агенту, затем к локальному процессу по stdio, затем к удалённому агенту по WebSocket, и в каждом случае вызывается `rename`/`delete`
- **THEN** операции идут через `SessionOperationsProvider` поверх ACP без обращения к файловой системе клиента, а их доступность определяется набором возможностей текущего соединения

#### Scenario: Набор возможностей зависит от соединения

- **WHEN** на одном соединении агент подтвердил расширение `sessionActions`, а на другом — нет
- **THEN** на первом провайдер сообщает доступность `rename` и `delete`, на втором — нет, и набор пересчитывается при смене поколения соединения

#### Scenario: Удалённая сессия: операции без локального пути

- **WHEN** соединение — WebSocket к удалённому агенту, журнал сессии на удалённом хосте, и вызываются `rename` и `delete`
- **THEN** клиент шлёт только `sessionId`, `cwd` и заголовок/аргументы, не строит локальный путь к журналу; containment и права применяет удалённый агент; запоздавший `session_info_update`/страница `session/list` удалённой сессии гасятся tombstone поколения

#### Scenario: Архив деградирует без расширения

- **WHEN** агент не подтвердил `sessionActions`, и пользователь архивирует сессию
- **THEN** провайдер не шлёт `_codelab/session/archive`, а ставит client-local флаг `archivedLocal` в `SessionOrganizationStore`; архив действует только на этом клиенте

### Requirement: Переименование, архивирование и удаление сессии через kit

`codelab_client_core` SHALL предоставлять в API рабочего пространства операции `renameSession(sessionId, title)`, `archiveSession(sessionId, archived)` и `deleteSession(sessionId)` — операции провайдера по `sessionId` **без загрузки** сессии (design.md D14), применимые к любой сессии из списка, включая фоновую. `SessionView` SHALL нести производные признаки:

- `canRename` — истинно, когда агент подтвердил расширение `sessionActions` (capability acp-protocol-client);
- `canArchive` — истинно при `Ready` (при подтверждённом `sessionActions` архив идёт на агент, иначе деградирует к client-local, capability провайдера); ложно без `Ready`, так как провайдер требует `Ready` и для client-local ветки (design.md D21);
- `canDelete` — истинно, когда агент подтвердил расширение `sessionActions` и сессия не занята ходом так, чтобы удаление было отклонено.

Эти же производные признаки `canRename`/`canArchive`/`canDelete` SHALL нести и строки списка `SessionSummaryView` — чтобы хост строил контекстное меню над **не загруженной** строкой, у которой `SessionView` нет (design.md D21). Для не загруженной строки признаки SHALL равняться `SessionView.can*` загруженной сессии и SHALL выводиться ядром клиента (как `isPinned`/`isArchived`/`isUnread` этой же строки), а не хостом; хост их только отображает (`codelab_client_core/AGENTS.md`). Признаки, зависящие от провайдера (`canRename`, `canDelete`, `canArchive`), SHALL быть ложны, пока соединение не `Ready` (провайдер требует `Ready`, в том числе для client-local архива, design.md D21); при `Ready` `canArchive` истинно всегда (на агенте или client-local). Правило «сессия занята ходом» для `canDelete` SHALL делиться одной функцией между `SessionView` и `SessionSummaryView`, чтобы они не разошлись. Признаки SHALL пересчитываться на каждом поколении соединения.

Публичный `ClientWorkspace.sessionOperations` (возвращающий `SessionOperationsProvider`) SHALL оставаться аксессором провайдера для kit и резолва по профилю (capability «Провайдер session-операций»), но NOT SHALL быть источником доступности пунктов меню: его `capabilities` — живой нереактивный набор, пустой без `Ready`, и не несёт правила занятости для `canDelete`. Источник меню — признаки `can*` строки/`SessionView` (design.md D21).

`renameSession` SHALL слать `_codelab/session/rename` с `cwd` сессии и заголовком, не загружая сессию и не делая её активной. Для **открытой** сессии заголовок в `SessionView` обновляется из живого `session_info_update`. Для **не открытой** сессии живого события нет (проекция агента эмитится только у открытой, agent-runtime), поэтому при успешном ответе kit SHALL применять новый заголовок к элементу списка оптимистично и согласовывать его следующим `session/list` (который перечитывает journal); второго долгоживущего источника истины для заголовка kit NOT SHALL заводить (design.md D1). Страница `session/list`, запрошенная до ответа, но пришедшая после, NOT SHALL откатывать применённое значение — та же защита поколения, что у tombstone удаления.

`archiveSession` при подтверждённом `sessionActions` SHALL слать `_codelab/session/archive` с `cwd` сессии и `archived`, не загружая сессию; признак `isArchived` в `SessionView` для открытой сессии обновляется из `session_info_update`, для не открытой — применяется оптимистично по успешному ответу и согласуется следующим `session/list` (источник истины — агент), без второго долгоживущего источника истины и без отката запоздавшей страницей `session/list`. При неподтверждённом `sessionActions` `archiveSession` SHALL ставить client-local `archivedLocal` в `SessionOrganizationStore` и не слать запрос (design.md D4).

`deleteSession` SHALL слать `_codelab/session/delete` с `cwd` сессии; при успехе сессия SHALL убираться из списка и очищаться из `SessionOrganizationStore` (capability «Организация сессий клиента»); если удаляемая сессия активна, активной SHALL становиться отсутствие сессии (стартовый экран). Ошибку `sessionBusy` kit SHALL возвращать вызывающему, не меняя список.

`renameSession` и `deleteSession` SHALL быть недоступны (возвращать типизированную ошибку без обращения к агенту), если расширение `sessionActions` не подтверждено; `archiveSession` в этом случае SHALL применять client-local деградацию, а не отказывать.

#### Scenario: rename/delete не-загруженной сессии

- **WHEN** в списке есть не загруженная сессия, и вызваны `renameSession(id, "Spike")` и затем `deleteSession(id)`
- **THEN** kit шлёт `_codelab/session/rename` и `_codelab/session/delete` по `sessionId`, сессия при этом не загружается и не становится активной, транскрипт не открывается

После успешного удаления kit SHALL держать `sessionId` удалённой сессии в tombstone текущего соединения, чтобы запоздавшие события её не воскрешали (`AGENTS.md` §9, §12): страница `session/list`, пришедшая после отправки удаления, SHALL NOT возвращать удалённую сессию в список; `session_info_update` или иной `session/update` удалённой сессии SHALL игнорироваться. Tombstone живёт до смены поколения соединения (переподключение/перезапуск агента), после чего список строится заново из `session/list`.

#### Scenario: Поздний апдейт не воскрешает удалённую сессию

- **WHEN** сессия удалена, и затем на том же соединении приходит `session_info_update` или страница `session/list`, содержащая её `sessionId`
- **THEN** сессия не возвращается в список, её строка не появляется снова

#### Scenario: Переименование обновляет заголовок

- **WHEN** вызван `renameSession(sessionId, "Fix reconnect race")` при подтверждённом `sessionActions`
- **THEN** kit шлёт `_codelab/session/rename` по `sessionId`, а заголовок сессии в `SessionView` обновляется из полученного `session_info_update`

#### Scenario: Архивирование идёт на агент при подтверждённом расширении

- **WHEN** вызван `archiveSession(sessionId, true)` при подтверждённом `sessionActions`
- **THEN** kit шлёт `_codelab/session/archive` по `sessionId` без загрузки, а `isArchived` в `SessionView` обновляется из полученного `session_info_update`/следующего `session/list`, не из клиентского хранилища

#### Scenario: Удаление активной сессии показывает отсутствие активной

- **WHEN** вызван `deleteSession` для активной сессии, и агент подтвердил расширение `sessionActions`
- **THEN** сессия исчезает из списка, её запись организации очищается, активной сессии нет

#### Scenario: Архив активной сессии снимает активную

- **WHEN** вызван `archiveSession(sessionId, true)` для активной сессии и операция успешна (на агенте или client-local)
- **THEN** `WorkspaceState.activeSessionId` становится `null` в самом состоянии kit, и снимок восстановления не содержит её как активную; хост не снимает активную сам, а только отображает состояние, поэтому после перезапуска архивная сессия не возвращается активной. Архив неактивной сессии и разархивирование (`archived: false`) `activeSessionId` не меняют

#### Scenario: Удаление занятой сессии возвращает sessionBusy

- **WHEN** `deleteSession` вызван для сессии с идущим ходом
- **THEN** kit возвращает ошибку с `reason: "sessionBusy"`, список сессий не меняется

#### Scenario: Признаки меню доступны для не загруженной строки

- **WHEN** в списке есть не загруженная строка `SessionSummaryView`, и агент подтвердил `sessionActions`
- **THEN** строка несёт `canRename`/`canArchive`/`canDelete`, равные `SessionView.can*` загруженной сессии (с учётом её `status` для `canDelete`), и хост строит меню по ним, не обращаясь к `ClientWorkspace.sessionOperations`

#### Scenario: Признаки провайдера ложны без Ready

- **WHEN** соединение не `Ready` (идёт переподключение), и строка сессии показана в сайдбаре
- **THEN** `canRename`, `canDelete` и `canArchive` строки ложны (провайдер требует `Ready` и для client-local архива), пункт `Pin` доступен; набор пересчитывается при переходе соединения в `Ready`

### Requirement: Организация сессий клиента

`codelab_client_core` SHALL владеть клиентским состоянием организации сессий через порт `SessionOrganizationStore`: на сессию — `pinned` и, как деградация для агентов без `sessionActions`, `archivedLocal`; ключ — identity агента (`ConnectionProfile.id` текущего соединения) плюс `sessionId` (design.md D4, D19). Признак архива при подтверждённом `sessionActions` — состояние сессии на агенте (capability «Провайдер session-операций»), а не поле этого хранилища; `archivedLocal` применяется только когда расширение не подтверждено. Хранилище SHALL персистить состояние между запусками (адаптер — `JsonFileSessionOrganizationStore` из `codelab_client_io`, файл `$CODELAB_HOME/session_organization.json`, атомарная запись, битый файл игнорируется) и SHALL сохранять для закреплённой сессии снимок `{title, cwd, updatedAt}`, чтобы закреплённую, но не подгруженную сессию можно было показать строкой «not loaded» (D7). `SessionView` SHALL отражать `isPinned`, `isArchived` (из признака агента при подтверждённом `sessionActions`, иначе из `archivedLocal`) и производный в памяти `isUnread` (D9); Cubit-ы app эти поля только отображают (`codelab_client_core/AGENTS.md`).

Порт `SessionOrganizationStore` — необязательный: когда адаптер не подключён, организация (pin/`archivedLocal`/снимок) живёт только в памяти запуска и не переживает перезапуск; `isPinned`/`isArchived`/`canArchive` при этом работают так же в рамках сессии приложения (persist — забота адаптера). Проброс настоящего адаптера в composition roots — задачи 1.7/1.8 (design.md D19).

Закрепление SHALL выполняться операцией рабочего пространства `setSessionPinned(sessionId, pinned)` (не операцией `SessionOperationsProvider`: pin — client-local состояние, а провайдер — агент-сторонний фасад, design.md D18). `setSessionPinned(id, true)` SHALL ставить `pinned` и сохранять снимок `{title, cwd, updatedAt}` из живой строки списка; `setSessionPinned(id, false)` SHALL снимать `pinned` и очищать снимок.

Строки «not loaded» закреплённых сессий SHALL фильтроваться по выбранному проекту: закреплённая не подгруженная сессия показывается, только если снимок её `cwd` совпадает с `projectDirectory` текущего рабочего пространства; при отсутствии выбранного проекта (`projectDirectory == null`) фильтр не применяется и показываются все закреплённые «not loaded» (так в коде: `project != null && snapshot.cwd != project` — строка отбрасывается).

`isUnread` SHALL выводиться из живого фонового статуса: ход не активной сессии завершился или у неё появился pending approval → `isUnread` истинно; активация сессии его снимает. Персист `isUnread` между запусками SHALL NOT вводиться в этой волне.

Удаление сессии (`deleteSession`) SHALL удалять её запись (`pinned`/`archivedLocal`/снимок) из `SessionOrganizationStore`. Кроме того, после успешного `deleteSession(id)` этот `id` SHALL отсутствовать в любой последующей записи снимка восстановления рабочего пространства — удалённая, но ещё не открытая в этом запуске сессия из снимка прошлого запуска NOT SHALL возвращаться строкой-призраком `notLoaded` после перезапуска (design.md D22). Это персистентный близнец очистки `SessionOrganizationStore`: tombstone поколения живёт в памяти и снимок восстановления не покрывает.

#### Scenario: Удалённая сессия не возвращается снимком восстановления

- **WHEN** в снимке прошлого запуска есть не открытая в этом запуске сессия, пользователь удаляет её `deleteSession`, затем клиент перезапускается
- **THEN** после перезапуска удалённая сессия не показывается строкой `notLoaded`: её `id` не попал в снимок восстановления

#### Scenario: Закрепление переживает перезапуск

- **WHEN** сессия закреплена, клиент перезапущен, и агент на старте ещё не вернул её в первой странице `session/list`
- **THEN** закреплённая сессия показана строкой «not loaded» из снимка `{title, cwd}` хранилища

#### Scenario: Not-loaded закрепления фильтруются по проекту

- **WHEN** выбран проект `A`, а в хранилище есть закреплённые не подгруженные сессии со снимком `cwd` = `A` и `cwd` = `B`
- **THEN** строкой «not loaded» показана только сессия с `cwd` = `A`; при отсутствии выбранного проекта показаны обе

#### Scenario: Непрочитанное снимается при активации

- **WHEN** у фоновой сессии завершился ход (`isUnread` истинно), и пользователь активирует её
- **THEN** `isUnread` этой сессии становится ложным

#### Scenario: Архив на агенте — не клиентский флаг

- **WHEN** сессия архивирована при подтверждённом `sessionActions`
- **THEN** её `isArchived` выводится из признака агента (`session/list`/`session_info_update`), запись `archivedLocal` в `SessionOrganizationStore` не ставится, а запрос `session/delete` не отправляется

#### Scenario: Архив деградирует к client-local без расширения

- **WHEN** агент не подтвердил `sessionActions`, и сессия архивирована
- **THEN** в `SessionOrganizationStore` ставится `archivedLocal`, `isArchived` истинно и персистится только на этом клиенте, `_codelab/session/archive` не отправляется
