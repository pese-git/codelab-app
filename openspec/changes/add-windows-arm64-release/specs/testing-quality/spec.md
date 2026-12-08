## ADDED Requirements

### Requirement: Приёмка приложения на Windows arm64 в CI
CodeLab SHALL запускать тесты app на Windows arm64 workflow `.github/workflows/app-e2e-windows-arm64.yml` на `windows-11-arm` скриптом `test:e2e:app:windows` (design.md change `add-windows-arm64-release`, D10, D15): по `workflow_dispatch` и на pull request в `master`, но НЕ на push, по расписанию и на pull request в `develop`. Его джобы НЕ SHALL входить в `ci.yml`, `ci`, `check` и `fullJobs`. Workflow дополняет перечень приёмок «Непрерывной интеграции».

#### Scenario: Pull request в develop не запускает arm64-приёмку
- **WHEN** тест сторожа читает `.github/workflows/app-e2e-windows-arm64.yml`
- **THEN** в блоке `on:` есть `workflow_dispatch` и `pull_request` только с `branches: [master]`, нет `push` и `schedule`, все `runs-on` — `windows-11-arm`, джоб задаёт `PROCESSOR_ARCHITECTURE: ARM64` и вызывает `tool/e2e/ci_run_app_e2e.sh test:e2e:app:windows`, есть `permissions:` с `contents: read` и нет `${{ secrets.` (`ci_scope_test.dart`, «Windows arm64-приёмка не идёт на pull request в develop»)

#### Scenario: Приёмка идёт arm64-сборкой
- **WHEN** прогон `app-e2e-windows-arm64` завершён
- **THEN** журнал содержит `Machine: 0xAA64` для `codelab_desktop.exe` сборки приёмки в `apps/codelab_desktop/build/windows/arm64/`, иначе джоб красный, даже если все файлы тестов прошли

#### Scenario: Выпуск запускает arm64-приёмку
- **WHEN** открыт pull request из `release/<version>` в `master`
- **THEN** запускается workflow `app-e2e-windows-arm64`, его падение даёт красный статус этого workflow, а итоговый джоб `ci` от него не зависит

#### Scenario: arm64-приёмка в своём workflow
- **WHEN** тест сторожа «Приёмка app только в своих workflow» читает `.github/workflows/*.yml`
- **THEN** `app-e2e-windows-arm64.yml` допущен наравне с `app-e2e-windows.yml`, `app-e2e-macos.yml` и `app-e2e-linux.yml`, а в остальных workflow и composite actions признаков приёмки по-прежнему нет
