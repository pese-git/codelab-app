Номера задач сохранены из `harden-ci-and-add-release-pipeline`. Настройка Harbor и приёмка сайта не входят в условия первого выпуска приложений.

## 0. Доставка на хост

- [ ] 0.1в (codelab-architect) Записать в `design.md` решение владельца по Q4b. Вопрос не блокирует 3.1–3.3. Автоматизация в репозитории заканчивается отправкой образа и записью digest.

## 3. Сборка и публикация сайта (D17)

- [ ] 3.1 `[site]` (site-engineer) Тест — `release_workflow_test.dart`: сценарии project-site «Только latest не допускается», «Базовый образ закреплён», «Пробный прогон не публикует сайт», «Красный publish не публикует сайт», «Нет учётных данных Harbor», плюс правило «секреты только в названных джобах». Проверяется:
  - `site-deploy` после `publish`, только для `push` тега, без обратной зависимости у `publish`, окружение `release`;
  - `vars.SITE_URL`/`SITE_BASE`/`HARBOR_URL`/`HARBOR_PROJECT`/`SITE_IMAGE_NAME`;
  - секреты `HARBOR_ROBOT_*` через `env:`;
  - action входа в реестр закреплён по SHA;
  - `npm ci --ignore-scripts`, `npm run verify`, `docker build`, `docker push` тега версии.

  До реализации зафиксировать падение тестов. Отдельный коммит только по просьбе владельца.
- [ ] 3.2 `[site]` (site-engineer) Реализация (D17):
  - `site/Dockerfile`: базовый образ статического сервера по digest, `USER` не root, копия `site/dist`, конфигурация сервера с учётом `SITE_BASE`;
  - джоб `site-deploy`: проверка секретов и переменных первым шагом, `docker/login-action` по SHA, `docker build`, `docker push` тега `<версия>` (и `latest` только дополнительно, если владелец захочет), digest в Step Summary;
  - опционально `actions/attest-build-provenance` по digest с `push-to-registry`, если Harbor принимает referrers.

  Обновить `site/README.md`. Проверить тесты 3.1 и правила гигиены workflow. Локально — `docker build site/` и запуск образа с проверкой, что `/` и `<SITE_BASE>` отдают страницы (если Docker есть у исполнителя; иначе — в отчёте).
- [ ] 3.3 `[site]` (Владелец, отчёт — site-engineer)
  - Владелец настраивает: robot-учётная запись Harbor с правом push/pull только в проект сайта, правило неизменяемости тегов версии, секреты `HARBOR_ROBOT_NAME`/`HARBOR_ROBOT_SECRET` в окружении `release`, `vars.HARBOR_URL`/`HARBOR_PROJECT`/`SITE_IMAGE_NAME`/`SITE_URL`/`SITE_BASE`.
  - После включения 3.2 повторить пробный прогон `release.yml` через `workflow_dispatch` на `develop` и приложить ссылку на запуск, где `site-deploy`, `attest` и `publish` получили `skipped` (сценарий «Пробный прогон не публикует сайт»).
  - На следующем выпуске после включения публикации сайта записать ссылку на запуск и digest. Проверить сценарий «Выпуск публикует образ сайта».
  - docs-writer дополняет `docs/ops/ci-and-release.md` разделом «Образ сайта в Harbor» — и выбранной схемой доставки на хост по Q4b, когда она будет решена.
