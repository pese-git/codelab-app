#!/bin/bash
# D19–D22. Вызывать из корня после загрузки артефактов macOS в inputs/.
# signed и unsigned — только для тегов, dry-run — для ручного запуска.
# Шаг always() вызывает cleanup даже при сбое подписи или отмене задания.
set +x
set -euo pipefail

fail() {
  echo "::error::$1" >&2
  exit 1
}

[[ ${RUNNER_TEMP:-} == /* && $RUNNER_TEMP != / ]] || fail 'Invalid RUNNER_TEMP'
work="$RUNNER_TEMP/codelab-macos-release"
keychain="$work/signing.keychain-db"

cleanup() {
  [[ -d $work && ! -L $work ]] || return 0
  local status=0
  if [[ -f $keychain ]]; then
    security delete-keychain "$keychain" || status=1
  fi
  rm -rf "$work"
  return "$status"
}

mode=${1:-}
case "$mode" in
  cleanup) cleanup; exit 0 ;;
  signed)
    [[ ${GITHUB_EVENT_NAME:-} == push && ${GITHUB_REF:-} == "refs/tags/v${VERSION:?}" ]] ||
      fail 'Signing requires a verified release tag'
    for name in MACOS_CERTIFICATE_P12_BASE64 MACOS_CERTIFICATE_PASSWORD \
      APPSTORE_API_KEY_P8_BASE64 APPSTORE_KEY_ID APPSTORE_ISSUER_ID APPLE_TEAM_ID; do
      [[ -n ${!name:-} ]] || fail "Missing $name"
      # Внешние программы не должны наследовать секреты из окружения шага.
      export -n "${name?}"
    done
    ;;
  unsigned)
    # D19а. Проверяем границу повторно перед упаковкой без ключей Apple.
    [[ ${GITHUB_EVENT_NAME:-} == push && ${VERSION:-} == 0.* &&
       ${GITHUB_REF:-} == "refs/tags/v$VERSION" ]] ||
      fail 'Unsigned release requires a verified 0.x tag'
    echo '::warning::macOS release without Developer ID or notarization'
    ;;
  dry-run)
    [[ ${GITHUB_EVENT_NAME:-} == workflow_dispatch ]] || fail 'Manual runs only'
    echo '::warning::unsigned dry-run build'
    ;;
  *) fail 'Expected signed, unsigned, dry-run or cleanup' ;;
esac

[[ ${VERSION:-} =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || fail 'Invalid VERSION'
mkdir -m 700 "$work"
mkdir "$work/image" dist
ditto -x -k inputs/build-desktop-macos-universal/codelab-app-macos-universal.app.zip "$work/image"
app="$work/image/codelab_app.app"
[[ -d $app && ! -L $app ]] || fail 'Missing codelab_app.app'
ln -s /Applications "$work/image/Applications"
dmg="dist/CodeLab-$VERSION-macos-universal.dmg"
cli="codelab-$VERSION-macos-arm64"
agent="codelab-agent-$VERSION-macos-arm64"
for file in "$cli" "$agent"; do
  # download-artifact не сохраняет права на исполнение.
  install -m 755 "inputs/build-cli-macos-arm64/$file" "dist/$file"
done

# security -i принимает команды через stdin. Экранируем аргументы для его
# собственного разбора и не передаём пароли в argv или журнал.
keychain_command() {
  local arg
  for arg in "$@"; do
    [[ $arg != *$'\n'* && $arg != *$'\r'* ]] || fail 'Invalid keychain argument'
    arg=${arg//\\/\\\\}
    arg=${arg//\"/\\\"}
    printf '"%s" ' "$arg"
  done
  printf '\n'
}
security_step() {
  keychain_command "$@" | security -i >/dev/null 2>&1 || fail "Keychain step failed: $1"
}

prepare_credentials() {
  local password
  password=$(openssl rand -hex 32)
  security_step create-keychain -p "$password" "$keychain"
  security_step unlock-keychain -p "$password" "$keychain"
  security set-keychain-settings -lut 7200 "$keychain"
  (
    umask 077
    printf '%s' "$MACOS_CERTIFICATE_P12_BASE64" | base64 -D > "$work/cert.p12"
    printf '%s' "$APPSTORE_API_KEY_P8_BASE64" | base64 -D > "$work/key.p8"
  )
  security_step import "$work/cert.p12" -k "$keychain" -P "$MACOS_CERTIFICATE_PASSWORD" -T /usr/bin/codesign
  security_step set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain"

  # Профиль хранится в той же временной связке. При вводе через stdin
  # идентификаторы ключа не попадают в командную строку notarytool.
  printf '%s\n' "$work/key.p8" "$APPSTORE_KEY_ID" "$APPSTORE_ISSUER_ID" |
    xcrun notarytool store-credentials CodeLab --keychain "$keychain" >/dev/null 2>&1 ||
    fail 'Cannot validate App Store Connect credentials'
  rm "$work/cert.p12" "$work/key.p8"
  unset MACOS_CERTIFICATE_P12_BASE64 MACOS_CERTIFICATE_PASSWORD \
    APPSTORE_API_KEY_P8_BASE64 APPSTORE_KEY_ID APPSTORE_ISSUER_ID
}

sign_code() {
  codesign --force --sign "$identity" --keychain "$keychain" --options runtime --timestamp "$@"
}

notarize() {
  # submit может вернуть идентификатор заявки даже при ошибке. Каждый
  # вызов перезаписывает ответ. В журнал идут только проверенные поля.
  local result="$work/result.plist" rc=0 status id
  xcrun notarytool submit "$1" --wait --keychain-profile CodeLab --keychain "$keychain" \
    --output-format plist > "$result" 2>/dev/null || rc=$?
  status=$(plutil -extract status raw "$result" 2>/dev/null) || status=Unknown
  if [[ $rc == 0 && $status == Accepted ]]; then
    return 0
  fi
  case "$status" in
    Accepted|Invalid|Rejected|'In Progress') ;;
    *) status=Unknown ;;
  esac
  id=$(plutil -extract id raw "$result" 2>/dev/null) || id=''
  if [[ ! $id =~ ^[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$ ]]; then
    id=unavailable
  fi
  fail "Notarization failed for $1 (status=$status, id=$id)"
}

if [[ $mode == signed ]]; then
  prepare_credentials
  # Отбираем единственный доверенный Developer ID Application нужной команды.
  identity=$(security find-identity -v -p codesigning "$keychain" |
    awk -v team="($APPLE_TEAM_ID)" '/"Developer ID Application: / && index($0, team) {print $2}')
  [[ $identity =~ ^[[:xdigit:]]{40}$ ]] || fail 'Expected one Developer ID Application identity'

  # Обход от листьев к корню, без --deep и без обхода ссылок фреймворков.
  find "$app/Contents" -depth \( -name '*.framework' -o -name '*.dylib' -o \
    -name '*.app' -o -name '*.xpc' -o -name '*.appex' \) ! -type l -print0 > "$work/nested"
  while IFS= read -r -d '' file; do
    sign_code "$file"
  done < "$work/nested"
  sign_code --entitlements apps/codelab_desktop/macos/Runner/Release.entitlements "$app"
  for file in "$cli" "$agent"; do
    sign_code "dist/$file"
    codesign --verify --strict -vv "dist/$file"
  done

  # Для отдельных Mach-O тикет хранится у Apple, stapler принимает лишь пакет.
  ditto -c -k --keepParent "$app" "$work/app.zip"
  notarize "$work/app.zip"
  zip -j "$work/cli.zip" "dist/$cli" "dist/$agent"
  notarize "$work/cli.zip"
  xcrun stapler staple "$app"
  codesign --verify --strict -vv "$app"
  codesign -dvv "$app" 2> "$work/signature"
  grep -F 'flags=0x10000(runtime)' "$work/signature"
  grep -F 'Authority=Developer ID Application' "$work/signature"
  spctl -a -vv -t exec "$app"
  xcrun stapler validate "$app"
fi

hdiutil create -format UDZO -volname CodeLab -srcfolder "$work/image" "$dmg"
if [[ $mode == signed ]]; then
  codesign --sign "$identity" --keychain "$keychain" --timestamp "$dmg"
  notarize "$dmg"
  xcrun stapler staple "$dmg"
  codesign --verify --strict -vv "$dmg"
  spctl -a -vv -t open --context context:primary-signature "$dmg"
  xcrun stapler validate "$dmg"
fi
