#!/usr/bin/env bash
#
# Package the built Linux desktop bundle into distributable artifacts:
#   release/<ver>/keqdroid_<ver>_amd64.deb            (Debian/Ubuntu)
#   release/<ver>/keqdroid-<ver>-1.x86_64.rpm         (Fedora/openSUSE)
#   release/<ver>/keqdroid-<ver>-x86_64.AppImage      (universal incl. Arch)
#   release/<ver>/keqdroid-<ver>-linux-x64.tar.gz     (portable; AUR source)
#   release/<ver>/PKGBUILD                            (Arch, manual makepkg)
#   release/<ver>/aur/PKGBUILD + aur/.SRCINFO         (tool/publish_aur.sh)
#   release/<ver>/SHA256SUMS                          (the updater reads it)
#
# Run inside WSL/Linux AFTER tool/build_linux_wsl.sh:
#   wsl -e bash /mnt/c/.../keqdroid/tool/package_linux.sh
#
set -euo pipefail
umask 022

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_DIR"

APP=keqdroid
GH_OWNER=Lemonochka
GH_REPO=keqdroid
MAINTAINER="Lemonochka <noreply@users.noreply.github.com>"
ARCH_DEB=amd64
ARCH_AI=x86_64
PKGDESC="keqdroid proxy/VPN client (Xray, mihomo, sing-box; proxy + TUN)"
# у -bin-пакета лицензий больше своей: внутри лежат ядра, у Xray MPL, у mihomo GPL
LICENSES=(AGPL-3.0-only GPL-3.0-only MPL-2.0)

log() { echo ""; echo "==> $*"; }

VERSION="$(grep -E '^version:' pubspec.yaml | sed -E 's/^version:[[:space:]]*([0-9]+\.[0-9]+(\.[0-9]+)?).*/\1/')"
[ -n "$VERSION" ] || { echo "could not read version"; exit 1; }
TAG="v$VERSION"
log "Packaging $APP $TAG"

# --- build host GLib (fail closed) ------------------------------------------
# Собранное на новой GLib на старой не запускается: G_DEFINE_TYPE на
# заголовках 2.80 зовёт g_once_init_enter_pointer, которой нет в Ubuntu 22.04
# (2.72) и Debian 12 (2.74), и программа падает до окна. Флаг компилятора тут
# не спасает: библиотеки трея копируются в пакет прямо с машины сборки.
# Поэтому релиз собирается на старейшей поддерживаемой системе.
GLIB_FLOOR=2.72
GLIB_HOST="$(pkg-config --modversion glib-2.0 | cut -d. -f1,2)"
if [ "$(printf '%s\n%s\n' "$GLIB_FLOOR" "$GLIB_HOST" | sort -V | tail -n 1)" != "$GLIB_FLOOR" ]; then
  echo "  ERROR: this system has GLib $GLIB_HOST; release packages are built on GLib $GLIB_FLOOR"
  echo "         (Ubuntu 22.04: wsl -d Ubuntu-22.04), or they will not start on older systems"
  exit 1
fi

BUNDLE="$REPO_DIR/build/linux/x64/release/bundle"
if [ ! -x "$BUNDLE/$APP" ]; then
  log "Bundle missing — building first"
  bash "$REPO_DIR/tool/build_linux_wsl.sh"
fi

# --- geo data sanity (fail closed) ------------------------------------------
# The bundle's root-level geoip.dat/geosite.dat come from assets/bin/linux/,
# which linux/CMakeLists.txt installs wholesale; the flutter_assets copy under
# assets/bin/windows/ is pruned below. A stale bundle therefore ships old routing
# data while producing a perfectly valid sha256, which is how Linux packages
# silently kept months-old geo databases.
log "checking geo databases in the bundle"
for geo in geoip.dat geosite.dat; do
  [ -f "$BUNDLE/$geo" ] || { echo "  ERROR: $geo missing from the bundle"; exit 1; }
  src="$REPO_DIR/assets/bin/linux/$geo"
  if [ -f "$src" ]; then
    src_size="$(stat -c%s "$src")"
    out_size="$(stat -c%s "$BUNDLE/$geo")"
    if [ "$src_size" != "$out_size" ]; then
      echo "  ERROR: $geo is stale ($out_size bytes in bundle vs $src_size in assets/bin/linux)"
      echo "         re-run tool/build_linux_wsl.sh so CMake re-installs it"
      exit 1
    fi
  fi
  echo "  $geo OK ($(du -h "$BUNDLE/$geo" | cut -f1))"
done

OUT="$REPO_DIR/release/$VERSION"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK" 2>/dev/null || true' EXIT
mkdir -p "$OUT"
# Sidecars from an earlier run would end up in the release next to SHA256SUMS,
# which is exactly the duplication the manifest replaces.
rm -f "$OUT"/*.sha256

# --- staged payload (prune Windows cores; Linux build does not use them) ----
PAYLOAD="$WORK/payload"
mkdir -p "$PAYLOAD"
cp -a "$BUNDLE/." "$PAYLOAD/"
rm -rf "$PAYLOAD/data/flutter_assets/assets/bin/windows"
# Урезанная geoip тоже уходит: Flutter кладёт её ассетом ради Android, а на десктопе рядом с
# бинарником лежит полная база, которую и читает ядро.
rm -rf "$PAYLOAD/data/flutter_assets/assets/geo"
echo "payload size: $(du -sh "$PAYLOAD" | cut -f1)"

# --- bundle the AppIndicator library chain ----------------------------------
# tray_manager links libayatana-appindicator3 as NEEDED, and Flutter leaves the
# plugin's RUNPATH pointing at a build-time path. On distros that don't ship the
# lib (Arch/CachyOS) the app fails to even start. Copy the lib + its
# ayatana/dbusmenu deps next to the plugin and repoint RUNPATHs at $ORIGIN so
# the bundle is self-contained. (gtk/glib are assumed present on any desktop;
# the .deb also declares the dep, which is harmless there.)
log "bundling AppIndicator libs"
command -v patchelf >/dev/null || { apt-get update -y >/dev/null && apt-get install -y patchelf >/dev/null; }
PL_LIB="$PAYLOAD/lib"
_seen=" "
_stage_lib() {
  local name="$1" src dep
  case "$_seen" in *" $name "*) return 0 ;; esac
  _seen="$_seen$name "
  # No early `exit` in awk: it closes the pipe while ldconfig is still writing,
  # ldconfig dies on SIGPIPE, and `set -o pipefail` turns that into a fatal 141
  # for the whole script. Whether it happens is a race on ldconfig's output
  # timing, so it fails only sometimes. Read all input, keep the first match.
  src="$(ldconfig -p | awk -v n="$name" '$1 == n && !found { print $NF; found = 1 }')"
  if [ -z "$src" ] || [ ! -f "$src" ]; then echo "  WARN: $name not found on host"; return 0; fi
  cp -Lu "$src" "$PL_LIB/$name"
  patchelf --set-rpath '$ORIGIN' "$PL_LIB/$name" 2>/dev/null || true
  for dep in $(ldd "$src" 2>/dev/null | awk '/=>/{print $1}'); do
    case "$dep" in *ayatana*|*dbusmenu*) _stage_lib "$dep" ;; esac
  done
}
_stage_lib libayatana-appindicator3.so.1
# the tray plugin's RUNPATH is a stale build-time path -> point it at its own dir
if [ -f "$PL_LIB/libtray_manager_plugin.so" ]; then
  patchelf --set-rpath '$ORIGIN' "$PL_LIB/libtray_manager_plugin.so" 2>/dev/null || true
fi
echo "  bundled: $(ls "$PL_LIB" 2>/dev/null | grep -E 'ayatana|dbusmenu' | tr '\n' ' ')"

# WSL видит файлы с диска C: как 0777, и cp -a с rsync -a уносили это в пакет: любой
# пользователь подменял ядро, которое в TUN идёт под root (GHSA-q8fw-hcr5-f8p6)
normalize_modes() { # $1 = дерево, дальше исполняемые внутри него
  local root="$1"; shift
  find "$root" -type d -exec chmod 0755 {} +
  find "$root" -type f -exec chmod 0644 {} +
  local f
  for f in "$@"; do chmod 0755 "$root/$f"; done
}
assert_not_writable() { # $1 = имя пакета, stdin = листинг с правами в первом столбце
  local bad
  bad="$(awk '$1 !~ /^l/ && (substr($1, 6, 1) == "w" || substr($1, 9, 1) == "w")')"
  [ -z "$bad" ] || { echo "  ERROR: $1 has group/world-writable entries:"; echo "$bad" | head -20; exit 1; }
}
normalize_modes "$PAYLOAD" "$APP" mihomo xray

# --- icon -------------------------------------------------------------------
ICON_SRC="$REPO_DIR/assets/icon.png"
[ -f "$ICON_SRC" ] || ICON_SRC=""

# Окно называет себя id приложения (g_set_prgname в linux/runner), и этот id служит
# его WM_CLASS на X11 и app_id на Wayland. Окно с ярлыком, а с ним и с иконкой,
# среда связывает по StartupWMClass; со значением keqdroid связи не было, и
# иконки не было нигде. Имя файла ярлыка прежнее, иначе после обновления
# пропали бы значки, закреплённые в доке. Иконка ставится и под именем окна:
# доки на wlroots ищут её в теме прямо по app_id.
# KWin (Alt+Tab, обзор окон) ищет ярлык только по имени $APP_ID.desktop, иначе
# рисует значок Wayland, поэтому рядом скрытый двойник под этим именем.
APP_ID=com.keqdroid.keqdroid

write_desktop() { # $1 = exec name, $2 = dest file
  cat > "$2" <<EOF
[Desktop Entry]
Type=Application
Name=KeqDroid
Comment=keqdroid proxy/VPN client
Exec=$1 %u
MimeType=x-scheme-handler/keqdroid;x-scheme-handler/keqdis;
Icon=$APP
Categories=Network;
Terminal=false
StartupWMClass=$APP_ID
EOF
}

# без StartupWMClass: с этой строкой панель Plasma и GNOME привязали бы окно к двойнику, а не к закреплённому ярлыку
write_window_entry() { # $1 = exec name, $2 = dest file
  cat > "$2" <<EOF
[Desktop Entry]
Type=Application
Name=KeqDroid
Exec=$1 %u
Icon=$APP
NoDisplay=true
EOF
}

# ============================================================================
# 1) tar.gz (portable bundle)
# ============================================================================
log "tar.gz"
TARROOT="$WORK/$APP"
mkdir -p "$TARROOT"
cp -a "$PAYLOAD/." "$TARROOT/"
TARBALL="$OUT/$APP-$VERSION-linux-x64.tar.gz"
( cd "$WORK" && tar czf "$TARBALL" "$APP" )
tar tvzf "$TARBALL" | assert_not_writable "$(basename "$TARBALL")"
echo "  -> $(basename "$TARBALL")"

# ============================================================================
# 2) .deb
# ============================================================================
log ".deb"
DEBROOT="$WORK/deb"
mkdir -p "$DEBROOT/DEBIAN" "$DEBROOT/opt/$APP" \
         "$DEBROOT/usr/bin" \
         "$DEBROOT/usr/share/applications" \
         "$DEBROOT/usr/share/icons/hicolor/256x256/apps"
cp -a "$PAYLOAD/." "$DEBROOT/opt/$APP/"
ln -s "/opt/$APP/$APP" "$DEBROOT/usr/bin/$APP"
write_desktop "$APP" "$DEBROOT/usr/share/applications/$APP.desktop"
write_window_entry "$APP" "$DEBROOT/usr/share/applications/$APP_ID.desktop"
if [ -n "$ICON_SRC" ]; then
  cp "$ICON_SRC" "$DEBROOT/usr/share/icons/hicolor/256x256/apps/$APP.png"
  cp "$ICON_SRC" "$DEBROOT/usr/share/icons/hicolor/256x256/apps/$APP_ID.png"
fi

INSTALLED_KB="$(du -sk "$DEBROOT" | cut -f1)"
cat > "$DEBROOT/DEBIAN/control" <<EOF
Package: $APP
Version: $VERSION
Section: net
Priority: optional
Architecture: $ARCH_DEB
Maintainer: $MAINTAINER
Installed-Size: $INSTALLED_KB
Depends: libgtk-3-0t64 | libgtk-3-0, libglib2.0-0t64 | libglib2.0-0, libstdc++6, zlib1g, libx11-6, libayatana-appindicator3-1
Recommends: pkexec | policykit-1, polkitd | policykit-1, gnome-shell-extension-appindicator, xdg-desktop-portal-gtk | xdg-desktop-portal-kde | xdg-desktop-portal-gnome | zenity
Description: keqdroid proxy/VPN client
 Xray, mihomo and sing-box client with proxy and TUN modes.
 TUN mode requests root via pkexec (polkit) at connect time, so polkit and a
 polkit authentication agent have to be installed for it.
EOF
# 0.35.0 и раньше ставили /opt/keqdroid с 0777, а права существующего каталога dpkg при обновлении не меняет
cat > "$DEBROOT/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = configure ]; then
  chmod -R go-w "$DPKG_ROOT/opt/keqdroid"
fi
EOF
normalize_modes "$DEBROOT" "opt/$APP/$APP" "opt/$APP/mihomo" "opt/$APP/xray" DEBIAN/postinst
DEB="$OUT/${APP}_${VERSION}_${ARCH_DEB}.deb"
dpkg-deb --root-owner-group --build "$DEBROOT" "$DEB" >/dev/null
dpkg-deb -c "$DEB" | assert_not_writable "$(basename "$DEB")"
echo "  -> $(basename "$DEB")"

# ============================================================================
# 3) .rpm
# ============================================================================
# Собирается rpmbuild'ом прямо здесь, на Ubuntu: пакет только перекладывает
# готовый бандл в /opt, компилировать под Fedora нечего.
#
# AutoReqProv выключен намеренно. Автоматика прочла бы каждую .so бандла и
# потребовала бы в том числе то, что лежит в нём же (libflutter_linux_gtk,
# appindicator), а имена пакетов у Fedora и openSUSE разные. Зависимости
# названы sonames: их резолвит любой rpm-дистрибутив. Build-id-ссылки тоже
# выключены: у любого другого Flutter-приложения libflutter_linux_gtk.so с тем
# же build-id, и два пакета подрались бы за один файл в /usr/lib/.build-id.
log ".rpm"
command -v rpmbuild >/dev/null || { apt-get update -y >/dev/null && apt-get install -y rpm >/dev/null; }
RPMTOP="$WORK/rpm"
mkdir -p "$RPMTOP/BUILD" "$RPMTOP/RPMS" "$RPMTOP/SOURCES" "$RPMTOP/SPECS" "$RPMTOP/SRPMS"
RPM_DESKTOP="$WORK/rpm-$APP.desktop"
write_desktop "$APP" "$RPM_DESKTOP"
RPM_WINDOW_DESKTOP="$WORK/rpm-$APP_ID.desktop"
write_window_entry "$APP" "$RPM_WINDOW_DESKTOP"
RPM_ICON_INSTALL=""
RPM_ICON_FILE=""
if [ -n "$ICON_SRC" ]; then
  RPM_ICON_INSTALL="install -Dm644 \"$ICON_SRC\" %{buildroot}/usr/share/icons/hicolor/256x256/apps/$APP.png
install -Dm644 \"$ICON_SRC\" %{buildroot}/usr/share/icons/hicolor/256x256/apps/$APP_ID.png"
  RPM_ICON_FILE="/usr/share/icons/hicolor/256x256/apps/$APP.png
/usr/share/icons/hicolor/256x256/apps/$APP_ID.png"
fi
cat > "$RPMTOP/SPECS/$APP.spec" <<EOF
Name:           $APP
Version:        $VERSION
Release:        1
Summary:        keqdroid proxy/VPN client
License:        AGPL-3.0-only AND GPL-3.0-only AND MPL-2.0
URL:            https://github.com/$GH_OWNER/$GH_REPO
BuildArch:      $ARCH_AI
AutoReqProv:    no
Requires:       libgtk-3.so.0()(64bit)
Requires:       libglib-2.0.so.0()(64bit)
Requires:       libstdc++.so.6()(64bit)
Requires:       libz.so.1()(64bit)
Requires:       libX11.so.6()(64bit)
Recommends:     polkit

%global debug_package %{nil}
%global __os_install_post %{nil}
%define _build_id_links none
%define _binary_payload w6.xzdio

%description
Xray, mihomo and sing-box client with proxy and TUN modes.
TUN mode requests root via pkexec (polkit) at connect time, so polkit and a
polkit authentication agent have to be installed for it.

%install
mkdir -p %{buildroot}/opt/$APP %{buildroot}/usr/bin
cp -a "$PAYLOAD/." %{buildroot}/opt/$APP/
ln -s /opt/$APP/$APP %{buildroot}/usr/bin/$APP
install -Dm644 "$RPM_DESKTOP" %{buildroot}/usr/share/applications/$APP.desktop
install -Dm644 "$RPM_WINDOW_DESKTOP" %{buildroot}/usr/share/applications/$APP_ID.desktop
$RPM_ICON_INSTALL

%files
%defattr(-,root,root,-)
/opt/$APP
/usr/bin/$APP
/usr/share/applications/$APP.desktop
/usr/share/applications/$APP_ID.desktop
$RPM_ICON_FILE
EOF
rpmbuild -bb --quiet \
  --define "_topdir $RPMTOP" \
  --define "_rpmdir $OUT" \
  --define "_build_name_fmt %%{NAME}-%%{VERSION}-%%{RELEASE}.%%{ARCH}.rpm" \
  "$RPMTOP/SPECS/$APP.spec"
RPM="$OUT/$APP-$VERSION-1.$ARCH_AI.rpm"
[ -f "$RPM" ] || { echo "  ERROR: rpmbuild did not produce $(basename "$RPM")"; exit 1; }
rpm -qlvp "$RPM" 2>/dev/null | assert_not_writable "$(basename "$RPM")"
echo "  -> $(basename "$RPM")"

# ============================================================================
# 4) AppImage
# ============================================================================
log "AppImage"
command -v mksquashfs >/dev/null || { apt-get update -y >/dev/null && apt-get install -y squashfs-tools >/dev/null; }

APPIMAGETOOL="$WORK/appimagetool.AppImage"
curl -sSL --retry 5 --retry-all-errors -o "$APPIMAGETOOL" \
  "https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage"
chmod +x "$APPIMAGETOOL"

APPDIR="$WORK/$APP.AppDir"
mkdir -p "$APPDIR/usr/lib/$APP"
cp -a "$PAYLOAD/." "$APPDIR/usr/lib/$APP/"
write_desktop "$APP" "$APPDIR/$APP.desktop"
if [ -n "$ICON_SRC" ]; then
  cp "$ICON_SRC" "$APPDIR/$APP.png"
else
  # appimagetool insists on an icon; drop a 1x1 placeholder.
  printf '' > "$APPDIR/$APP.png"
fi
cat > "$APPDIR/AppRun" <<EOF
#!/bin/sh
HERE="\$(dirname "\$(readlink -f "\$0")")"
exec "\$HERE/usr/lib/$APP/$APP" "\$@"
EOF
chmod +x "$APPDIR/AppRun"

APPIMAGE="$OUT/$APP-$VERSION-$ARCH_AI.AppImage"
# Pre-fetch the type2 runtime ourselves: appimagetool's built-in downloader
# does not follow GitHub's 302 redirect and fails intermittently.
RUNTIME="$WORK/runtime-$ARCH_AI"
curl -sSL --retry 5 --retry-all-errors -o "$RUNTIME" \
  "https://github.com/AppImage/type2-runtime/releases/download/continuous/runtime-$ARCH_AI"
# WSL has no FUSE -> extract-and-run; ARCH required by appimagetool.
ARCH=$ARCH_AI APPIMAGE_EXTRACT_AND_RUN=1 "$APPIMAGETOOL" \
  --no-appstream --runtime-file "$RUNTIME" "$APPDIR" "$APPIMAGE"
echo "  -> $(basename "$APPIMAGE")"

# ============================================================================
# 5) PKGBUILD + .SRCINFO (Arch / AUR), builds from the release tar.gz
# ============================================================================
# Одни и те же поля уезжают в два файла, и расходиться им нельзя: AUR не
# примет пакет, у которого .SRCINFO описывает не тот PKGBUILD.
log "PKGBUILD + .SRCINFO"
TAR_SHA="$(sha256sum "$TARBALL" | cut -d' ' -f1)"
DEPENDS=(gtk3 glibc libayatana-appindicator)
OPTDEPENDS=(
  'polkit: TUN mode (root via pkexec); an authentication agent must be running'
  'gnome-shell-extension-appindicator: tray icon on GNOME'
  'xdg-desktop-portal-gtk: file dialogs (import/export, any portal backend works)'
  'zenity: file dialogs without an xdg-desktop-portal backend'
)
SOURCE_NAME="$APP-bin-$VERSION.tar.gz"
SOURCE_URL="https://github.com/$GH_OWNER/$GH_REPO/releases/download/v$VERSION/$APP-$VERSION-linux-x64.tar.gz"

{
  echo "# Maintainer: $MAINTAINER"
  echo "pkgname=$APP-bin"
  echo "pkgver=$VERSION"
  echo "pkgrel=1"
  echo "pkgdesc=\"$PKGDESC\""
  echo "arch=('x86_64')"
  echo "url=\"https://github.com/$GH_OWNER/$GH_REPO\""
  printf "license=(%s)\n" "$(printf "'%s' " "${LICENSES[@]}" | sed 's/ $//')"
  printf "depends=(%s)\n" "$(printf "'%s' " "${DEPENDS[@]}" | sed 's/ $//')"
  echo "optdepends=("
  for d in "${OPTDEPENDS[@]}"; do echo "            '$d'"; done
  echo "           )"
  echo "provides=('$APP')"
  echo "conflicts=('$APP')"
  echo "source=(\"\$pkgname-\$pkgver.tar.gz::https://github.com/$GH_OWNER/$GH_REPO/releases/download/v\$pkgver/$APP-\$pkgver-linux-x64.tar.gz\")"
  echo "sha256sums=('$TAR_SHA')"
  cat <<EOF

package() {
  install -dm755 "\$pkgdir/opt/$APP"
  cp -a "\$srcdir/$APP/." "\$pkgdir/opt/$APP/"
  install -dm755 "\$pkgdir/usr/bin"
  ln -s "/opt/$APP/$APP" "\$pkgdir/usr/bin/$APP"
  local icon="\$srcdir/$APP/data/flutter_assets/assets/icon.png"
  install -Dm644 "\$icon" "\$pkgdir/usr/share/icons/hicolor/256x256/apps/$APP.png"
  install -Dm644 "\$icon" "\$pkgdir/usr/share/icons/hicolor/256x256/apps/$APP_ID.png"
  install -Dm644 /dev/stdin "\$pkgdir/usr/share/applications/$APP.desktop" <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=KeqDroid
Comment=keqdroid proxy/VPN client
Exec=$APP %u
MimeType=x-scheme-handler/keqdroid;x-scheme-handler/keqdis;
Icon=$APP
Categories=Network;
Terminal=false
StartupWMClass=$APP_ID
DESKTOP
  install -Dm644 /dev/stdin "\$pkgdir/usr/share/applications/$APP_ID.desktop" <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=KeqDroid
Exec=$APP %u
Icon=$APP
NoDisplay=true
DESKTOP
}
EOF
} > "$OUT/PKGBUILD"

mkdir -p "$OUT/aur"
cp "$OUT/PKGBUILD" "$OUT/aur/PKGBUILD"
{
  printf 'pkgbase = %s-bin\n' "$APP"
  printf '\tpkgdesc = %s\n' "$PKGDESC"
  printf '\tpkgver = %s\n' "$VERSION"
  printf '\tpkgrel = 1\n'
  printf '\turl = https://github.com/%s/%s\n' "$GH_OWNER" "$GH_REPO"
  printf '\tarch = x86_64\n'
  for l in "${LICENSES[@]}"; do printf '\tlicense = %s\n' "$l"; done
  for d in "${DEPENDS[@]}"; do printf '\tdepends = %s\n' "$d"; done
  for d in "${OPTDEPENDS[@]}"; do printf '\toptdepends = %s\n' "$d"; done
  printf '\tprovides = %s\n' "$APP"
  printf '\tconflicts = %s\n' "$APP"
  printf '\tsource = %s::%s\n' "$SOURCE_NAME" "$SOURCE_URL"
  printf '\tsha256sums = %s\n' "$TAR_SHA"
  printf '\n'
  printf 'pkgname = %s-bin\n' "$APP"
} > "$OUT/aur/.SRCINFO"
echo "  -> PKGBUILD, aur/PKGBUILD, aur/.SRCINFO (tar sha256 $TAR_SHA)"

# ============================================================================
# 6) SHA256SUMS
# ============================================================================
# Один файл на весь релиз вместо .sha256 рядом с каждым ассетом. Апдейтер
# читает его с 0.5.0; make_release.ps1 переписывает этот файл заново, когда в
# релиз добавятся APK и Windows-архив.
log "SHA256SUMS"
( cd "$OUT" && find . -maxdepth 1 -type f ! -name SHA256SUMS ! -name '*.sha256' -printf '%f\n' \
    | LC_ALL=C sort | xargs -d '\n' sha256sum > SHA256SUMS )
cat "$OUT/SHA256SUMS"

log "Done. Artifacts in $OUT"
ls -la "$OUT"
