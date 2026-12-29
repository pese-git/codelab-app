#!/usr/bin/env bash
# Упаковывает релизный бандл CodeLab для Linux в .deb и .AppImage.
#
# Почему: `flutter build linux` даёт только каталог бандла; для установки
# через apt и запуска одним файлом нужны пакеты с ярлыком и иконкой.
#
# Для чего: шаг упаковки скриптов Melos `build:linux:deb`,
# `build:linux:appimage` и `build:linux:all` (корневой pubspec.yaml); архив
# .tar.gz эти скрипты собирают сами. Единственные источники данных пакета:
#   * версия — поле `version` из apps/codelab_desktop/pubspec.yaml
#     (без номера сборки после `+`);
#   * идентификатор — APPLICATION_ID и BINARY_NAME из linux/CMakeLists.txt;
#   * ярлык — linux/packaging/<APPLICATION_ID>.desktop: имя файла и
#     StartupWMClass совпадают с APPLICATION_ID, иначе GNOME и KDE не связывают
#     окно с иконкой (docs/design/brand/README.md);
#   * иконки — data/icons/hicolor из бандла (ставит linux/CMakeLists.txt).
#
# Как использовать: сначала `fvm flutter build linux --release`, затем
#   scripts/package_linux.sh deb|appimage|all      (по умолчанию all)
# Каталог запуска не важен: скрипт сам переходит в apps/codelab_desktop.
# Для .deb нужны dpkg-deb и переменные DEBFULLNAME и DEBEMAIL (поле
# Maintainer, как у стандартных инструментов Debian); для .AppImage —
# appimagetool в PATH. В режиме all без appimagetool шаг .AppImage
# пропускается с предупреждением, в режиме appimage — ошибка.
# Пакеты кладутся в apps/codelab_desktop/build/linux/packages/.
set -euo pipefail

die() {
  echo "package_linux.sh: $*" >&2
  exit 1
}

MODE="${1:-all}"
case "$MODE" in
  deb | appimage | all) ;;
  *) die "unknown mode '$MODE' (expected: deb, appimage, all)" ;;
esac

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../apps/codelab_desktop" && pwd)"
cd "$APP_DIR"

# Версия пакета следует версии приложения; номер сборки (`+1`) нужен только
# магазинам и в имя пакета не попадает.
VERSION="$(sed -n 's/^version:[[:space:]]*\([^+[:space:]]*\).*/\1/p' pubspec.yaml)"
[ -n "$VERSION" ] || die "cannot read version from $APP_DIR/pubspec.yaml"

APP_ID="$(sed -n 's/^set(APPLICATION_ID "\(.*\)")/\1/p' linux/CMakeLists.txt)"
BINARY_NAME="$(sed -n 's/^set(BINARY_NAME "\(.*\)")/\1/p' linux/CMakeLists.txt)"
[ -n "$APP_ID" ] || die "cannot read APPLICATION_ID from linux/CMakeLists.txt"
[ -n "$BINARY_NAME" ] || die "cannot read BINARY_NAME from linux/CMakeLists.txt"

PKG_NAME="codelab-app"
DESKTOP_FILE="linux/packaging/${APP_ID}.desktop"
[ -f "$DESKTOP_FILE" ] || die "desktop entry $DESKTOP_FILE not found (must match APPLICATION_ID)"
ICON_NAME="$(sed -n 's/^Icon=//p' "$DESKTOP_FILE")"
SUMMARY="$(sed -n 's/^Comment=//p' "$DESKTOP_FILE")"

UNAME_ARCH="$(uname -m)"
case "$UNAME_ARCH" in
  aarch64 | arm64) FLUTTER_ARCH="arm64" DEB_ARCH="arm64" APPIMAGE_ARCH="aarch64" ;;
  x86_64) FLUTTER_ARCH="x64" DEB_ARCH="amd64" APPIMAGE_ARCH="x86_64" ;;
  *) die "unsupported architecture $UNAME_ARCH" ;;
esac

BUNDLE_DIR="build/linux/${FLUTTER_ARCH}/release/bundle"
[ -x "${BUNDLE_DIR}/${BINARY_NAME}" ] ||
  die "release bundle not found in $APP_DIR/$BUNDLE_DIR; run 'fvm flutter build linux --release' first"
ICONS_DIR="${BUNDLE_DIR}/data/icons/hicolor"
[ -f "${ICONS_DIR}/256x256/apps/${ICON_NAME}.png" ] ||
  die "icon ${ICON_NAME}.png not found in $ICONS_DIR"

OUT_DIR="build/linux/packages"
mkdir -p "$OUT_DIR"

# Ярлык в пакете — копия linux/packaging без служебных комментариев; Exec
# остаётся именем бинаря, его находят через PATH (/usr/bin в .deb,
# usr/bin внутри AppImage).
install_desktop_entry() {
  grep -v '^#' "$DESKTOP_FILE" >"$1"
}

build_deb() {
  command -v dpkg-deb >/dev/null 2>&1 || die "dpkg-deb not found"
  [ -n "${DEBFULLNAME:-}" ] && [ -n "${DEBEMAIL:-}" ] ||
    die "set DEBFULLNAME and DEBEMAIL for the Maintainer field of the .deb"

  local root="${OUT_DIR}/deb_root"
  rm -rf "$root"
  mkdir -p "${root}/DEBIAN" "${root}/opt/${PKG_NAME}" "${root}/usr/bin" \
    "${root}/usr/share/applications" "${root}/usr/share/icons"
  cp -r "${BUNDLE_DIR}/." "${root}/opt/${PKG_NAME}/"
  ln -s "/opt/${PKG_NAME}/${BINARY_NAME}" "${root}/usr/bin/${BINARY_NAME}"
  install_desktop_entry "${root}/usr/share/applications/${APP_ID}.desktop"
  cp -r "$ICONS_DIR" "${root}/usr/share/icons/"

  local installed_size
  installed_size="$(du -sk "$root" | cut -f1)"
  cat >"${root}/DEBIAN/control" <<CONTROL
Package: ${PKG_NAME}
Version: ${VERSION}
Section: devel
Priority: optional
Architecture: ${DEB_ARCH}
Installed-Size: ${installed_size}
Depends: libgtk-3-0, libblkid1, liblzma5
Maintainer: ${DEBFULLNAME} <${DEBEMAIL}>
Homepage: https://github.com/pese-git/codelab-app
Description: CodeLab desktop client for AI coding agents
 ${SUMMARY}.
CONTROL

  dpkg-deb --build --root-owner-group "$root" \
    "${OUT_DIR}/${PKG_NAME}_${VERSION}_${DEB_ARCH}.deb"
  rm -rf "$root"
}

build_appimage() {
  if ! command -v appimagetool >/dev/null 2>&1; then
    [ "$MODE" = "appimage" ] && die "appimagetool not found in PATH"
    echo "WARNING: appimagetool не найден в PATH, шаг .AppImage пропущен." >&2
    return 0
  fi

  local appdir="${OUT_DIR}/AppDir"
  rm -rf "$appdir"
  mkdir -p "${appdir}/usr/bin" "${appdir}/usr/share/applications" "${appdir}/usr/share/icons"
  cp -r "${BUNDLE_DIR}/." "${appdir}/usr/bin/"
  cp -r "$ICONS_DIR" "${appdir}/usr/share/icons/"
  install_desktop_entry "${appdir}/usr/share/applications/${APP_ID}.desktop"
  # appimagetool ищет ярлык и иконку (по значению Icon=) в корне AppDir.
  cp "${appdir}/usr/share/applications/${APP_ID}.desktop" "${appdir}/${APP_ID}.desktop"
  cp "${ICONS_DIR}/256x256/apps/${ICON_NAME}.png" "${appdir}/${ICON_NAME}.png"

  cat >"${appdir}/AppRun" <<APPRUN
#!/bin/sh
HERE="\$(dirname "\$(readlink -f "\$0")")"
exec "\${HERE}/usr/bin/${BINARY_NAME}" "\$@"
APPRUN
  chmod +x "${appdir}/AppRun"

  ARCH="$APPIMAGE_ARCH" appimagetool --appimage-extract-and-run "$appdir" \
    "${OUT_DIR}/${PKG_NAME}-${VERSION}-${APPIMAGE_ARCH}.AppImage"
  rm -rf "$appdir"
}

case "$MODE" in
  deb) build_deb ;;
  appimage) build_appimage ;;
  all)
    build_deb
    build_appimage
    ;;
esac

echo "Готовые пакеты лежат в: ${APP_DIR}/${OUT_DIR}"
