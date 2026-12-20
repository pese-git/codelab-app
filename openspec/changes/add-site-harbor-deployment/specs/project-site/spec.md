## ADDED Requirements

### Requirement: Публикация сайта при выпуске
Сайт SHALL выпускаться только джобом `site-deploy` workflow `.github/workflows/release.yml` — образом OCI в реестр Harbor владельца (design.md change `add-site-harbor-deployment`, D17).

**Когда запускается.** Только для события `push` тега `v*` и только после успешного джоба `publish`. Создание черновика выпуска приложений НЕ SHALL зависеть от доступности Harbor или результата `site-deploy`. Пробный прогон `workflow_dispatch` НЕ SHALL публиковать сайт. Джоб `site` в `ci.yml` по-прежнему НЕ SHALL публиковать сайт («Проверка сайта в CI»).

**Сборка сайта.** `npm ci --ignore-scripts` и `npm run verify` в `site/` на Node из `site/.nvmrc`. `SITE_URL` и `SITE_BASE` берутся из переменных репозитория (`vars.`).

**Образ** собирается `docker build` по `site/Dockerfile`:
- базовый образ закреплён по digest (`@sha256:`);
- сервер работает не от root;
- внутри — только содержимое `site/dist` и конфигурация сервера.

Сервер SHALL отдавать статику с учётом `SITE_BASE`.

**Теги:**
- тег версии выпуска `<версия>` обязателен;
- `latest` допустим только дополнительно к нему.

**Доступ к реестру:**
- вход — action входа в реестр, закреплённый по SHA, под robot-учётной записью;
- секреты `HARBOR_ROBOT_NAME` и `HARBOR_ROBOT_SECRET` — из окружения `release`;
- адрес, проект и имя образа — `vars.HARBOR_URL`, `vars.HARBOR_PROJECT`, `vars.SITE_IMAGE_NAME`;
- если секрет или переменная пусты, джоб SHALL падать до сборки образа с аннотацией `::error::`, которая называет отсутствующие имена, но не значения.

**Результат.** После push джоб SHALL записать в Step Summary ссылку на образ по digest.

**Аттестация образа** опциональна. Джоб `site-deploy` НЕ SHALL получать права `id-token: write` и `attestations: write` без аттестации образа. Права задания `attest` для файлов выпуска приложений остаются прежними.

Доставка образа на хост — вне репозитория (design.md, Q4b).

#### Scenario: Выпуск публикует образ сайта
- **WHEN** `release.yml` запущен push тега `v0.2.0`, и `publish` завершился `success`
- **THEN** `site-deploy` собирает сайт и образ, пушит в `<HARBOR_URL>/<HARBOR_PROJECT>/<SITE_IMAGE_NAME>` тег `0.2.0`, а Step Summary содержит ссылку на образ вида `…@sha256:<digest>`

#### Scenario: Только latest не допускается
- **WHEN** тест сторожа читает шаги `site-deploy` в `release.yml`
- **THEN** push включает тег версии выпуска; тег `latest`, если есть, идёт вместе с ним (`release_workflow_test.dart`)

#### Scenario: Базовый образ закреплён
- **WHEN** тест сторожа читает `site/Dockerfile`
- **THEN** каждая строка `FROM` содержит `@sha256:` и есть инструкция `USER` с непривилегированным пользователем (`release_workflow_test.dart`)

#### Scenario: Публикация сайта не блокирует создание черновика
- **WHEN** `publish` создал черновик, а отправка образа в Harbor завершилась ошибкой
- **THEN** `site-deploy` завершается ошибкой, созданный черновик остаётся доступен владельцу

#### Scenario: Красный publish не публикует сайт
- **WHEN** `publish` завершился ошибкой
- **THEN** `site-deploy` не запускается, и в Harbor не появляется нового тега

#### Scenario: Пробный прогон не публикует сайт
- **WHEN** `release.yml` запущен через `workflow_dispatch`
- **THEN** `site-deploy` пропущен (`skipped`)

#### Scenario: Нет учётных данных Harbor
- **WHEN** выпуск идёт по тегу, а `HARBOR_ROBOT_SECRET` в окружении `release` пуст или не задана `vars.HARBOR_URL`
- **THEN** `site-deploy` красный до сборки образа, аннотация называет отсутствующие имена, значений в журнале нет

#### Scenario: Проверка кода не публикует сайт
- **WHEN** тест сторожа читает `.github/workflows/ci.yml`
- **THEN** у джоба `site` нет прав записи и ссылок на секреты (`workflow_hygiene_test.dart`, правило прав записи)
