# Сборка, подпись и поставка CodeLab Desktop для macOS

Документ описывает сборку приложения под macOS, упаковку в `.pkg` для Mac App Store и в `.dmg` для прямого распространения, а также файлы подписи и прав доступа. Он для тех, кто собирает дистрибутивы: разработчиков и CI. Сборка для iOS — в [README iOS](../ios/README.md). Общая картина сборки, данных и журналов — в [эксплуатации приложения](../doc/operations.md).

Сборка выполняется только на macOS с Xcode и его командной строкой.

В 0.1.0 приложение распространяется через `.dmg`. Публикация в Mac App Store (`build:macos:appstore`, `deploy:macos:appstore`) не работает: Mac App Store требует App Sandbox, а песочница в `Release` выключена, пока её поддержка не спроектирована отдельным OpenSpec change ([права доступа](#права-доступа-entitlements)).

## Идентификаторы сборки

| Что | Значение | Где задано |
|---|---|---|
| имя продукта (`.app`) | `codelab_app` | `PRODUCT_NAME` в `macos/Runner/Configs/AppInfo.xcconfig` |
| идентификатор бандла | `com.openidealab.codelab` | `PRODUCT_BUNDLE_IDENTIFIER` в том же файле и в `macos/Runner.xcodeproj/project.pbxproj` |
| версия и номер сборки | поле `version` (`<версия>+<номер сборки>`) | `apps/codelab_desktop/pubspec.yaml`; в `Info.plist` — `FLUTTER_BUILD_NAME` и `FLUTTER_BUILD_NUMBER` |
| минимальная macOS | 12.0 | `MACOSX_DEPLOYMENT_TARGET` в проекте Xcode |
| категория App Store | `public.app-category.developer-tools` | `LSApplicationCategoryType` в `macos/Runner/Info.plist` |

## Скрипты Melos

Скрипты запускаются из корня репозитория. Подготовка репозитория (`fvm install`, `fvm dart run melos bootstrap`, генерация кода) — в [запуске из исходников](../../../docs/user/run-from-source.md#1-подготовка).

| Скрипт | Что делает | Результат (от `apps/codelab_desktop`) |
|---|---|---|
| `build:macos:appstore` | `fvm flutter build macos --release`, затем `xcodebuild archive` и `xcodebuild -exportArchive` с `macos/ExportOptions-AppStore.plist` | `build/macos/Runner.xcarchive`, `build/macos/pkg/*.pkg` |
| `build:macos:dmg` | `fvm flutter build macos --release`, затем `create-dmg` | `build/macos/dmg/codelab_app.dmg` |
| `deploy:macos:appstore` | загружает `build/macos/pkg/*.pkg` в App Store Connect через `xcrun altool` | — |

```bash
fvm dart run melos run build:macos:dmg
```

Для `build:macos:dmg` нужна утилита `create-dmg` в `PATH`. Скрипт кладёт в образ `codelab_app.app` из `build/macos/Build/Products/Release/` и ссылку на `Applications`. Подписи и нотаризации в нём нет — подпись берётся из настроек проекта Xcode, нотаризацию (`notarytool`) выполняйте отдельно.

### Сборка в CI

В `release.yml` джоб `build-desktop` на `macos-15` собирает `codelab_app.app` с подписью ad hoc без секретов. Он проверяет через `lipo -archs`, что исполняемый файл содержит обе архитектуры (`arm64` и `x86_64`), и передаёт приложение в `codelab-app-macos-universal.app.zip`. Архив сохраняет права файлов и символьные ссылки фреймворков.

Джоб `verify` выбирает режим macOS независимо от `WINDOWS_SIGNING_MODE`. Для тега задайте в переменных репозитория `MACOS_SIGNING_MODE`. Допустимы `signed` (по умолчанию, в том числе при пустом значении) и `unsigned`. Любое другое значение на теге останавливает сборку. При основной версии 1 и выше, включая `v1.0.0-rc.1`, значение `unsigned` игнорируется с предупреждением и действует `signed`.

Джоб `sign-macos` запускает `tool/release/macos.sh` и собирает образ `CodeLab-<версия>-macos-universal.dmg` через `hdiutil`.

- **Пробный запуск** (`workflow_dispatch`) всегда выбирает `dry-run`, игнорирует обе настройки и ничего не публикует.
- **Выпуск без Developer ID** (`unsigned`) доступен только при явном выборе для тега `0.x`. Как и в `dry-run`, приложение сохраняет подпись ad hoc, а `sign-macos` работает без окружения `release`, секретов Apple и нотаризации. Gatekeeper может заблокировать запуск. Перед запуском файлов выпуска проверьте их контрольные суммы и аттестации происхождения по инструкции в примечаниях к выпуску.
- **Подписанный выпуск** (`signed`) требует сертификат Developer ID Application и ключ API App Store Connect. Скрипт подписывает вложенный код, приложение с `Runner/Release.entitlements` и оба бинарника CLI. Он отправляет приложение и бинарники на нотаризацию через `notarytool`, прикрепляет билет к приложению, затем собирает, подписывает и нотаризует образ. Для `.app` и `.dmg` проверяются подпись, допуск Gatekeeper и прикреплённый билет. Ошибка подписи или нотаризации останавливает выпуск без перехода к `unsigned`.

В артефакт `sign-macos` и в `SHA256SUMS` входят образ и два отдельных файла для Apple Silicon — `codelab-<версия>-macos-arm64` и `codelab-agent-<версия>-macos-arm64`. После очистки временных файлов `sign-macos` проверяет версию клиента через `--version` и версию агента через `initialize`.

При выпуске по тегу задание `attest` сверяет контрольные суммы и создаёт аттестацию происхождения всех файлов из `SHA256SUMS`. Только после успешной аттестации `publish` может создать черновик выпуска. При ручном запуске оба задания пропускаются. Для пробного DMG доступна сверка с `SHA256SUMS`, а проверка через `gh attestation verify` относится к файлам выпуска по тегу. Подробности — [CI и выпуск](../../../docs/ops/ci-and-release.md#выпуск-по-тегу).

Обычная сборка без упаковки, из `apps/codelab_desktop`:

```bash
fvm flutter build macos
```

Получится `build/macos/Build/Products/Release/codelab_app.app`.

### Загрузка в App Store Connect

`deploy:macos:appstore` читает из окружения идентификаторы ключа API App Store Connect:

| Переменная | Что содержит |
|---|---|
| `APPSTORE_KEY_ID` | идентификатор ключа API |
| `APPSTORE_ISSUER_ID` | идентификатор издателя (Issuer ID) |

Файл ключа `.p8` хранится вне репозитория, в каталоге, где его ищет `altool`. Значения переменных и ключ не записывайте в репозиторий и журналы CI.

## Права доступа (`*.entitlements`)

Права определяют возможности песочницы App Sandbox и вшиваются в подпись при сборке.

| Файл | Конфигурации | Ключи |
|---|---|---|
| `macos/Runner/Release.entitlements` | `Release` | `app-sandbox` = `false` |
| `macos/Runner/DebugProfile.entitlements` | `Debug`, `Profile` | `app-sandbox` = `false`, `cs.allow-jit`, `network.server` |

Значение ключей:

| Ключ (`com.apple.security.…`) | Что разрешает |
|---|---|
| `app-sandbox` | изоляцию приложения в контейнере; для Mac App Store обязательна |
| `network.client` | исходящие сетевые соединения в песочнице (сейчас не используется: песочница выключена) |
| `network.server` | входящие соединения (сервис отладки Dart в `Debug` и `Profile`) |
| `files.user-selected.read-write` | доступ песочницы к файлам и папкам, выбранным пользователем в системном диалоге (сейчас не используется) |
| `cs.allow-jit` | JIT-компиляцию Dart VM в отладочных сборках |

## Параметры экспорта (`macos/ExportOptions-AppStore.plist`)

Файл читает `xcodebuild -exportArchive`, когда упаковывает архив в `.pkg`.

| Ключ | Значение в репозитории | Смысл |
|---|---|---|
| `method` | `app-store-connect` | способ распространения: App Store Connect |
| `teamID` | идентификатор команды разработчика | задаётся вашей учётной записью Apple Developer |
| `signingStyle` | `manual` | сертификаты и профиль заданы явно |
| `signingCertificate` | `Apple Distribution` | сертификат подписи приложения |
| `installerSigningCertificate` | `3rd Party Mac Developer Installer: <имя> (<TeamID>)` | сертификат подписи пакета `.pkg` |
| `provisioningProfiles` | `com.openidealab.codelab` → `CodeLab Mac AppStore` | профиль для идентификатора бандла |
| `uploadSymbols` | `true` | включить символы отладки (`dSYM`) для отчётов о сбоях |
| `manageAppVersionAndBuildNumber` | `true` | разрешить `xcodebuild` управлять версией и номером сборки |

Сертификаты и профиль `CodeLab Mac AppStore` должны быть установлены на машине сборки. Их значения хранятся у владельца учётной записи Apple Developer, а не в этом документе.

## Метаданные (`macos/Runner/Info.plist`)

| Ключ | Значение |
|---|---|
| `CFBundleShortVersionString` | `$(FLUTTER_BUILD_NAME)` — версия из `pubspec.yaml` |
| `CFBundleVersion` | `$(FLUTTER_BUILD_NUMBER)` — номер сборки; для App Store должен расти с каждой загрузкой |
| `LSMinimumSystemVersion` | `$(MACOSX_DEPLOYMENT_TARGET)` |
| `LSApplicationCategoryType` | `public.app-category.developer-tools` |
| `ITSAppUsesNonExemptEncryption` | `false` — приложение использует только стандартное шифрование ОС; анкету Export Compliance при загрузке заполнять не нужно |

## Отличия App Store и DMG

| Параметр | Mac App Store (`.pkg`) | Прямое распространение (`.dmg`) |
|---|---|---|
| App Sandbox | обязателен; в 0.1.0 выключен, поэтому публикация в магазин не работает | выключен (`Release.entitlements`) |
| Сертификат приложения | `Apple Distribution` | `Developer ID Application` только в режиме `signed` |
| Сертификат пакета | `3rd Party Mac Developer Installer` | не нужен, нотаризация через `notarytool` только в режиме `signed` |
| Профиль | `CodeLab Mac AppStore` | не нужен |
