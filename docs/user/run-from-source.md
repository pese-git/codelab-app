# Установка и быстрый старт

Скачайте готовую программу из [GitHub Releases](https://github.com/pese-git/codelab-app/releases). Для неё не нужны Flutter, FVM и копия репозитория. Если собираете CodeLab самостоятельно, переходите к [требованиям](#требования).

Выберите [Desktop](#установка-desktop) для работы в окне или [CLI](#установка-cli) для терминала. Оба клиента уже содержат встроенного агента. [Отдельный агент](#установка-агента) нужен для подключения к стороннему клиенту, например Zed, или для запуска в собственном процессе.

| Система | Desktop | CLI и отдельный агент |
|---|---|---|
| macOS | Universal DMG для Intel и Apple Silicon | Два отдельных файла для Apple Silicon (`macos-arm64`) |
| Windows | ZIP приложения для x64 или ARM64 | Общий ZIP для x64 или ARM64 |
| Linux | DEB или TAR.GZ для x64 | Два отдельных файла для x64 или ARM64 |

В примерах используется [предварительный выпуск v0.1.1](https://github.com/pese-git/codelab-app/releases/tag/v0.1.1). В нём нет подписи Developer ID и нотаризации Apple для macOS и подписи Authenticode для Windows. Gatekeeper или SmartScreen могут заблокировать запуск. Проверка происхождения не заменяет подпись ОС. Если система запрещает запуск, остановитесь и обратитесь к администратору.

## Проверка загрузки

1. Откройте раздел Assets выбранного выпуска. Сохраните файл своей платформы и `SHA256SUMS` из этого же выпуска в отдельную папку. Откройте там терминал. До распаковки, установки или запуска проверьте исходный файл. Для ZIP с CLI и агентом проверяйте сам ZIP.
2. Вычислите SHA-256. В примерах ниже замените имя на точное имя скачанного файла. Для другой версии замените и тег в команде проверки происхождения.

   **Linux**

   ```bash
   sha256sum codelab-agent-0.1.1-linux-x64
   ```

   **macOS**

   ```bash
   shasum -a 256 CodeLab-0.1.1-macos-universal.dmg
   ```

   **Windows PowerShell**

   ```powershell
   Get-FileHash -Algorithm SHA256 .\codelab-cli-0.1.1-windows-arm64.zip
   ```

3. Найдите в `SHA256SUMS` строку с этим именем. Все 64 знака суммы должны совпасть без учёта регистра.
4. Установите [GitHub CLI](https://cli.github.com/) для проверки происхождения. При необходимости войдите через `gh auth login`. Проверьте, что файл собран процессом выпуска CodeLab из выбранного тега. Например, для агента Linux x64 выполните следующую команду. На macOS и Windows замените имя файла.

   ```bash
   gh attestation verify codelab-agent-0.1.1-linux-x64 --repo pese-git/codelab-app --signer-workflow pese-git/codelab-app/.github/workflows/release.yml --source-ref refs/tags/v0.1.1
   ```

**Если сумма не совпала, файла нет в списке или проверить аттестацию не удалось, остановитесь до установки.** Сверьте репозиторий, тег и имя файла. Повторите проверку для каждого скачанного пакета. Сам манифест `SHA256SUMS` в аттестацию не входит.

## Установка Desktop

После [проверки загрузки](#проверка-загрузки) выберите свой формат.

- **macOS.** Откройте DMG и перенесите `codelab_app.app` в «Программы». Запустите приложение оттуда.
- **Windows.** Распакуйте ZIP `codelab-app` в отдельную папку. Запустите `codelab_desktop.exe` из неё. Оставьте DLL и папку `data` рядом с EXE.
- **Linux x64 с APT.** В папке с DEB установите пакет и запустите приложение.

  ```bash
  sudo apt install ./codelab-app_0.1.1_amd64.deb
  codelab_desktop
  ```

- **Linux x64 без установки пакета.** Распакуйте весь TAR.GZ в новую папку и запустите приложение вместе с его библиотеками и ресурсами.

  ```bash
  mkdir codelab-0.1.1
  tar -xzf codelab-app-0.1.1-linux-x64.tar.gz -C codelab-0.1.1
  ./codelab-0.1.1/codelab_desktop
  ```

При первом запуске появятся [приветственные шаги](../../apps/codelab_desktop/doc/user/01-install-and-first-launch.md#приветственные-шаги).

## Установка CLI

После [проверки загрузки](#проверка-загрузки) поместите программу в папку из `PATH`, чтобы запускать её из любого проекта.

- **Windows.** Распакуйте `codelab-cli` в отдельную папку. В ней находятся `codelab.exe` и `codelab-agent.exe`. Добавьте эту папку в переменную `Path` своего пользователя и откройте новый терминал.
- **Linux и macOS.** Пример для Linux x64. Для Linux ARM64 замените `linux-x64` на `linux-arm64`, для Apple Silicon — на `macos-arm64`. Команда `install` копирует файл с правом запуска. Строка `export` действует до выхода из оболочки. Для следующих сеансов добавьте её в файл настройки оболочки, например `~/.zshrc` для Zsh.

  ```bash
  mkdir -p "$HOME/.local/bin"
  install -m 755 codelab-0.1.1-linux-x64 "$HOME/.local/bin/codelab"
  export PATH="$HOME/.local/bin:$PATH"
  ```

В папке проекта выполните `codelab --version`. Для примера выше ожидается `codelab 0.1.1`. Запустите `codelab` и пройдите [первую настройку](../../apps/codelab_cli/doc/user/01-install-and-first-run.md#первый-запуск).

## Установка агента

Сначала [проверьте файл](#проверка-загрузки).

- **Windows.** Используйте [ZIP терминального клиента](#установка-cli) своей архитектуры. Если вы уже распаковали его и добавили папку в `Path`, агент установлен.
- **Linux и macOS.** Скачайте отдельный файл `codelab-agent` с суффиксом своей платформы. Для Linux ARM64 замените `linux-x64` на `linux-arm64`, для Apple Silicon — на `macos-arm64`. Установите его с правом запуска и настройте `PATH` [как для CLI](#установка-cli).

  ```bash
  mkdir -p "$HOME/.local/bin"
  install -m 755 codelab-agent-0.1.1-linux-x64 "$HOME/.local/bin/codelab-agent"
  export PATH="$HOME/.local/bin:$PATH"
  ```

Выполните `codelab-agent` без аргументов. Справка и код выхода `64` ожидаемы, поскольку команда не указана. [Подключите модель](../../apps/codelab_agent/doc/user/01-install-and-run.md#подключить-модель) и запустите `codelab-agent serve --stdio` через ACP-клиент. В этом режиме программа ждёт сообщений протокола. Пример подключения есть в [руководстве для Zed](zed.md).

## Запуск из исходников

Если вы установили готовые файлы, пропустите оставшиеся шаги и перейдите к [настройке](configuration.md).

### Требования

- [FVM](https://fvm.app). Версия Flutter SDK закреплена в файле `.fvmrc` в корне репозитория — номер здесь не дублируется.
- Для запуска app из исходников по шагу 4 на macOS нужен Xcode с командной строкой. Для других платформ см. [сборку под Linux](../../apps/codelab_desktop/linux/README.md) и [сборку под Windows](../../apps/codelab_desktop/windows/README.md).

Все команды ниже выполняются из корня репозитория и идут через `fvm`.

### 1. Подготовка

```bash
fvm install
fvm flutter pub get
fvm dart run melos bootstrap
```

`fvm install` ставит SDK из `.fvmrc`. `melos bootstrap` связывает пакеты репозитория между собой.

Сгенерированный код (`*.freezed.dart`) в git не хранится. Перед первой сборкой создайте его:

```bash
fvm dart run melos exec -c 1 --depends-on=build_runner -- "fvm dart run build_runner build --delete-conflicting-outputs"
```

### 2. Сборка CLI и агента

```bash
fvm dart run melos run build:cli      # build/bin/codelab
fvm dart run melos run build:agent    # build/bin/codelab-agent
```

Бинари появятся в `build/bin/`. Проверка:

```bash
build/bin/codelab --version
build/bin/codelab --help
build/bin/codelab-agent             # без команды печатает справку по командам и флагам агента
```

Чтобы вызывать их по имени, добавьте `build/bin` в `PATH` или скопируйте файлы в каталог из `PATH`.

### 3. Запуск CLI

Профиль по умолчанию — **встроенный агент**: ни `codelab-agent`, ни профиль создавать не нужно. Ему нужны настройки модели, см. [configuration.md](configuration.md).

```bash
build/bin/codelab                      # интерактивный режим (построчный REPL)
build/bin/codelab --ui=tui             # полноэкранный TUI
build/bin/codelab -p "Объясни, что делает этот проект"   # headless: один ход, ответ в stdout
```

Полезные флаги (полный список — `codelab --help`):

- `-C, --cwd=<dir>` — папка сессии;
- `-a, --agent=<profile>` — профиль агента (`embedded` и `default` — встроенный агент; также `stdio:<command> [args]` и `ws://`/`wss://` адрес);
- `-c, --continue` — продолжить последнюю сессию папки;
- `--approve=<reject|read-only|allow-all>` — как headless отвечает на запросы разрешений (по умолчанию `reject`). `allow-all` отклоняет запросы, которые агент пометил как критические, и разрешает остальные. У агента CodeLab критическими считаются в том числе правки его конфигурации. Используйте `allow-all` только в доверенном проекте.

Проверка настроек: `build/bin/codelab config check`.

### 4. Запуск app

```bash
cd apps/codelab_desktop
fvm flutter run -d macos
```

Без сохранённого проекта окно предложит открыть папку («Open folder…»); после выбора папки приложение запустит в ней встроенного агента. При следующих запусках агент стартует сам в последнем открытом проекте. Если провайдер модели не настроен, окно предложит «Add provider».

## Что дальше

- [Настройка](configuration.md);
- [Zed](zed.md) — использовать `codelab-agent` из Zed.
