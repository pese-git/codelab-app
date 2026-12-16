# AGENTS.md — codelab_process

Правила этого пакета дополняют корневой `AGENTS.md`.

Источники: `openspec/changes/archive/2026-12-16-add-client-process-tree-termination/` (`design.md` D1–D8, D10, D11; spec `process-tree-termination`), ADR-0002, `docs/architecture/platform-integration.md` §23.

## 1. Назначение

Завершение дерева дочерних процессов: снимок потомков по таблице процессов (`ps`), общий срок `grace` между `SIGTERM` и `SIGKILL`, сверка пары (pid, время старта) перед каждым проходом сигналов, `taskkill` на Windows. Пакет — лист графа без стороны (ADR-0002): ни клиентский, ни агентский слой, поэтому им могут пользоваться обе стороны.

## 2. Границы

* Чистый Dart с `dart:io`; `package:flutter/` НЕ ДОЛЖЕН импортироваться.
* `package:codelab_*` НЕ ДОЛЖЕН импортироваться — в том числе самоимпорт `package:codelab_process/`: внутри `lib/` импорты только относительные. Правило сторожа — `packages/dart/codelab_architecture_tests/test/support/rules.dart`.
* `dependencies` — только `meta` (`processAllowlist` в `pubspec_allowlist_test.dart`).
* Зависеть от пакета могут только `codelab_acp_transports` (импорт только из `lib/src/io/`), `codelab_client_io` и `codelab_agent_io` — обратный allowlist `processDependents` сторожа. Приложения, мосты и ядро агента зависимости не имеют.
* `package:codelab_process/` — web-небезопасный префикс (`webUnsafe` сторожа): основные барели web-безопасных пакетов его не импортируют.
* Журнал пакет не пишет: итог завершения (`ProcessTreeTermination`) возвращается значением, логирует вызывающий (D8). В итоге нет pid, команд и аргументов.
* `print` запрещён (`avoid_print`).

## 3. Тесты

* TDD: сначала красный тест, затем код (`docs/architecture/testing.md`).
* Модульные тесты — через шов конструктора `ProcessTree.withSeams` (чтение таблицы, `kill`, `taskkill`, свой pid, платформа, окружение): отказ `ps`, чужой pid, цикл, Windows на настоящей таблице не проверить.
* Тесты на реальных процессах — на Dart VM с `/bin/sh`, `testOn: '!windows'`; pid внука пишется в файл во временной папке, «процесс мёртв» проверяется по `ps -A -o pid=` (внук не ребёнок теста, D11).

## 4. Проверки

`fvm dart analyze`, `fvm dart test` в пакете; `melos run guard` при смене зависимостей и импортов (`AGENTS.md` §21).
