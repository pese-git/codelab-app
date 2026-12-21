# Сайт CodeLab

Статический сайт проекта CodeLab, построенный на фреймворке [Astro](https://astro.build) с полнотекстовым поиском [Pagefind](https://pagefind.app).

## Требования

* **Node.js:** `26.13.1` (версия зафиксирована в `.nvmrc` и `package.json`)
* **Docker** с поддержкой `buildx` (для сборки и публикации образа)

## Локальная разработка

1. Перейдите в директорию сайта и установите зависимости:
   ```bash
   cd site
   npm ci
   ```

2. Запустите сервер для разработки:
   ```bash
   npm run dev
   ```
   Сайт будет доступен по адресу `http://localhost:4321`.

## Сборка статики (`dist/`)

Выполняйте команды из `site/`. Astro читает документацию и изображения из соседних каталогов репозитория. Переменная `SITE_URL` задаёт адрес сайта. Для ссылок на файлы GitHub используется `SITE_GITHUB_REF`, затем `GITHUB_SHA` или текущий коммит Git.

```bash
SITE_URL=https://codelab.openidealab.com npm run build
```

В `dist/` появятся статические страницы и поисковый индекс Pagefind. Обычные `dev`, `build`, `verify` и проверки pull request используют [снимок выпуска](src/lib/release-snapshot.json) без запросов к GitHub API. Если новости этой версии нет, на `/downloads/` останутся инструкции и ссылка на список выпусков. Снимок может отставать от публикации. Для обновления действующего сайта используйте проверенную сборку по тегу.

## Проверенная сборка по тегу

После публикации GitHub Release, включая Pre-release из черновика, [site-downloads.yml](../.github/workflows/site-downloads.yml) собирает сайт из коммита тега. Для уже опубликованного `v0.1.1` запустите ручную пересборку из `develop` после слияния страницы загрузок и новости в эту ветку. Выбор артефакта, доставка и откат описаны в [руководстве по выпуску](../docs/ops/ci-and-release.md#сборка-сайта-после-публикации).

Для локального воспроизведения в чистой рабочей копии с новостью нужной версии выполните следующий блок в Bash. Для нового прогона нужен новый файл вне `dist/`.

```bash
(
  set -e
  npm ci --ignore-scripts
  workdir=$(mktemp -d)
  export SITE_RELEASE_TAG=v0.1.1
  export SITE_RELEASE_FILE="$(cd "$workdir" && pwd -P)/downloads.json"
  export SITE_URL=https://codelab.openidealab.com SITE_BASE=/
  node scripts/prepare-downloads.ts
  npm run verify
  printf 'Снимок для сравнения: %s\n' "$SITE_RELEASE_FILE"
)
```

Скрипт получает данные опубликованного тега из публичного GitHub API без токена. Перед сборкой он проверяет версию, режимы подписи, 13 файлов и `SHA256SUMS`. При ошибке API, отсутствии новости или сбое проверки остановитесь. Оставшийся от старой сборки `dist/` публиковать нельзя.

Для обновления локального снимка сравните подготовленный JSON с GitHub Release, новостью и `src/lib/release-snapshot.json`. Замените снимок проверенным JSON и актуализируйте ожидания тестов локальной версии в `test/release-downloads.test.ts`. Сохраните независимый пример `v0.1.1`. Без переменных `SITE_RELEASE_TAG` и `SITE_RELEASE_FILE` проверьте оба варианта размещения.

```bash
SITE_BASE=/ npm run verify
SITE_BASE=/codelab-app/ npm run verify
```

Последняя команда оставляет в `dist/` сайт для подкаталога. Для размещения в корне используйте комплект с `SITE_BASE=/`.

## Сборка и публикация Docker-образа

`Dockerfile` копирует готовый `dist/` вместе с `nginx.conf` в образ `nginx:1.28.0-alpine`. Docker не обновляет данные о выпуске. Для локального просмотра соберите статику в корне сайта. Для доставки поместите в пустой `dist/` содержимое проверенного артефакта выбранного запуска. Файл `dist/index.html` должен лежать на верхнем уровне.

### 1. Локальная проверка образа

```bash
docker buildx build --load -t codelab-website:local .
docker run --rm -p 8080:80 codelab-website:local
```

Откройте [страницу загрузок](http://localhost:8080/downloads/). Сверьте тег, новость, прямые ссылки и предупреждения для Windows и macOS.

### 2. Отправка образа в Harbor при наличии реестра

Доставка через Harbor необязательна. Укажите свой реестр вместо `harbor.example.com`, а в `SITE_BUILD` — имя проверенного артефакта Actions с тегом, SHA и номером запуска. Перед отправкой убедитесь, что предыдущий образ доступен для отката.

```bash
REGISTRY=harbor.example.com
docker login "$REGISTRY"
docker buildx build \
  --platform linux/amd64 \
  -t "$REGISTRY/codelab/website:${SITE_BUILD:?Укажите имя артефакта сайта}" \
  --push \
  .
```

## Структура файлов для Docker

* **`Dockerfile`** — копирует `nginx.conf` и готовую директорию `dist/` в образ Nginx.
* **`nginx.conf`** — настраивает маршрутизацию с учётом `trailingSlash: 'always'`, страницу `404.html`, gzip-сжатие и долгосрочное кэширование для `/_astro/`.
* **`.dockerignore`** — ограничивает контекст сборки только файлами `Dockerfile`, `nginx.conf` и директорией `dist/`.
