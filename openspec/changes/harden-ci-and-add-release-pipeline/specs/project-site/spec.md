## ADDED Requirements

### Requirement: Публикация сайта при выпуске
Сайт SHALL публиковаться только джобом `site-deploy` workflow выпуска `.github/workflows/release.yml` (design.md change `harden-ci-and-add-release-pipeline`, D17, Q4):
- джоб идёт только для события `push` тега `v*` и только после успешного джоба `publish`;
- сборка — `npm ci --ignore-scripts` и `npm run verify` в `site/` на Node из `site/.nvmrc`;
- `SITE_URL` и `SITE_BASE` берутся из переменных репозитория GitHub (`vars.`), а не из секретов, и не записываются в код;
- права публикации есть только у этого джоба.

Джоб `site` в `ci.yml` по-прежнему НЕ SHALL публиковать сайт («Проверка сайта в CI»). Пробный прогон `workflow_dispatch` НЕ SHALL публиковать сайт. Хостинг и его права уточняются по решению Q4; до решения джоба `site-deploy` нет.

#### Scenario: Выпуск публикует сайт
- **WHEN** `release.yml` запущен push тега `v0.2.0`, и `publish` завершился `success`
- **THEN** `site-deploy` собирает сайт с `SITE_URL` и `SITE_BASE` из переменных репозитория и публикует его, а плашка версии на главной показывает `0.2.0`

#### Scenario: Красный publish не публикует сайт
- **WHEN** `publish` завершился ошибкой
- **THEN** `site-deploy` не запускается, и опубликованный сайт остаётся прежним

#### Scenario: Пробный прогон не публикует сайт
- **WHEN** `release.yml` запущен через `workflow_dispatch`
- **THEN** `site-deploy` пропущен (`skipped`)

#### Scenario: Проверка кода не публикует сайт
- **WHEN** тест сторожа читает `.github/workflows/ci.yml`
- **THEN** у джоба `site` нет прав записи и шагов публикации (`workflow_hygiene_test.dart`, правило прав записи)
