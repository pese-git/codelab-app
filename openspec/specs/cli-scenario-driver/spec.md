# cli-scenario-driver Specification

## Purpose
Драйвер фикстур `codelab test-scenario` проигрывает golden-фикстуры ACP против агента любого профиля (`codelab-agent`, сторонний агент, агент-повторитель) тем же алгоритмом, что тесты агента, и печатает `PASS|FAIL|SKIP` с расхождением кадров (H-04). Устройство — `docs/architecture/proposals/dart-agent-and-clients/09-11-stage-6-cli-mvp.md`, формат фикстур — `docs/architecture/proposals/agent-core/14-golden-fixtures.md`.
## Requirements
### Requirement: Команда test-scenario
`codelab test-scenario <файл-или-папка>... [--agent <профиль>] [--filter <glob по id>] [--timeout <длительность>]` SHALL проигрывать golden-фикстуры ACP (формат `agent-core-architecture` §14, загрузчик `codelab_acp_testing`) против агента, которого задаёт профиль подключения, через `runAgentFixtureOver` (H-04).

Без `--agent` агент SHALL выбираться так же, как во всём CLI (capability `codelab-cli`, «Профили подключения CLI»; design.md change `add-app-settings-shell`, D21; D13, п. 7 change `add-embedded-agent-mode`): всегда встроенный агент, как с `--agent embedded`; `--agent default` — алиас `--agent embedded`: встроенный агент; запись из `profiles.json` для выбора не используется. Файл читается только ради предупреждения о старой записи `default` (codelab-cli), и любая ошибка этого чтения игнорируется. Без `--agent` драйвер НЕ SHALL читать `profiles.json`; битый `profiles.json` при `--agent <id>` SHALL давать код `64` с причиной. О неявном выборе встроенного агента драйвер не сообщает отдельной строкой (D13, п. 8).

Для каждой фикстуры SHALL:
1. пропускать с пометкой `SKIP` и причиной фикстуру без роли `agent` и фикстуру с `setup.transport` (её играет транспортный драйвер `codelab-agent` против процесса бинаря);
2. запускать агента по профилю заново для каждой фикстуры:
   - **`{fixture}`.** Подстрока `{fixture}` в аргументах профиля `stdio:` SHALL заменяться путём файла фикстуры: такой агент (например, агент-повторитель) получает фикстуру целиком, и её блок `llm` не требует передачи.
   - **`codelab-agent`.** Для профиля `stdio:`, команда которого — `codelab-agent`, блок `llm` SHALL записываться во временный файл и передаваться флагом `--llm-script` вместе с временным журналом сессий `--sessions-dir`, `setup.mode` — флагом `--permission-mode`.
   - **`embedded`.** Для профиля `embedded` агент SHALL открываться в процессе CLI открывателем `scriptedEmbeddedAgentOpener` (`package:codelab_embedded/testing.dart`, импорт только из `lib/src/scenario/`):
     - блок `llm` фикстуры передаётся как сценарий модели;
     - профиль хоста — `setup.profile` фикстуры (по умолчанию `agent-serve`: файлы и команды через клиента-драйвер, как у бинаря по stdio);
     - режим — `setup.mode`;
     - журнал сессий и `CODELAB_HOME` — во временной папке фикстуры, которая удаляется после неё вместе с `dispose` агента (design.md change `add-embedded-agent-mode`, D8).
   - **Пропуски `codelab-agent` и `embedded`.** Фикстура с `setup.sessions`, `setup.config`, `setup.web` или профилем вне множества, которое поддерживает агент, SHALL пропускаться с причиной. Для `codelab-agent` это множество — `agent-serve`, для `embedded` — `agent-serve` и `embedded-cli`.
   - **Фон через терминал клиента.** Для `codelab-agent` и `embedded` фикстура, у которой профиль хоста — `agent-serve` (явно или по умолчанию), а сценарий модели вызывает `exec` с `run_in_background: true`, SHALL пропускаться с причиной `background commands through the client terminal depend on the harness clock and job ids`: сценарий адресует задачу id, который эти агенты берут у случайного генератора, а опрос `terminal/output` идёт по их системным часам (design.md change `add-background-jobs`, D15.6). Такую фикстуру играет агентский прогон `conformance:agent`. Фикстура фонового запуска с профилем `embedded-cli` под правило не попадает.
   - **Поток вывода фоновых задач.** Для `codelab-agent` и `embedded` фикстура, у которой клиент объявляет `_meta.codelab.background` (`setup.clientCapabilities`), а сценарий модели вызывает `exec` с `run_in_background: true`, SHALL пропускаться с причиной `background output stream depends on the harness clock and job ids`: эти агенты запускают настоящий процесс, и разбиение вывода на уведомления `_codelab/background/output` зависит от их системных часов, а id задачи — от случайного генератора (design.md change `stream-background-job-output`, D8). Такую фикстуру играют `conformance:agent` и `conformance:client`. Фикстура фонового запуска без `background` (`acp/tool-exec-background-local`) под правило не попадает.
   - **Сторонний агент.** Для другого агента без `{fixture}` фикстура с блоком `llm` SHALL пропускаться с причиной.
   - **`setup.mcp`.** Фикстура с непустым `setup.mcp` SHALL пропускаться для любого агента, который не получает фикстуру через `{fixture}` (`codelab-agent`, `embedded`, сторонний агент, профиль `ws:`), с причиной `setup.mcp cannot be passed to the agent process`: fake MCP-серверы живут в памяти агентского прогона и агенту не передаются (design.md change `add-agent-mcp-client`, D15). Агент-повторитель с `{fixture}` такую фикстуру играет;
3. проигрывать кадры клиента и сравнивать нормализованные кадры агента по правилам корпуса; при первом расхождении — `FAIL` с диффом ожидаемого и фактического кадра.

`--timeout` (по умолчанию `30s`) SHALL ограничивать ожидание кадра агента.

#### Scenario: Корпус против агента-повторителя
- **WHEN** `test-scenario` запускается на корпусе против процессного `FixtureReplayAgent` с `{fixture}` в аргументах профиля
- **THEN** каждая фикстура с ролью `agent` без `setup.transport` даёт `PASS`, остальные — `SKIP`, код выхода `0`

#### Scenario: Корпус против встроенного агента
- **WHEN** выполняется `codelab test-scenario packages/dart/codelab_acp_testing/fixtures/acp --agent embedded`
- **THEN** ни одна фикстура не даёт `FAIL`, пропущенные имеют причину, код выхода `0`, ни один дочерний процесс агента не запущен

#### Scenario: Без --agent и без профиля default
- **WHEN** выполняется `codelab test-scenario packages/dart/codelab_acp_testing/fixtures/acp` с временным `CODELAB_HOME` без `profiles.json`
- **THEN** фикстуры играются против встроенного агента, как с `--agent embedded`: ни одна не даёт `FAIL`, код `0`, ни один дочерний процесс агента не запущен

#### Scenario: Без --agent при профиле default
- **WHEN** `profiles.json` содержит профиль `default` с агентом-повторителем и `{fixture}` в аргументах, и `test-scenario` запускается без `--agent`
- **THEN** фикстуры играются против встроенного агента, процесс из профиля `default` не запускается

#### Scenario: --agent default — встроенный агент
- **WHEN** тот же `profiles.json`, и `test-scenario` запускается с `--agent default`
- **THEN** фикстуры играются против встроенного агента, как с `--agent embedded`; процесс из записи `default` не запускается, а stderr содержит одно предупреждение о проигнорированной записи

#### Scenario: Без --agent битый profiles.json
- **WHEN** `profiles.json` в `CODELAB_HOME` — не JSON, и `test-scenario` запускается без `--agent`
- **THEN** фикстуры играются против встроенного агента, код выхода не `64`

#### Scenario: Сторонний агент и сценарий модели
- **WHEN** профиль — сторонний агент без `{fixture}`, а у фикстуры есть блок `llm`
- **THEN** строка фикстуры — `SKIP` с причиной, агент не запускается

#### Scenario: Испорченный ожидаемый кадр
- **WHEN** у фикстуры изменён ожидаемый кадр агента
- **THEN** строка фикстуры — `FAIL` с диффом кадров, код выхода `1`

#### Scenario: Фильтр
- **WHEN** передан `--filter 'acp/session-*'`
- **THEN** проигрываются только фикстуры с подходящим id

#### Scenario: Фикстура с fake MCP-серверами
- **WHEN** `test-scenario` проигрывает `acp/mcp-stdio-tool-call` (непустой `setup.mcp`) против профиля `stdio:` с командой `codelab-agent` или против `embedded`
- **THEN** строка фикстуры — `SKIP` с причиной `setup.mcp cannot be passed to the agent process`, агент не запускается

#### Scenario: Повторитель играет фикстуру с MCP
- **WHEN** профиль — агент-повторитель с `{fixture}` в аргументах, а у фикстуры непустой `setup.mcp`
- **THEN** фикстура проигрывается, а не пропускается

#### Scenario: Фоновая фикстура через терминал клиента
- **WHEN** `test-scenario` проигрывает `acp/tool-exec-background-terminal` (профиль хоста `agent-serve`, сценарий вызывает `exec` с `run_in_background: true`) против `embedded` или профиля `stdio:` с командой `codelab-agent`
- **THEN** строка фикстуры — `SKIP` с причиной `background commands through the client terminal depend on the harness clock and job ids`, агент не запускается; `acp/tool-exec-background-local` (профиль `embedded-cli`) против `embedded` проигрывается

#### Scenario: Фоновая фикстура с потоком background
- **WHEN** `test-scenario` против `embedded` или профиля `stdio:` с командой `codelab-agent` проигрывает `acp/tool-exec-background-local-stream` (профиль хоста `embedded-cli`, клиент объявляет `background`, сценарий вызывает `exec` с `run_in_background: true`)
- **THEN** строка фикстуры — `SKIP` с причиной `background output stream depends on the harness clock and job ids`, агент не запускается; `acp/tool-exec-background-local` против `embedded` проигрывается (`apps/codelab_cli`, `agent_connector_skip_test.dart`)

### Requirement: Вывод и коды выхода test-scenario
Драйвер SHALL печатать в stdout строку `PASS|FAIL|SKIP <id> (<время>)` на фикстуру в порядке id, дифф `FAIL` — под строкой фикстуры, и итог `<passed> passed, <failed> failed, <skipped> skipped`. Код выхода SHALL быть:
- `0` — нет `FAIL` и сыграна хотя бы одна фикстура (`PASS`);
- `1` — есть хотя бы один `FAIL`, агент не запустился или не сыграна ни одна фикстура: все пропущены (`SKIP`) или фильтр не выбрал ни одной. Последний случай — для любого агента; в stderr SHALL печататься `codelab: no fixtures were played`, итоговая строка в stdout остаётся. Иначе прогон, который ничего не проверил (забытый `{fixture}`, опечатка в `--filter`), выглядел бы успешным (design.md change `add-embedded-agent-mode`, D13, п. 10);
- `64` — ошибка использования (нет пути, путь не существует, неверный профиль, битый файл фикстуры, битый `profiles.json`).

#### Scenario: Битая фикстура
- **WHEN** путь указывает на файл, который не проходит загрузчик фикстур
- **THEN** в stderr — путь и причина `FixtureFormatException`, код выхода `64`

#### Scenario: Все фикстуры пропущены
- **WHEN** `test-scenario` проигрывает только `acp/mcp-stdio-tool-call` против `--agent embedded`
- **THEN** строка фикстуры — `SKIP` с причиной, итог `0 passed, 0 failed, 1 skipped`, в stderr — `codelab: no fixtures were played`, код выхода `1`

#### Scenario: Фильтр не выбрал фикстур
- **WHEN** передан `--filter 'acp/no-such-*'`, которому не соответствует ни одна фикстура
- **THEN** итог `0 passed, 0 failed, 0 skipped`, в stderr — `codelab: no fixtures were played`, код выхода `1`

### Requirement: Ошибка запуска агента в test-scenario без аргументов
Если агент фикстуры не запускается, строка `FAIL` драйвера (`the agent did not run the fixture: <причина>`) SHALL называть причину без аргументов команды агента: для `ProcessException` — только текст ОС (`ProcessException.message`), для остальных ошибок — прежний `describeFailure` (design.md change `redact-cli-stdio-profile-args`, D9). Значения аргументов stdio-профиля, в том числе подставленный путь `{fixture}`, НЕ SHALL попадать в stdout и stderr драйвера; код выхода `1` не меняется.

#### Scenario: Несуществующая команда агента
- **WHEN** запускается `codelab test-scenario <каталог фикстур> --agent 'stdio:/nonexistent/agent --api-key sk-test-leak-0123456789 sk-test-leak-0123456789 {fixture}'`
- **THEN** строки фикстур — `FAIL` с причиной `the agent did not run the fixture: …`, код выхода `1`; ни stdout, ни stderr не содержат `sk-test-leak-0123456789`, `--api-key` и `Command:`

### Requirement: JUnit-отчёт test-scenario
`codelab test-scenario … --junit <файл>` SHALL записывать отчёт прогона в формате JUnit XML. Это машинный отчёт для проверки доказательств матрицы целей: design.md change `switch-default-agent-to-dart`, D8; `dart-agent-and-clients` §9.11.

**Открытие файла.** Путь SHALL открываться на запись до запуска первого агента. Если открыть его нельзя, драйвер SHALL завершаться кодом `64` с текстом `codelab: cannot write --junit <путь>: <текст ОС>` в stderr, и агент НЕ SHALL запускаться.

**Путь отчёта.** Путь SHALL быть отсутствующим или обычным файлом; symlink, каталог и устройство SHALL давать код `64` до запуска агента. Папка отчёта SHALL допускать запись (проверяется до запуска агента тем же способом, что итоговая запись). Существующий файл НЕ SHALL изменяться, если прогон не дошёл до записи отчёта. Запись отчёта SHALL быть атомарной: через временный файл в папке отчёта и переименование.

**Схема.**
- Корень `<testsuites>` содержит один `<testsuite name="codelab test-scenario">` с атрибутами `tests`, `failures`, `skipped` и `time` в секундах.
- На каждую фикстуру — один `<testcase classname="acp" name="<id фикстуры>" time="<секунды>">`, в том же порядке id, что строки stdout:
  - строке `FAIL` соответствует вложенный `<failure message="<первая строка причины>">` с диффом или причиной в тексте элемента;
  - строке `SKIP` — `<skipped message="<причина>"/>`.
- Символы `&`, `<`, `>`, `"` и `'` SHALL экранироваться. Символы, недопустимые в XML 1.0, SHALL заменяться на `U+FFFD`.

**Когда пишется файл.** Файл SHALL записываться после последней фикстуры и в тех случаях, когда:
- есть `FAIL`;
- агент не запустился;
- не сыграна ни одна фикстура (пустой `testsuite`).

Строки stdout, итог и коды выхода (требование «Вывод и коды выхода test-scenario») SHALL оставаться прежними.

**Чего нет в файле.** Значения аргументов stdio-профиля, в том числе подставленный путь `{fixture}`, НЕ SHALL попадать в файл — то же правило, что для stdout и stderr (требование «Ошибка запуска агента в test-scenario без аргументов»).

#### Scenario: Отчёт прогона против встроенного агента
- **WHEN** выполняется `codelab test-scenario packages/dart/codelab_acp_testing/fixtures/acp --agent embedded --junit <tmp>/r.xml`
- **THEN** `<tmp>/r.xml` содержит по одному `testcase` на каждую строку `PASS|FAIL|SKIP` stdout, атрибуты `testsuite` совпадают с итоговой строкой, а у фикстуры `acp/mcp-stdio-tool-call` есть `skipped` с причиной `setup.mcp cannot be passed to the agent process`

#### Scenario: FAIL в отчёте
- **WHEN** у фикстуры изменён ожидаемый кадр агента, и прогон идёт с `--junit`
- **THEN** у её `testcase` есть `failure` с диффом, код выхода `1`, файл записан

#### Scenario: Ни одна фикстура не сыграна
- **WHEN** передан `--filter 'acp/no-such-*'` вместе с `--junit <tmp>/r.xml`
- **THEN** код выхода `1`, а `<tmp>/r.xml` содержит `testsuite` с `tests="0"`

#### Scenario: Файл нельзя открыть
- **WHEN** передан `--junit /nonexistent-dir/r.xml`
- **THEN** код выхода `64`, stderr содержит `codelab: cannot write --junit /nonexistent-dir/r.xml:`, и ни один агент не запущен

#### Scenario: Путь отчёта — symlink
- **WHEN** `--junit` указывает на symlink
- **THEN** код выхода `64`, ни один агент не запущен, цель symlink не изменена

#### Scenario: Аргументы агента не попадают в отчёт
- **WHEN** выполняется `codelab test-scenario <каталог фикстур> --agent 'stdio:/nonexistent/agent --api-key sk-test-leak-0123456789 {fixture}' --junit <tmp>/r.xml`
- **THEN** у `testcase` есть `failure` с причиной `the agent did not run the fixture: …`, а файл не содержит `sk-test-leak-0123456789`, `--api-key` и путь фикстуры

#### Scenario: Экранирование
- **WHEN** причина пропуска или дифф содержит `<`, `&` и управляющий символ `U+0001`
- **THEN** файл — корректный XML: `<` и `&` экранированы, `U+0001` заменён на `U+FFFD`

