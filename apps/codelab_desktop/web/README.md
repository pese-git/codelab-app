# Сборка CodeLab Desktop для Web

Документ описывает Melos-скрипты сборки Web-версии и настройку сервера для её публикации. Он для тех, кто собирает дистрибутивы: разработчиков и CI.

Поддержка Web у приложения не заявлена ([эксплуатация](../doc/operations.md#платформы)). Приложение использует `dart:io` (например, `Platform.environment` в `lib/main.dart`), которого в браузере нет, поэтому работоспособность Web-сборки не проверялась. Документ описывает настроенные скрипты и файлы, а не проверенный процесс выпуска.

## Скрипты Melos

Скрипты запускаются из корня репозитория и собирают пакет `codelab_desktop`. Подготовка репозитория — в [запуске из исходников](../../../docs/user/run-from-source.md#1-подготовка).

| Скрипт | Команда |
|---|---|
| `build:web` | `fvm flutter build web --release --base-href=/` |
| `build:web:wasm` | `fvm flutter build web --release --wasm` |

```bash
fvm dart run melos run build:web
```

Результат: статические файлы в `apps/codelab_desktop/build/web/`.

Полезные флаги `flutter build web` (добавляйте при ручной сборке из `apps/codelab_desktop`):

- `--base-href=/app/` — если приложение лежит не в корне домена, а в подкаталоге. Значение начинается и заканчивается символом `/`. В скрипте `build:web` задан `--base-href=/`.
- `--wasm` — компиляция Dart в WebAssembly; для браузеров без поддержки Flutter откатывается на JavaScript.
- `--no-tree-shake-icons` — оставляет неиспользуемые иконки шрифтов, если иконки выбираются динамически.

Файлы Web-оболочки лежат в `apps/codelab_desktop/web/`: `index.html`, `manifest.json` (имя приложения, цвета, иконки PWA), `favicon.png` и `icons/`.

## Локальная проверка

Открывать `build/web/index.html` как файл (`file://…`) нельзя: браузер блокирует загрузку ресурсов. Запустите HTTP-сервер:

```bash
python3 -m http.server 8080 --directory apps/codelab_desktop/build/web
```

Откройте `http://localhost:8080`.

## Настройка веб-сервера

Если приложение использует адреса без `#`, при прямом переходе по ссылке или обновлении страницы сервер должен отдавать `index.html`, а не `404`. Примеры конфигураций:

### Nginx

```nginx
server {
    listen 80;
    server_name example.com;
    root /var/www/codelab/web;
    index index.html;

    location / {
        try_files $uri $uri/ /index.html;
    }

    # Точку входа и service worker не кэшируем
    location ~* (index\.html|flutter_service_worker\.js|flutter_bootstrap\.js|version\.json)$ {
        add_header Cache-Control "no-store, no-cache, must-revalidate";
    }

    # Остальные статические файлы кэшируем надолго
    location ~* \.(js|wasm|css|png|jpg|jpeg|gif|ico|svg|woff2|ttf|otf)$ {
        expires 1y;
        add_header Cache-Control "public, immutable";
    }
}
```

### Vercel (`vercel.json`)

```json
{
  "rewrites": [
    { "source": "/(.*)", "destination": "/index.html" }
  ]
}
```

### Firebase Hosting (`firebase.json`)

```json
{
  "hosting": {
    "public": "build/web",
    "ignore": ["firebase.json", "**/.*", "**/node_modules/**"],
    "rewrites": [
      { "source": "**", "destination": "/index.html" }
    ]
  }
}
```

## Безопасность и ограничения браузера

- Всё, что попадает в клиентский JavaScript или Wasm, видно в инструментах разработчика браузера. Не передавайте в Web-сборку ключи провайдеров моделей и другие секреты: проксируйте такие запросы через свой сервер.
- Браузер блокирует запросы к другому домену, если сервер не вернул заголовок `Access-Control-Allow-Origin`.
