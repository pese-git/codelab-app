# Приёмка сайта для v0.1.1 — 22 декабря 2026 года (UTC+8)

## 3.4. Ручная сборка

После слияния [PR #692](https://github.com/pese-git/codelab-app/pull/692) запустили
[site-downloads.yml №50878151917](https://github.com/pese-git/codelab-app/actions/runs/50878151917)
через `workflow_dispatch` с тегом [v0.1.1](https://github.com/pese-git/codelab-app/releases/tag/v0.1.1)
(Pre-release). Сборка из `develop` завершилась успешно. Исходники сайта взяты из
[коммита 0a4e676f](https://github.com/pese-git/codelab-app/commit/0a4e676f50641024dd7c3afd95b3adc74e1ad878),
поскольку на момент выпуска в дереве тега ещё не было каталога загрузок.

| Проверка | Результат |
| --- | --- |
| Параметры сайта | `SITE_URL=https://codelab.openidealab.com`, `SITE_BASE=/` |
| Артефакт Actions | `site-v0.1.1-0a4e676f50641024dd7c3afd95b3adc74e1ad878-50878151917-1` |
| SHA-256 скачанного ZIP | `b3bf415a6b1594c2ee93234bdaf13254f6a9db42f785386a9031b9f76e423206` совпал с digest артефакта Actions |
| Ссылки в каталоге | Все 14 уникальных адресов совпали с GitHub Release. На Linux приходится 6 файлов, на Windows 4 ZIP, на macOS 3 файла. Отдельно доступен `SHA256SUMS` |
| Манифест | Имена и суммы всех 13 файлов в `SHA256SUMS` совпали с именами и полями `digest` в GitHub API. Бинарники повторно не скачивали |

## 3.5. Доставка на codelab.openidealab.com

По поручению владельца из проверенного артефакта собрали образ `linux/amd64`
для `harbor.openidealab.com/codelab/website`. Docker Desktop не смог подключить
внешний том, поэтому слои с конфигурацией nginx и статикой добавили через
`crane` к `nginx:1.28.0-alpine`. Проверили структуру образа, конфигурацию и
726 файлов сайта. Локально контейнер не запускали.

| Назначение | Тег в Harbor | Digest |
| --- | --- | --- |
| Опубликованная сборка | Имя артефакта Actions из п. 3.4 и `latest` на момент проверки | `sha256:4ac040138108885f316a2b5dc0d0f4d13e4b2d92fb3381916c6d59659b5919ff` |
| Предыдущая сборка для отката | `0.3.0-landing` | `sha256:9c7f001bbca67c2a64d999f8eb83428b7437dc13b0a8f77a533d7aad26d4e5e7` |

Через Radar MCP обновили Deployment `codelab/codelab-website` и закрепили
в `images.website.tag` релиза Helm `codelab` имя артефакта с суффиксом
`@sha256:…` из первой строки таблицы. Ревизия 2 в состоянии `deployed`,
готовы 7 из 7 ресурсов, у сайта доступна 1 из 1 обновлённых реплик.

Для отката сайта в Helm следует выбрать `0.3.0-landing` с digest из второй
строки и повторить проверку доступности. В ревизии 1 был указан `latest`,
который уже указывает на новый образ. Откат к ревизии 1 не гарантирует
возврата прежней статики. Откат не выполняли.

После обновления Helm все 10 публичных страниц ответили HTTP 200.
HTML каждой страницы побайтно совпал с соответствующим файлом в ZIP из п. 3.4.

- [Главная](https://codelab.openidealab.com/), [загрузки](https://codelab.openidealab.com/downloads/) и [новость v0.1.1](https://codelab.openidealab.com/news/0.1.1/).
- Страницы продуктов [Desktop](https://codelab.openidealab.com/features/app/), [CLI](https://codelab.openidealab.com/features/cli/) и [агента](https://codelab.openidealab.com/features/agent/).
- [Общее руководство](https://codelab.openidealab.com/docs/user/run-from-source/) и инструкции по установке [Desktop](https://codelab.openidealab.com/docs/apps/codelab_desktop/doc/user/01-install-and-first-launch/), [CLI](https://codelab.openidealab.com/docs/apps/codelab_cli/doc/user/01-install-and-first-run/) и [агента](https://codelab.openidealab.com/docs/apps/codelab_agent/doc/user/01-install-and-run/).

GitHub Actions подготовил статику. Публикацию в Harbor и доставку на хост
выполнили отдельно. Проверка события `release.published` до обратного PR
остаётся в п. 3.6 для следующего выпуска.
