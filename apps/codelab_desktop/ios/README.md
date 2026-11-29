# Сборка и поставка CodeLab Desktop для iOS

Документ описывает сборку приложения под iOS, упаковку в `.ipa` и загрузку в App Store Connect. Он для тех, кто собирает дистрибутивы: разработчиков и CI. Сборка для macOS — в [README macOS](../macos/README.md). Поддержка iOS у приложения не заявлена ([эксплуатация](../doc/operations.md#платформы)): документ описывает настроенные скрипты и файлы конфигурации, а не проверенный процесс выпуска.

Сборка выполняется только на macOS с Xcode.

## Идентификаторы сборки

| Что | Значение | Где задано |
|---|---|---|
| имя на экране | `Codelab Desktop` | `CFBundleDisplayName` в `ios/Runner/Info.plist` |
| идентификатор бандла | `com.openidealab.codelab` | `PRODUCT_BUNDLE_IDENTIFIER` в `ios/Runner.xcodeproj/project.pbxproj` |
| версия и номер сборки | поле `version` (`<версия>+<номер сборки>`) | `apps/codelab_desktop/pubspec.yaml`; в `Info.plist` — `FLUTTER_BUILD_NAME` и `FLUTTER_BUILD_NUMBER` |
| минимальная iOS | 15.0 | `IPHONEOS_DEPLOYMENT_TARGET` в `project.pbxproj` |

## Скрипты Melos

Скрипты запускаются из корня репозитория. Подготовка репозитория — в [запуске из исходников](../../../docs/user/run-from-source.md#1-подготовка).

| Скрипт | Что делает | Результат (от `apps/codelab_desktop`) |
|---|---|---|
| `build:ios:appstore` | `fvm flutter build ipa --release --export-options-plist=ios/ExportOptions-AppStore.plist` | `build/ios/ipa/*.ipa` |
| `deploy:ios:appstore` | загружает `build/ios/ipa/*.ipa` в App Store Connect через `xcrun altool` | — |

```bash
fvm dart run melos run build:ios:appstore
fvm dart run melos run deploy:ios:appstore
```

`deploy:ios:appstore` читает из окружения идентификаторы ключа API App Store Connect:

| Переменная | Что содержит |
|---|---|
| `APPSTORE_KEY_ID` | идентификатор ключа API |
| `APPSTORE_ISSUER_ID` | идентификатор издателя (Issuer ID) |

Файл ключа `.p8` хранится вне репозитория, в каталоге, где его ищет `altool`. Значения переменных и ключ не записывайте в репозиторий и журналы CI.

## Параметры экспорта (`ios/ExportOptions-AppStore.plist`)

Файл читает `flutter build ipa`, когда упаковывает архив в `.ipa`.

| Ключ | Значение в репозитории | Смысл |
|---|---|---|
| `method` | `app-store` | способ распространения: App Store |
| `teamID` | идентификатор команды разработчика | задаётся вашей учётной записью Apple Developer |
| `signingStyle` | `manual` | сертификаты и профиль заданы явно |
| `signingCertificate` | сертификат `Apple Distribution` | сертификат подписи приложения |
| `provisioningProfiles` | `com.openidealab.codelab` → `CodeLab Ios AppStore` | профиль для идентификатора бандла |
| `uploadSymbols` | `true` | включить символы отладки (`dSYM`) для отчётов о сбоях |
| `manageAppVersionAndBuildNumber` | `true` | разрешить `xcodebuild` управлять версией и номером сборки |

Сертификат и профиль `CodeLab Ios AppStore` должны быть установлены на машине сборки. Их значения хранятся у владельца учётной записи Apple Developer, а не в этом документе. Для конфигурации `Release` в `project.pbxproj` заданы ручная подпись и тот же профиль для устройств (`sdk=iphoneos*`).

## Метаданные (`ios/Runner/Info.plist`)

| Ключ | Значение |
|---|---|
| `CFBundleShortVersionString` | `$(FLUTTER_BUILD_NAME)` — версия из `pubspec.yaml` |
| `CFBundleVersion` | `$(FLUTTER_BUILD_NUMBER)` — номер сборки; для App Store должен расти с каждой загрузкой |
| `ITSAppUsesNonExemptEncryption` | `false` — приложение использует только стандартное шифрование ОС; анкету Export Compliance при загрузке заполнять не нужно |

Файла `Runner.entitlements` в проекте нет. В `Info.plist` нет строк `NS…UsageDescription` и ключей доступа к папке `Documents`. Если плагин или новая функция потребует камеру, микрофон или локальную сеть, добавьте соответствующий `NS…UsageDescription`: без него App Store отклонит сборку при загрузке.
