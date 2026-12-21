# Приёмка выпуска CodeLab v0.1.1

21 декабря 2026 года опубликован [предварительный выпуск v0.1.1](https://github.com/pese-git/codelab-app/releases/tag/v0.1.1).
Это первый выпуск через `release.yml` по аннотированному тегу. Отчёт относится к [задачам 2.14 и 3.5](tasks.md) и описывает выполненные шаги §22.

## От ветки выпуска до публикации

1. В [PR #689](https://github.com/pese-git/codelab-app/pull/689) из `release/0.1.1` в `master` прошли [CI](https://github.com/pese-git/codelab-app/actions/runs/50783822833) и приёмка Desktop на [Linux](https://github.com/pese-git/codelab-app/actions/runs/50783822737), [macOS](https://github.com/pese-git/codelab-app/actions/runs/50783822821), [Windows x64](https://github.com/pese-git/codelab-app/actions/runs/50783822895) и [Windows ARM64](https://github.com/pese-git/codelab-app/actions/runs/50783822783). Эти прогоны проверяют debug-сборки.
2. После успешного [CI на master](https://github.com/pese-git/codelab-app/actions/runs/50794174198) на коммит `5ed7813d8da9ce03c07e83418bb79c30db9c15b2` поставлен аннотированный тег `v0.1.1`. Его отправка запустила [release.yml №50800353134](https://github.com/pese-git/codelab-app/actions/runs/50800353134). [Проверка тега и версии](https://github.com/pese-git/codelab-app/actions/runs/50800353134/job/156772611096) и все девять сборок прошли. На пяти целях CLI и агента проверены `codelab --version` и ответ агента на `initialize` по stdio.
3. После аттестации [publish](https://github.com/pese-git/codelab-app/actions/runs/50800353134/job/156782423216) ожидал одобрения окружения `release`. Владелец `pese-git` одобрил развёртывание. Задание создало черновик GitHub Release №491243939 с отметкой Pre-release. Владелец отдельно подтвердил публикацию. Черновик опубликован в 13:22:12 UTC с сохранением этой отметки.
4. [Обратный PR #690](https://github.com/pese-git/codelab-app/pull/690) из `release/0.1.1` в `develop` слит после [успешного CI](https://github.com/pese-git/codelab-app/actions/runs/50810167575). Коммит слияния — `bb1a666d`.

## Состав и происхождение файлов

| Платформа | Файлы из SHA256SUMS | Проверено |
|---|---|---|
| Linux x64 | Desktop в DEB и TAR.GZ, CLI и агент | 4 из 4 |
| Linux ARM64 | CLI и агент | 2 из 2 |
| Windows x64 | ZIP Desktop и ZIP с CLI и агентом | 2 из 2 |
| Windows ARM64 | ZIP Desktop и ZIP с CLI и агентом | 2 из 2 |
| macOS | Universal DMG, CLI и агент ARM64 | 3 из 3 |

[checksums](https://github.com/pese-git/codelab-app/actions/runs/50800353134/job/156781914596) проверил точный набор файлов и сформировал `SHA256SUMS`.
[attest](https://github.com/pese-git/codelab-app/actions/runs/50800353134/job/156782161158) повторно сверил суммы и создал [одну аттестацию для 13 файлов](https://github.com/pese-git/codelab-app/attestations/84586918).
Для каждого файла из скачанного `release-files` локально прошла проверка происхождения по D26.

```sh
gh attestation verify "$file" --repo pese-git/codelab-app \
  --signer-workflow pese-git/codelab-app/.github/workflows/release.yml \
  --source-ref refs/tags/v0.1.1 \
  --source-digest 5ed7813d8da9ce03c07e83418bb79c30db9c15b2
```

После публикации сверены имена и SHA-256 всех 14 вложений GitHub Release с локальным комплектом. Расхождений нет. Сам манифест — четырнадцатое вложение за пределами аттестации. MSIX в выпуске, манифесте и аттестации отсутствует.

## Режимы подписи и упаковка

- **Windows.** `WINDOWS_SIGNING_MODE=unsigned`. Задание `sign-windows` пропущено, [pack-windows](https://github.com/pese-git/codelab-app/actions/runs/50800353134/job/156781503242) создало четыре ZIP. Локально проверены CRC, состав архивов и архитектура всех 18 EXE и DLL по заголовкам PE. Для каждой архитектуры в архиве CLI есть `codelab.exe` и `codelab-agent.exe`. Примечания предупреждают об отсутствии Authenticode, SmartScreen и возможной блокировке запуска.
- **macOS.** `MACOS_SIGNING_MODE=unsigned`. В [sign-macos](https://github.com/pese-git/codelab-app/actions/runs/50800353134/job/156781503226) отработала упаковка для 0.x. Условие workflow исключило окружение `release` для этого задания. Шаги с учётными данными Apple, подписью Developer ID и нотаризацией пропущены. После упаковки прошла дымовая проверка CLI и агента. Локально `hdiutil verify` подтвердил целостность DMG, а `file` — архитектуру обоих бинарников ARM64. В примечаниях указаны отсутствие Developer ID и нотаризации, риск блокировки Gatekeeper и команды проверки сумм и происхождения.

## Границы проверки

Ручной запуск опубликованных сборок по 2.14 пока не подтверждён. Для macOS в режиме `signed` потребуется отдельная приёмка с ключами Apple. Аттестация происхождения не подтверждает подпись платформы.

По [коду workflow на теге](https://github.com/pese-git/codelab-app/blob/v0.1.1/.github/workflows/release.yml) проверены пять отказов. Все пять **не проверены прогоном**. Временные теги не создавались.

| Сценарий | Где ожидается отказ |
|---|---|
| Лёгкий тег | `verify` проверяет тип объекта ссылки через API |
| Коммит вне master | `verify` проверяет достижимость через `git merge-base --is-ancestor` |
| Красный ci на коммите тега | `verify` требует успешный push-прогон на том же SHA в `master` |
| Выпуск без секрета подписи | В режиме `signed` задание `sign-macos` проверяет обязательные секреты до подписи |
| Выпуск уже существует | `publish` сверяет тег со списком выпусков, включая черновики, до создания нового |
