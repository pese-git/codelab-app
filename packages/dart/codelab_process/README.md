# codelab_process

Завершение дерева дочерних процессов. Сигнал одному корню потомков не останавливает: команда `npm run dev` или `sh -c "server & wait"` запускает внуков, и после выхода корня они уходят к init. Пакет находит потомков по таблице процессов, останавливает всё дерево и не трогает чужие процессы.

Пакет общий для клиента и агента: им пользуются `codelab_acp_transports`, `codelab_client_io` и `codelab_agent_io`.

## Место в архитектуре

Пакет — лист графа зависимостей: чистый Dart с `dart:io`, `dependencies` — только `meta`, пакетов `codelab_*` он не знает. Сторона у него отсутствует (`codelab_<назначение>`, ADR-0002): ни клиентский, ни агентский слой. Из-за `dart:io` он не web-безопасен, и сторож не пускает его в основные барели web-безопасных пакетов.

```mermaid
flowchart LR
  transports["codelab_acp_transports (lib/src/io/)"] --> process["codelab_process"]
  clientio["codelab_client_io"] --> process
  agentio["codelab_agent_io"] --> process
  process --> meta["meta"]
```

Стрелки — зависимости из `pubspec.yaml`. Приложения, мосты (`codelab_embedded`, `codelab_setup`) и ядра зависимости от пакета не имеют: им нужны только итоги, а тип итога доходит через `codelab_client_io` (`stdioTreeLogger`). Правило сторожа — `packages/dart/codelab_architecture_tests/test/support/rules.dart`.

## Что внутри

| Часть | Для чего |
|---|---|
| `ProcessTree` | `snapshot(process, {limit})` снимает потомков, пока корень жив; `terminate(process, {snapshot, grace})` завершает корень и потомков |
| `ProcessTreeSnapshot` | снимок: статус и потомки (пары pid и время старта) |
| `ProcessTreeTermination` | итог: число потомков (`descendants`), число получивших `SIGKILL` (`killed`) и статус снимка (`snapshot`) |
| `ProcessTreeStatus` | статус снимка: `ok`, `failed`, `unsupported` |
| `ProcessIdentity` | пара (pid, время старта) |

Публичное API экспортирует `lib/codelab_process.dart`. Кто чем пользуется:

| Потребитель | Что завершает |
|---|---|
| `codelab_acp_transports` (`StdioAcpTransport`) | процесс stdio-агента при `close()` |
| `codelab_client_io` (`IoTerminalProcessRunner`) | процесс команды `terminal/*` при `terminal/kill`, `terminal/release` и выходе приложения |
| `codelab_agent_io` (`LocalExecutionEnv`, `HostProcess`, stdio-транспорт MCP) | `exec` по таймауту и отмене, фоновая задача, процесс `terminal/create` встроенного агента, stdio-сервер MCP |

Алгоритм, пара (pid, время старта), бюджет `ps`, отказ снимка, Windows и ограничения — в [документе об алгоритме](doc/01-algorithm.md). Как завершение дерева встроено в фоновые команды агента и выход из app — [`codelab_agent_core`, глава 14](../codelab_agent_core/doc/14-background-exec.md#закрытие-сессии-выход-из-приложения-и-дерево-процессов).

## Как использовать

```dart
import 'package:codelab_process/codelab_process.dart';

const tree = ProcessTree();

// Без заранее снятого снимка: корень жив.
final result = await tree.terminate(process);

// Если корень может выйти раньше (stdio-агент ждёт EOF): снимок до выхода.
final snapshot = await tree.snapshot(process);
// ... закрыть stdin, дождаться EOF ...
final done = await tree.terminate(process, snapshot: snapshot);
```

Снимок принимает `Process`, а не pid: так определяется, жив ли корень. Если корень уже вышел (до чтения таблицы или за время чтения), `snapshot` возвращает `ok` без потомков и без вызова `ps` — его pid мог достаться чужому процессу, и чужих детей снимок не берёт. Срок `limit` не больше 500 мс: большее значение усекается.

Исключений нет: если таблицу получить не удалось (нет `ps`, ненулевой код, срок, неполное чтение), корень всё равно завершается по handle, а в итоге `ProcessTreeTermination.snapshot` стоит `failed`. Итог содержит только числа (`descendants`, `killed`) и статус — pid и команд в нём нет; журнал пишет вызывающий.

## Пределы

- Потомки корня, который вышел до начала завершения, не завершаются: связь с корнем потеряна. Снимок надо брать, пока корень жив.
- Процессы, намеренно ушедшие из дерева (`setsid`, двойной `fork`), не находятся.
- На Windows состав дерева не сообщается (`ProcessTreeStatus.unsupported`): потомки вышедшего корня не завершаются.
- Системы, где `ps` лежит вне `/bin` и `/usr/bin` (NixOS, Guix), работают без обхода дерева: завершается только корень, статус снимка `failed`. Это решение change (Q6): `ps` ищется только по абсолютным путям, чтобы подложенный в `PATH` файл не запустился с правами клиента или агента.

Подробнее — в [документе об алгоритме](doc/01-algorithm.md).

## Тесты

```bash
cd packages/dart/codelab_process
fvm dart test
```

Модульные тесты идут через шов `ProcessTree.withSeams` (чтение таблицы, сигналы, `taskkill`, платформа): отказ `ps`, чужой pid в таблице и ветку Windows на настоящей таблице не получить. Тесты на реальных процессах запускают `/bin/sh`, помечены `testOn: '!windows'` и проверяют, что внук корня завершён.

Правила разработки — [`AGENTS.md`](AGENTS.md). Решения — change `add-client-process-tree-termination`, `design.md` D1–D8; архитектура платформенных границ — [`platform-integration.md`](../../../docs/architecture/platform-integration.md).
