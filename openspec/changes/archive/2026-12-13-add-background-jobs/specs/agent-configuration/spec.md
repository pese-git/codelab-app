## ADDED Requirements

### Requirement: Раздел jobs
Схема конфига SHALL содержать ключи фоновых команд (design.md change `add-background-jobs`, D12; §17.9.12):

| Ключ | Тип | По умолчанию | Диапазон | Итерация |
|---|---|---|---|---|
| `jobs.enabled` | bool | `true` | — | 1 |
| `jobs.max_running` | int | `4` | 1–16 | 1 |
| `jobs.max_duration` | duration | `8h` | 1m–168h | 1 |
| `jobs.buffer_bytes` | int | `1048576` | 65536–16777216 | 1 |
| `jobs.poll_interval` | duration | `5s` | 1s–60s | 3 |

`jobs.log_max_bytes` SHALL оставаться ключом с `applied: false` и давать `config.key.not_applied`. Раздел `jobs` SHALL перестать быть разделом «после MVP» целиком.

Верхняя граница `jobs.max_duration` записывается как `168h` (7 суток): разборщик длительностей конфигурации знает единицы `ms`, `s`, `m`, `h`, суффикса суток у него нет, и этот change его не добавляет. Запись `7d` разборщик не принимает; документы и описания пишут `168h`.

Типизированный вид раздела — `CoreConfig.jobs` типа `JobsConfig` с полями `enabled`, `maxRunning`, `maxDuration`, `bufferBytes`, `pollInterval` (по образцу `SubagentsConfig`; design.md change `add-background-jobs`, D12).

Правила:
- значение вне диапазона или неверного типа SHALL давать `ConfigIssue` с путём ключа, строкой и столбцом, а не исключение; как у раздела `subagents` и любой проблемы загрузки, `ConfigLoadResult` тогда не содержит снимка (`config: null`, требование «Конфигурация ядра без файловой системы»): `config check` печатает проблему, `serve` и встроенный агент не стартуют, перезагрузка даёт исход `failed` и сохраняет прежний снимок; значение по умолчанию вместо ошибочного НЕ SHALL подставляться молча;
- недоверенный проектный слой SHALL только ужесточать: `enabled: false` и меньшие `max_running`, `max_duration`, `buffer_bytes`; смягчение и любой `poll_interval` из недоверенного проекта SHALL отбрасываться с логом `config.project.untrusted_key` (`poll_interval` — нагрузка на клиента, а не лимит, который можно только ужесточить). Доверенный проект (`trusted_projects`) задаёт ключи `jobs.*`, в том числе `poll_interval`, как любой другой слой;
- `jobs.enabled` — ключ перезапуска: после `reloadConfig` применённый снимок SHALL сохранять прежнее значение до перезапуска агента (ключ попадает в `ConfigApplyReport.restartRequiredKeys`, требование `agent-runtime` «Живая перезагрузка конфигурации»), поэтому сессии, открытые после перезагрузки, получают или не получают фоновый режим по прежнему значению; прочие ключи фиксируются при открытии сессии и SHALL применяться к сессиям, открытым после загрузки или перезагрузки конфигурации: схема `exec` открытой сессии (описание `timeout` с `jobs.max_duration`) не меняется, идущие задачи сохраняют свои срок и буфер (design.md change `add-background-jobs`, D12).

`SettingsRegistry` SHALL содержать дескрипторы этих ключей: `jobs.enabled` — `scope: shared`, `restartRequired: true`; прочие — `fileOnly`; `min`/`max` совпадают со схемой.

#### Scenario: Умолчания
- **WHEN** конфиг пустой
- **THEN** `CoreConfig.jobs` — `enabled: true`, `max_running: 4`, `max_duration: 8h`, `buffer_bytes: 1048576`, `poll_interval: 5s`; проблем `config.key.not_applied` для этих ключей нет

#### Scenario: Диапазон
- **WHEN** глобальный слой задаёт `jobs.max_running: 0`, затем `17`, затем `2` (три отдельные загрузки)
- **THEN** первые две загрузки дают ровно один `ConfigIssue` с путём `jobs.max_running` и `config: null`; третья проходит без проблем, `CoreConfig.jobs.maxRunning` — 2

#### Scenario: Границы длительности
- **WHEN** глобальный слой задаёт `jobs.max_duration` значениями `1m`, `60s`, `168h`, `10080m`, а затем `59s`, `0s`, `169h`, `10081m`
- **THEN** первые четыре принимаются; каждое из последних четырёх даёт `ConfigIssue` с путём `jobs.max_duration` и `config: null`

#### Scenario: jobs.enabled ждёт перезапуска
- **WHEN** агент запущен с `jobs.enabled: true`, затем конфигурация перезагружается с `jobs.enabled: false`, и открывается новая сессия
- **THEN** `restartRequiredKeys` отчёта перезагрузки — `[jobs.enabled]`; новая сессия получает фоновый режим по применённому снимку (`enabled: true`), лога `job.session_off` с `reason: config_disabled` нет

#### Scenario: Проект только ужесточает
- **WHEN** глобальный слой задаёт `jobs.max_running: 2`, а недоверенный проект — `jobs.max_running: 8` и `jobs.enabled: false`
- **THEN** итог — `max_running: 2` с логом `config.project.untrusted_key`, `enabled: false`

#### Scenario: Период опроса и доверие проекта
- **WHEN** глобальный слой задаёт `jobs.poll_interval: 10s`; в первой загрузке недоверенный проект задаёт `jobs.poll_interval: 1s`, во второй тот же проект внесён в `trusted_projects`
- **THEN** первая загрузка даёт `pollInterval` 10 с и лог `config.project.untrusted_key` с ключом `jobs.poll_interval`; вторая — `pollInterval` 1 с без этого лога; дескриптор реестра `jobs.poll_interval` — `fileOnly`, `min` `1s`, `max` `60s` (`config_jobs_test.dart`, `settings_registry_jobs_test.dart`)

#### Scenario: Ключ журнала вывода не применяется
- **WHEN** глобальный слой задаёт `jobs.log_max_bytes: 2097152`
- **THEN** загрузка даёт `config.key.not_applied` для `jobs.log_max_bytes`, остальные ключи `jobs.*` применяются

#### Scenario: Лимиты фиксируются при открытии сессии
- **WHEN** сессия открыта при `jobs.max_duration: 10m`, затем конфигурация перезагружается с `jobs.max_duration: 2h`, и открывается вторая сессия
- **THEN** описание `timeout` в схеме `exec` первой сессии по-прежнему заканчивается `are 600.`, её новая фоновая команда без `timeout` получает срок 600 с; у второй сессии — `are 7200.` и срок 7200 с
