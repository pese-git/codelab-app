# Сборка и упаковка CodeLab Desktop для Windows

Документ описывает, как собрать приложение под Windows, подготовить портативные ZIP и проверить упаковку MSIX. Он для тех, кто собирает дистрибутивы: разработчиков и CI. Здесь же — сборка терминального клиента `codelab` и агента `codelab-agent` на Windows.

Сборка выполняется только на Windows. Кросс-компиляция с macOS или Linux не поддерживается. Общая картина сборки, данных и журналов приложения — в [эксплуатации приложения](../doc/operations.md).

## Требования к окружению

1. **FVM и Flutter.** Версия закреплена в `.fvmrc`:

   ```powershell
   fvm install
   fvm flutter --version
   ```

2. **Visual Studio с компонентами C++.** В Visual Studio Installer выберите рабочую нагрузку «Разработка классических приложений на C++» (Desktop development with C++) и отметьте в ней средства сборки MSVC для вашей архитектуры (x64 или ARM64), Windows SDK и «Средства C++ CMake для Windows». Подходящую версию Visual Studio сообщает `flutter doctor`. После установки перезапустите терминал.
3. **Режим разработчика.** Включите его в параметрах Windows (раздел «Для разработчиков»): плагины Flutter создают символические ссылки.
4. **Проверка:**

   ```powershell
   fvm flutter doctor -v
   ```

   Пункт «Visual Studio - develop Windows apps» должен быть отмечен. Ошибку `Android toolchain` при сборке только под Windows можно игнорировать.
5. **Подготовка репозитория** — из корня:

   ```powershell
   fvm dart pub get
   fvm dart run melos bootstrap
   ```

   Генерация кода — шаг из [запуска из исходников](../../../docs/user/run-from-source.md#1-подготовка).

## Идентификаторы сборки

| Что | Значение | Где задано |
|---|---|---|
| имя исполняемого файла | `codelab_desktop.exe` | `BINARY_NAME` в `windows/CMakeLists.txt` |
| производитель | `OpenIdeaLab` | `CompanyName` и `LegalCopyright` в `windows/runner/Runner.rc` |
| иконка | `windows/runner/resources/app_icon.ico` | — |
| идентификатор MSIX | `com.openidealab.codelab` | `identity_name` в `msix_config` файла `apps/codelab_desktop/pubspec.yaml` |

## Сборка приложения

Из корня репозитория:

```powershell
fvm dart run melos run build:windows
```

Результат: `apps\codelab_desktop\build\windows\x64\runner\Release\codelab_desktop.exe` (на ARM-хосте каталог `arm64` вместо `x64`).

Приложение запускается только вместе с соседними файлами каталога `Release`: `flutter_windows.dll`, `data\`, библиотеками плагинов. Для переноса на другой компьютер заархивируйте весь каталог:

```powershell
Compress-Archive -Path apps\codelab_desktop\build\windows\x64\runner\Release\* -DestinationPath codelab_desktop-windows-x64.zip -Force
```

Отдельного скрипта Melos для `.zip` нет.

В CI (`release.yml`, джоб `build-desktop`) выполняется тот же `melos run build:windows` на нативном раннере каждой архитектуры: `windows-2022` для `windows-x64` и `windows-11-arm` для `windows-arm64`. Кросс-компиляции нет: у `flutter build windows` нет флага целевой платформы, архитектуру задаёт хост. Джоб проверяет наличие `codelab_desktop.exe`, читает поле `Machine` у каждого `.exe` и `.dll` каталога `Release` (`8664` для x64, `AA64` для arm64) и загружает каталог целиком в промежуточный артефакт `build-desktop-windows-x64` или `build-desktop-windows-arm64`. Каталог загружается до диагностической упаковки MSIX, чтобы добавленный упаковщиком `AppxManifest.xml` не попал в ZIP.

Подробности и разбор сбоя проверки архитектуры — в разделе [«Windows: архитектуры и файлы выпуска»](../../../docs/ops/ci-and-release.md#windows-архитектуры-и-файлы-выпуска) руководства по CI.

### Какой файл выпуска выбрать

В ручном прогоне `release.yml` (`workflow_dispatch`) джоб `pack-windows` на `windows-2022` собирает четыре ZIP без подписи Authenticode. Скачайте артефакт `release-files` и сверьте контрольную сумму выбранного архива с `SHA256SUMS`. Это пробная сборка без публикации.

Распакуйте архив приложения целиком и запустите `codelab_desktop.exe`. Для работы из терминала выберите архив CLI с `codelab.exe` и `codelab-agent.exe`.

| Компьютер | Приложение | CLI и агент |
|---|---|---|
| Процессор Intel или AMD | `codelab-app-<версия>-windows-x64.zip` | `codelab-cli-<версия>-windows-x64.zip` |
| ПК на ARM с Windows 11 | `codelab-app-<версия>-windows-arm64.zip` | `codelab-cli-<версия>-windows-arm64.zip` |

Заявлена только Windows 11 на ARM. Windows 10 на ARM не поддерживается.

Джоб `verify` выбирает один режим для обеих архитектур. Только для версий `0.x` переменная репозитория `WINDOWS_SIGNING_MODE=unsigned` разрешает упаковку без подписи. При пустом значении или `signed` подпись обязательна. Начиная с основной версии 1, включая `1.0.0-rc.1`, значение `unsigned` игнорируется с предупреждением. Другие значения вызывают ошибку. Ручной прогон всегда использует `dry-run`.

Пока Authenticode не подключён, `verify` останавливает запуск в режиме `signed` до сборки. При выпуске по тегу после успешного `checksums` задание `attest` сверяет суммы и создаёт аттестацию происхождения всех файлов из `SHA256SUMS`, включая четыре ZIP для Windows. Только после успешной аттестации `publish` может создать черновик выпуска. При ручном запуске `checksums` проверяет комплект, а `attest` и `publish` пропускаются.

Если после обновления SDK сборка падает с ошибками `C1083` о файлах в `windows\flutter\ephemeral\`, очистите сборку:

```powershell
cd apps\codelab_desktop
fvm flutter clean
Remove-Item -Recurse -Force -ErrorAction SilentlyContinue windows\flutter\ephemeral
fvm flutter pub get
cd ..\..
```

## Сборка `codelab.exe` и `codelab-agent.exe`

Скрипты `build:cli` и `build:agent` вызывают `scripts/build_bin.dart`: он создаёт `build/bin` и добавляет `.exe` на Windows. Архитектура бинарей — архитектура Dart SDK, которым запущен скрипт; на ARM-хосте она должна быть arm64 (в CI это обеспечивает `PROCESSOR_ARCHITECTURE=ARM64` джоба `build-cli`). Для обоих файлов джоб проверяет поле `Machine` перед загрузкой артефакта.

```powershell
fvm dart run melos run build:cli
fvm dart run melos run build:agent
```

Результат: `build\bin\codelab.exe` и `build\bin\codelab-agent.exe`.

## Пакет MSIX

Пакет `.msix` собирает dev-зависимость `msix`, она уже подключена в `apps/codelab_desktop/pubspec.yaml`. Параметры пакета — блок `msix_config` в том же файле:

| Ключ | Значение |
|---|---|
| `display_name` | `CodeLab Desktop` |
| `publisher_display_name` | `CodeLab` |
| `identity_name` | `com.openidealab.codelab` |
| `msix_version` | `0.1.0.1` (четыре числа) |
| `sign_msix` | `true` |
| `install_certificate` | `false` |

Версия `msix_version` не берётся из `version`: при выпуске новой версии меняйте её вручную.

Сборка (скрипт Melos запускает `fvm dart run msix:create`; приложение собирается внутри этого шага):

```powershell
fvm dart run melos run build:windows:msix
```

Результат: `apps\codelab_desktop\build\windows\x64\runner\Release\codelab_desktop.msix` (на ARM-хосте с `--architecture arm64` — каталог `arm64`).

**На ARM-хосте** `msix_config` архитектуру не задаёт, и пакет `msix` по умолчанию ищет каталог `x64`. Упаковывайте arm64-сборку явным флагом, из каталога `apps\codelab_desktop` (скрипт `build:windows:msix` флаг не передаёт):

```powershell
fvm dart run msix:create --architecture arm64
```

Параметров для публикации в Microsoft Store (например, `store: true`) в `msix_config` нет: текущая конфигурация подписывает пакет тестовым сертификатом. Для магазина настройте их по документации пакета `msix`.

### Сборка MSIX в CI

Только при ручном запуске `release.yml` в режиме `dry-run` шаг «Упаковка MSIX без подписи» (джоб `build-desktop`, на раннере своей архитектуры) берёт уже собранный каталог `Release` и вызывает `msix:create` с параметрами `--build-windows false`, `--sign-msix false`, `--publisher`, `--architecture` (`x64` или `arm64` из матрицы), `--output-name codelab-app-<версия>-<цель>` и `--output-path` в `dist`. Цель — `windows-x64` или `windows-arm64`. Результат — `codelab-app-<версия>-<цель>.msix` в отдельном артефакте `build-desktop-<цель>-msix`. Следующий шаг сверяет `ProcessorArchitecture` в `AppxManifest.xml` с архитектурой цели. Флаг `--architecture` обязателен у каждого вызова `msix:create` в `release.yml`: без него пакет ищет каталог `x64`; это проверяет сторож.

`Publisher` берётся из переменной репозитория `MSIX_PUBLISHER`. При пустом значении шаг использует `CN=CodeLab Dry Run` и печатает предупреждение. На тегах сборка, проверка и загрузка MSIX пропускаются.

Диагностический пакет предназначен только для проверки упаковки. Он не входит в ZIP, `SHA256SUMS` или GitHub Release. В манифестах обоих пакетов из [пробного прогона](https://github.com/pese-git/codelab-app/actions/runs/50654265410) для x64 и arm64 указана минимальная версия Windows 10 1809 (`MinVersion="10.0.17763.0"`). Установка на этой версии Windows не проверялась.

### Локальная установка пакета

Пакет, подписанный тестовым сертификатом, можно установить двойным щелчком или из PowerShell:

```powershell
Add-AppxPackage .\apps\codelab_desktop\build\windows\x64\runner\Release\codelab_desktop.msix
```

Если установка падает с ошибкой доверия к сертификату (обычно `0x800B010A` или `0x800B0109`) или с `0x800B0100` (пакет не подписан), один раз настройте доверие к сертификату. Выполните в PowerShell от имени администратора:

```powershell
$msix = Resolve-Path ".\apps\codelab_desktop\build\windows\x64\runner\Release\codelab_desktop.msix"

# 1. Издатель из манифеста пакета
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::OpenRead($msix)
$manifest = ([System.IO.StreamReader]($zip.GetEntry("AppxManifest.xml").Open())).ReadToEnd()
$zip.Dispose()
$publisher = ([xml]$manifest).Package.Identity.Publisher

# 2. Самоподписанный сертификат с этим издателем в доверенные корневые
$cert = New-SelfSignedCertificate -Type Custom -Subject $publisher -KeyUsage DigitalSignature `
  -FriendlyName "CodeLab MSIX test" -CertStoreLocation "Cert:\CurrentUser\My" `
  -TextExtension @("2.5.29.37={text}1.3.6.1.5.5.7.3.3", "2.5.29.19={text}")
Export-Certificate -Cert $cert -FilePath "$env:TEMP\codelab_msix.cer"
Import-Certificate -FilePath "$env:TEMP\codelab_msix.cer" -CertStoreLocation Cert:\LocalMachine\Root

# 3. Подпись пакета и установка
$signtool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe" |
  Sort-Object FullName -Descending | Select-Object -First 1
& $signtool.FullName sign /fd SHA256 /sha1 $cert.Thumbprint $msix
Add-AppxPackage $msix
```

Такой сертификат годится только для локальной проверки: после проверки удалите его из хранилища «Доверенные корневые центры сертификации».

## Установщик `Setup.exe` (необязательно)

В репозитории нет сценария установщика. Если для распространения вне Microsoft Store нужен мастер установки, его можно собрать из каталога `Release` в Inno Setup (`winget install JRSoftware.InnoSetup`). Минимальный сценарий `windows\installer.iss`:

```iss
[Setup]
AppName=CodeLab
AppVersion=<версия из pubspec.yaml>
DefaultDirName={autopf}\CodeLab
DefaultGroupName=CodeLab
OutputDir=..\build\windows\dist
OutputBaseFilename=CodeLab-Setup
Compression=lzma2
SolidCompression=yes
ArchitecturesInstallIn64BitMode=x64compatible

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\CodeLab"; Filename: "{app}\codelab_desktop.exe"
Name: "{autodesktop}\CodeLab"; Filename: "{app}\codelab_desktop.exe"
```

Сборка из каталога `apps\codelab_desktop`:

```powershell
iscc windows\installer.iss
```

## SmartScreen

При запуске неподписанных файлов из скачанного ZIP Windows может показать предупреждение SmartScreen или заблокировать запуск по правилам безопасности компьютера. Проверка `SHA256SUMS` подтверждает совпадение архива с контрольной суммой, но не удостоверяет издателя.
