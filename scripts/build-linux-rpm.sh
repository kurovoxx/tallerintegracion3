#!/usr/bin/env bash
# Empaqueta Sigma Academy (Flutter Linux) como .rpm.
#
# Uso:
#   ./scripts/build-linux-rpm.sh                     # compila y empaqueta
#   SKIP_BUILD=1 ./scripts/build-linux-rpm.sh        # reutiliza el bundle ya compilado
#   VERSION=1.0.1-2 ./scripts/build-linux-rpm.sh     # fuerza la versión RPM
#
# Requisitos: Flutter con soporte Linux y rpmbuild.
#   Ubuntu/Debian: sudo apt install rpm
#   Fedora:        sudo dnf install rpm-build
#
# Salida: dist/sigma-academy-<version>-<arch>.rpm
set -euo pipefail
umask 022

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FRONT_DIR="$ROOT_DIR/front"

PKG_NAME="sigma-academy"
DISPLAY_NAME="Sigma Academy"
BINARY_NAME="taller_integracion_front" # nombre técnico que genera Flutter/CMake
APP_ID="cl.uct.taller_integracion_front"
ICON_SOURCE="$FRONT_DIR/linux/icons/sigma-academy.png"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/dist}"

# Arquitectura del paquete. Flutter usa x64/arm64 como carpeta de build.
case "$(uname -m)" in
  x86_64 | amd64)
    RPM_ARCH="x86_64"
    FLUTTER_ARCH="x64"
    ;;
  aarch64 | arm64)
    RPM_ARCH="aarch64"
    FLUTTER_ARCH="arm64"
    ;;
  *)
    echo "error: arquitectura no soportada: $(uname -m)" >&2
    exit 1
    ;;
esac

command -v flutter >/dev/null 2>&1 || {
  echo "error: no se encontró 'flutter' en PATH" >&2
  exit 1
}
command -v rpmbuild >/dev/null 2>&1 || {
  echo "error: no se encontró 'rpmbuild'. Ubuntu/Debian: sudo apt install rpm. Fedora: sudo dnf install rpm-build" >&2
  exit 1
}
[ -f "$ICON_SOURCE" ] || {
  echo "error: falta el ícono $ICON_SOURCE" >&2
  exit 1
}

# Versión: pubspec.yaml (Flutter la muestra como 1.0.0+1). Se puede sobreescribir.
# En RPM, Version: no puede contener guiones; solo números y puntos.
# El número de build (después de '+') va al campo Release:.
RAW_VERSION="${VERSION:-$(sed -n 's/^version:[[:space:]]*//p' "$FRONT_DIR/pubspec.yaml" | head -n 1)}"
RAW_VERSION="${RAW_VERSION%$'\r'}"
if [ -z "$RAW_VERSION" ]; then
  echo "error: no se pudo leer 'version:' de front/pubspec.yaml" >&2
  exit 1
fi

# Separar versión principal (major.minor.patch) y número de build.
# Ej: "1.0.0+1" -> VERSION_RPM="1.0.0", BUILD_NUM="1"
# Ej: "1.0.0"     -> VERSION_RPM="1.0.0", BUILD_NUM="1"
VERSION_RPM="${RAW_VERSION%%+*}"
BUILD_NUM="${RAW_VERSION#*+}"
if [ "$BUILD_NUM" = "$RAW_VERSION" ]; then
  BUILD_NUM="1"
fi
if [[ ! "$VERSION_RPM" =~ ^[0-9][0-9.]*$ ]]; then
  echo "error: versión inválida para RPM: $VERSION_RPM" >&2
  exit 1
fi
RELEASE_RPM="${BUILD_NUM}%{?dist}"

# Maintainer válido para el archivo .spec. En CI se puede pasar MAINTAINER=...
CONTACT_EMAIL="$(git -C "$ROOT_DIR" config user.email 2>/dev/null || true)"
CONTACT_EMAIL="${CONTACT_EMAIL:-sigma-academy@example.com}"
MAINTAINER="${MAINTAINER:-$DISPLAY_NAME <$CONTACT_EMAIL>}"

BUNDLE_DIR="$FRONT_DIR/build/linux/$FLUTTER_ARCH/release/bundle"
RPMBUILD_DIR="$ROOT_DIR/dist/rpmbuild"
SPECS_DIR="$RPMBUILD_DIR/SPECS"
SOURCES_DIR="$RPMBUILD_DIR/SOURCES"
BUILD_DIR="$RPMBUILD_DIR/BUILD"
RPMS_DIR="$RPMBUILD_DIR/RPMS/$RPM_ARCH"
SRPMS_DIR="$RPMBUILD_DIR/SRPMS"
STAGE_DIR="$ROOT_DIR/dist/rpmbuild/stage"
OUT_FILE="$RPMS_DIR/${PKG_NAME}-${VERSION_RPM}-${BUILD_NUM}.${RPM_ARCH}.rpm"

if [ "${SKIP_BUILD:-0}" != "1" ]; then
  echo ">> Compilando Flutter Linux (release, $FLUTTER_ARCH)"
  (cd "$FRONT_DIR" && flutter build linux --release)
fi

[ -x "$BUNDLE_DIR/$BINARY_NAME" ] || {
  echo "error: no existe $BUNDLE_DIR/$BINARY_NAME" >&2
  echo "       compilá primero con: cd front && flutter build linux --release" >&2
  exit 1
}

# glibc mínima real del bundle.
GLIBC_MIN=""
if command -v objdump >/dev/null 2>&1; then
  GLIBC_MIN="$(
    for f in "$BUNDLE_DIR/$BINARY_NAME" "$BUNDLE_DIR"/lib/*.so; do
      [ -f "$f" ] && objdump -T "$f" 2>/dev/null || true
    done | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/^GLIBC_//' | sort -Vu | tail -n 1 || true
  )"
fi

echo ">> Armando árbol del paquete $PKG_NAME $VERSION_RPM ($RPM_ARCH)"
rm -rf "$STAGE_DIR" "$RPMBUILD_DIR"
mkdir -p \
  "$SPECS_DIR" \
  "$SOURCES_DIR" \
  "$BUILD_DIR" \
  "$RPMS_DIR" \
  "$SRPMS_DIR" \
  "$STAGE_DIR/opt/$PKG_NAME" \
  "$STAGE_DIR/usr/bin" \
  "$STAGE_DIR/usr/share/applications" \
  "$STAGE_DIR/usr/share/icons/hicolor/512x512/apps"

# Bundle completo de Flutter: ejecutable + lib/ (plugins/engine) + data/ (assets).
cp -a "$BUNDLE_DIR/." "$STAGE_DIR/opt/$PKG_NAME/"

# Acceso desde el menú/PATH sin duplicar el binario.
ln -s "/opt/$PKG_NAME/$BINARY_NAME" "$STAGE_DIR/usr/bin/$PKG_NAME"

cp "$ICON_SOURCE" "$STAGE_DIR/usr/share/icons/hicolor/512x512/apps/$PKG_NAME.png"

cat >"$STAGE_DIR/usr/share/applications/$APP_ID.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=$DISPLAY_NAME
Comment=Aplicación de escritorio para gestión académica y colaboración
Exec=/usr/bin/$PKG_NAME %U
Icon=$PKG_NAME
Terminal=false
Categories=Education;
StartupNotify=true
StartupWMClass=$APP_ID
EOF

# Tarball de sources para rpmbuild con estructura correcta (directorio de nivel superior).
PKG_TAR_DIR="$SOURCES_DIR/${PKG_NAME}-${VERSION_RPM}"
rm -rf "$PKG_TAR_DIR"
mkdir -p "$PKG_TAR_DIR"
cp -a "$STAGE_DIR/opt" "$PKG_TAR_DIR/"
cp -a "$STAGE_DIR/usr" "$PKG_TAR_DIR/"
tar -czf "$SOURCES_DIR/${PKG_NAME}-${VERSION_RPM}.tar.gz" -C "$SOURCES_DIR" "${PKG_NAME}-${VERSION_RPM}"

cat >"$SPECS_DIR/${PKG_NAME}.spec" <<'EOF'
%define __os_install_post %{nil}
%define _unpackaged_files_terminate_build 0

Name:           sigma-academy
Version:        __VERSION__
Release:        __RELEASE__
Summary:        __DISPLAY_NAME__
License:        MIT
URL:            https://github.com/kurovoxx/tallerintegracion3
Source0:        sigma-academy-%{version}.tar.gz
BuildArch:      __RPM_ARCH__
Vendor:         __MAINTAINER__
Packager:       __MAINTAINER__

%description
__DISPLAY_NAME__
Aplicación de escritorio para gestión académica y colaboración.

%prep
%setup -q

%build
# No hay compilación: el bundle de Flutter ya viene precompilado.

%install
mkdir -p %{buildroot}/opt/%{name}
mkdir -p %{buildroot}/usr/bin
mkdir -p %{buildroot}/usr/share/applications
mkdir -p %{buildroot}/usr/share/icons/hicolor/512x512/apps
cp -a opt/%{name} %{buildroot}/opt/
ln -s /opt/%{name}/__BINARY_NAME__ %{buildroot}/usr/bin/%{name}
cp usr/share/icons/hicolor/512x512/apps/%{name}.png %{buildroot}/usr/share/icons/hicolor/512x512/apps/
cp usr/share/applications/__APP_ID__.desktop %{buildroot}/usr/share/applications/

%files
%defattr(-,root,root,-)
/opt/%{name}
/usr/bin/%{name}
/usr/share/applications/__APP_ID__.desktop
/usr/share/icons/hicolor/512x512/apps/%{name}.png

%changelog
* __CHANGELOG_DATE__ __MAINTAINER__ - __VERSION__-__RELEASE__
- Paquete inicial de __DISPLAY_NAME__ para Linux (RPM)
EOF

# Sustituir placeholders en el .spec.
sed -i \
  -e "s/__VERSION__/${VERSION_RPM}/g" \
  -e "s/__RELEASE__/${RELEASE_RPM}/g" \
  -e "s/__DISPLAY_NAME__/${DISPLAY_NAME}/g" \
  -e "s/__RPM_ARCH__/${RPM_ARCH}/g" \
  -e "s/__MAINTAINER__/${MAINTAINER}/g" \
  -e "s/__APP_ID__/${APP_ID}/g" \
  -e "s/__BINARY_NAME__/${BINARY_NAME}/g" \
  -e "s|__CHANGELOG_DATE__|$(date '+%a %b %d %Y')|g" \
  "$SPECS_DIR/${PKG_NAME}.spec"

# Definir _topdir para que rpmbuild use nuestro árbol local.
echo "%_topdir $RPMBUILD_DIR" >"$HOME/.rpmmacros"

echo ">> Construyendo RPM con rpmbuild"
rpmbuild -bb "$SPECS_DIR/${PKG_NAME}.spec"

mkdir -p "$OUT_DIR"

# Verificar que el RPM se generó en el árbol de rpmbuild.
if [ ! -f "$OUT_FILE" ]; then
  echo "error: rpmbuild no generó $OUT_FILE" >&2
  echo "       archivos en RPMS:" >&2
  find "$RPMS_DIR" -type f 2>/dev/null || true
  exit 1
fi

# Copiar el RPM al directorio de salida.
cp -f "$OUT_FILE" "$OUT_DIR/"

# Verificar que la copia tuvo éxito.
if [ ! -f "$OUT_DIR/${PKG_NAME}-${VERSION_RPM}-${BUILD_NUM}.${RPM_ARCH}.rpm" ]; then
  echo "error: no se pudo copiar el RPM a $OUT_DIR/" >&2
  exit 1
fi

echo "OK: $OUT_DIR/${PKG_NAME}-${VERSION_RPM}-${BUILD_NUM}.${RPM_ARCH}.rpm"
echo "    $(du -h "$OUT_DIR/${PKG_NAME}-${VERSION_RPM}-${BUILD_NUM}.${RPM_ARCH}.rpm" | cut -f1)"
