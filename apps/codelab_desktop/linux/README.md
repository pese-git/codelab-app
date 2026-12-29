# Сборка и упаковка CodeLab Desktop для Linux

Документ описывает, как собрать релизный бандл приложения под Linux и упаковать его в `.tar.gz`, `.deb` и `.AppImage`. Он для тех, кто собирает дистрибутивы: разработчиков и CI.

Сборка Linux-версии выполняется только на Linux (локально, в WSL2, Docker или в CI-раннере с Ubuntu). Кросс-компиляция с macOS или Windows не поддерживается. Архитектура пакета — архитектура хоста: `x86_64` (`amd64`) или `aarch64` (`arm64`); скрипт упаковки определяет её по `uname -m`.

Общая картина сборки, данных и журналов приложения — в [эксплуатации приложения](../doc/operations.md).

## Требования к окружению

1. Подготовьте репозиторий: `fvm install`, `fvm dart run melos bootstrap`, генерация кода — шаги из [запуска из исходников](../../../docs/user/run-from-source.md#1-подготовка). Версия Flutter закреплена в `.fvmrc`.
2. Поставьте компилятор, CMake и заголовки GTK 3 (Ubuntu / Debian):

   ```bash
   sudo apt-get update && sudo apt-get install -y \
     clang cmake git ninja-build pkg-config \
     libgtk-3-dev liblzma-dev libstdc++-12-dev
   ```

3. Проверьте окружение:

   ```bash
   fvm flutter doctor -v
   ```

   Пункт «Linux toolchain - develop for Linux desktop» должен быть отмечен `[✓]`.

Для `.deb` нужен `dpkg-deb`, для `.AppImage` — `appimagetool` в `PATH`.

## Идентификаторы сборки

| Что | Значение | Где задано |
|---|---|---|
| имя исполняемого файла | `codelab_desktop` | `BINARY_NAME` в `linux/CMakeLists.txt` |
| идентификатор приложения | `com.openidealab.codelab` | `APPLICATION_ID` в `linux/CMakeLists.txt` |
| версия | поле `version` без номера сборки после `+` | `apps/codelab_desktop/pubspec.yaml` |
| ярлык | `linux/packaging/com.openidealab.codelab.desktop` | имя файла совпадает с `APPLICATION_ID` |
| иконки | `linux/assets/icons/hicolor/` (от 16×16 до 512×512 и `scalable`) | копируются в бандл в `data/icons/hicolor` |

Имя файла ярлыка и `StartupWMClass` в нём равны `APPLICATION_ID`: по ним GNOME и KDE связывают окно с ярлыком и иконкой `Icon=codelab`. При смене `APPLICATION_ID` переименуйте файл ярлыка и поправьте `StartupWMClass`. Скрипт упаковки не найдёт ярлык, имя которого не совпадает с `APPLICATION_ID`, и остановится.

## Скрипты Melos

Все скрипты запускаются из корня репозитория и собирают пакет `codelab_desktop`. Каждый сначала выполняет `fvm flutter build linux --release`.

| Скрипт | Что получится |
|---|---|
| `build:linux` | только архив `.tar.gz` |
| `build:linux:deb` | пакет `.deb` |
| `build:linux:appimage` | файл `.AppImage` |
| `build:linux:all` | `.tar.gz`, `.deb` и `.AppImage` |

```bash
fvm dart run melos run build:linux
```

Для `.deb` задайте автора пакета — поле `Maintainer` строится из переменных `DEBFULLNAME` и `DEBEMAIL`, без них скрипт останавливается с ошибкой:

```bash
export DEBFULLNAME="Имя Фамилия"
export DEBEMAIL="you@example.com"
fvm dart run melos run build:linux:deb
```

В режиме `build:linux:all` без `appimagetool` шаг `.AppImage` пропускается с предупреждением, а `.tar.gz` и `.deb` собираются. В `build:linux:appimage` отсутствие `appimagetool` — ошибка.

### Где лежат результаты

Пути указаны от `apps/codelab_desktop`; `<arch>` — `x64` или `arm64`.

| Артефакт | Путь |
|---|---|
| распакованный бандл | `build/linux/<arch>/release/bundle/` |
| архив | `build/linux/codelab_app-linux-<uname -m>.tar.gz` |
| `.deb` | `build/linux/packages/codelab-app_<версия>_<amd64 или arm64>.deb` |
| `.AppImage` | `build/linux/packages/codelab-app-<версия>-<x86_64 или aarch64>.AppImage` |

Приложение запускается только в комплекте с соседними каталогами `lib/` и `data/` бандла. Один исполняемый файл `codelab_desktop` без них не запустится.

## Упаковка скриптом `scripts/package_linux.sh`

Скрипты `build:linux:deb`, `build:linux:appimage` и `build:linux:all` вызывают `scripts/package_linux.sh` после сборки бандла. Скрипт можно запустить и вручную из любого каталога, если бандл уже собран (`fvm flutter build linux --release` в `apps/codelab_desktop`):

```bash
scripts/package_linux.sh deb        # или appimage, или all (по умолчанию)
```

Что он делает:

- Читает версию из `pubspec.yaml`, `APPLICATION_ID` и `BINARY_NAME` из `linux/CMakeLists.txt`.
- Берёт ярлык из `linux/packaging/<APPLICATION_ID>.desktop` и убирает из него строки-комментарии.
- Берёт иконки из `data/icons/hicolor` собранного бандла.

Состав `.deb`:

| Что | Куда |
|---|---|
| бандл | `/opt/codelab-app/` |
| ссылка на исполняемый файл | `/usr/bin/codelab_desktop` |
| ярлык | `/usr/share/applications/com.openidealab.codelab.desktop` |
| иконки | `/usr/share/icons/hicolor/…` |

Зависимости пакета: `libgtk-3-0`, `libblkid1`, `liblzma5`. Установка:

```bash
sudo apt install ./apps/codelab_desktop/build/linux/packages/codelab-app_<версия>_<arch>.deb
```

`.AppImage` содержит бандл в `usr/bin`, ярлык и иконку и запускается без установки (`chmod +x`, затем запуск файла).

## Сборка в CI

Джоб `build-desktop` workflow `release.yml` собирает на `ubuntu-22.04` два файла: `codelab-app-<версия>-linux-x64.tar.gz` и `codelab-app_<версия>_amd64.deb`. Имя архива отличается от локального `build/linux/codelab_app-linux-<uname -m>.tar.gz`.

`build-cli` отдельно собирает `codelab-<версия>-linux-<arch>` и `codelab-agent-<версия>-linux-<arch>` для `x64` и `arm64`. В выпуск входят эти четыре файла и оба пакета Desktop x64. Файлы Linux не подписываются на уровне ОС.

На теге `DEBFULLNAME` и `DEBEMAIL` обязательны для поля `Maintainer` в `.deb`. В ручном прогоне при отсутствии хотя бы одной переменной CI подставляет тестовые значения и выдаёт предупреждение. См. [переменные репозитория для `.deb`](../../../docs/ops/ci-and-release.md#переменные-репозитория-для-deb).

Перед запуском сверьте контрольные суммы с `SHA256SUMS`. Для файлов из GitHub Release проверьте также [аттестации происхождения](../../../docs/ops/ci-and-release.md#linux-сборка-и-целостность). При ручном запуске `release.yml` задания `attest` и `publish` пропускаются.

## Совместимость со старыми дистрибутивами

Бинарник привязывается к версии `glibc` системы, на которой его собрали. Обратная совместимость `glibc` работает только от старых версий к новым, поэтому релиз стоит собирать на самой старой поддерживаемой системе, например на Ubuntu 22.04 LTS, а не на самой свежей.
