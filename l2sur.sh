#!/usr/bin/env bash
# L2 Sur for Linux: installs, updates and starts the game client with its own Wine.
# https://github.com/southgames-ai/l2sur-linux - MIT License
VERSION=0.1.0

set -uo pipefail
umask 022

SELF=$(readlink -f "${BASH_SOURCE[0]:-}" 2>/dev/null)
if [ -n "${L2SUR_HOME:-}" ]; then BASE=$L2SUR_HOME
elif [ -f "${SELF%/*}/estado/l2sur" ]; then BASE=${SELF%/*} # the installed copy knows its folder
else BASE=${XDG_DATA_HOME:-$HOME/.local/share}/l2sur; fi
FILES_URL=${L2SUR_FILES_URL:-https://files.l2sur.cl/files}
# Our domain redirects to the latest GitHub release, so the source can move without breaking installed copies.
SELF_URL=${L2SUR_SELF_URL:-https://l2sur.cl/linux.sh}
JOBS=${L2SUR_JOBS:-4}

# Pinned components. Change them only together with their checksums.
WINE_VERSION=${L2SUR_WINE_VERSION:-11.22-staging}
WINE_URL=${L2SUR_WINE_URL:-https://github.com/Kron4ek/Wine-Builds/releases/download/11.22/wine-11.22-staging-amd64-wow64.tar.xz}
WINE_SHA=${L2SUR_WINE_SHA:-eafe530ccdc188ffb00ee8dae962f16b29ff0602953b73b23c9ad3394286381a}
KERNEL32_SHA=${L2SUR_KERNEL32_SHA:-9a01846e9e5c6d3f7817487f514b8a47b270f7bcc6b9fbb862048d46a6487866}
KERNEL32_PATCHED_SHA=${L2SUR_KERNEL32_PATCHED_SHA:-2b10c222a935e03ee9551c36f6f65bc83fa15635cbfb614077186e56ae00f351}
DXVK_VERSION=${L2SUR_DXVK_VERSION:-2.4.1}
DXVK_URL=${L2SUR_DXVK_URL:-https://github.com/doitsujin/dxvk/releases/download/v2.4.1/dxvk-2.4.1.tar.gz}
DXVK_SHA=${L2SUR_DXVK_SHA:-7b23db4e1386b5d9a3ec0d83daa8b06096b758639185c11a673373a5ae478d54}
TAHOMA_URL=${L2SUR_TAHOMA_URL:-https://downloads.sourceforge.net/corefonts/OldFiles/IELPKTH.CAB}
TAHOMA_CAB_SHA=${L2SUR_TAHOMA_CAB_SHA:-c1be3fb8f0042570be76ec6daa03a99142c88367c1bc810240b85827c715961a}
TAHOMA_SHA=${L2SUR_TAHOMA_SHA:-8f8c9a611820737a687ab4624d687abb17b474746cb16f6108ef215bf08eb373}
TAHOMABD_SHA=${L2SUR_TAHOMABD_SHA:-d5eff0e5e6bed9802f4c61bd1bb153bc981eb1e07c8fa2c2f5a7f723fccfd8b7}
PREFIX_REVISION=1

INSTALLED=$BASE/l2sur.sh
WINE_DIR=$BASE/wine-$WINE_VERSION
PREFIX=$BASE/prefix
CLIENT=$BASE/cliente
STATE=$BASE/estado
STAGE=$BASE/descargas
LOGS=$BASE/logs
REGISTRY=$STATE/instalado.tsv
SHORTCUT=${XDG_DATA_HOME:-$HOME/.local/share}/applications/l2sur.desktop
TAB=$'\t'
declare -A REG=()
REPAIR=0

say()  { printf '%s\n' "$*"; }
warn() { printf 'Aviso: %s\n' "$*" >&2; }
die() {
  printf '\nError: %s\n' "$*" >&2
  if [ ! -t 2 ] && [ -z "${L2SUR_NO_GUI:-}" ] && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && command -v zenity >/dev/null; then
    zenity --error --no-markup --title="L2 Sur" --text="$*" >/dev/null 2>&1
  fi
  exit 1
}

sha_is() { [ -f "$1" ] && [ "$(sha256sum < "$1" | cut -d' ' -f1)" = "$2" ]; }
md5_is() { [ -f "$1" ] && [ "$(md5sum < "$1" | cut -d' ' -f1)" = "${2,,}" ]; }
size_of() { stat -c %s "$1" 2>/dev/null || echo 0; }
human() { LC_ALL=C awk -v b="$1" 'BEGIN{ if (b>=1e9) printf "%.1f GB", b/1e9; else printf "%.1f MB", b/1e6 }'; }

# ---------------------------------------------------------------- requirements

install_hint() {
  if command -v apt-get >/dev/null; then echo "sudo apt install curl bzip2 xz-utils tar libvulkan1 mesa-vulkan-drivers libfreetype6 libfontconfig1 libx11-6 libxext6"
  elif command -v dnf >/dev/null; then echo "sudo dnf install curl bzip2 xz tar vulkan-loader mesa-vulkan-drivers freetype fontconfig libX11 libXext"
  elif command -v pacman >/dev/null; then echo "sudo pacman -S --needed curl bzip2 xz tar vulkan-icd-loader freetype2 fontconfig libx11 libxext (y el controlador Vulkan de tu placa: vulkan-radeon, vulkan-intel o nvidia-utils)"
  elif command -v zypper >/dev/null; then echo "sudo zypper install curl bzip2 xz tar libvulkan1 libvulkan_radeon libvulkan_intel libfreetype6 fontconfig libX11-6 libXext6"
  else echo "instala curl, bzip2, xz, tar, el cargador de Vulkan y el controlador Vulkan de tu placa de video"; fi
}

has_library() { # systems without an ldconfig cache (NixOS) are not checked
  local cache; cache=$(PATH=$PATH:/sbin:/usr/sbin ldconfig -p 2>/dev/null)
  [ -z "$cache" ] || grep -qF "$1 (libc6,x86-64" <<< "$cache"
}

check_machine() {
  local missing=() tool lib icd found=0 list
  [ "$(uname -m)" = x86_64 ] || die "Este juego necesita un procesador x86 de 64 bits. El tuyo es $(uname -m)."
  for tool in curl bzip2 tar xz awk sed grep flock setsid md5sum sha256sum find xargs; do
    command -v "$tool" >/dev/null || missing+=("$tool")
  done
  if [ -z "${L2SUR_SKIP_GRAPHICS:-}" ]; then
    for lib in libvulkan.so.1 libfreetype.so.6 libX11.so.6 libXext.so.6; do
      has_library "$lib" || missing+=("$lib")
    done
    for icd in /usr/share/vulkan/icd.d/*.json /etc/vulkan/icd.d/*.json /usr/local/share/vulkan/icd.d/*.json /run/opengl-driver/share/vulkan/icd.d/*.json; do
      [ -e "$icd" ] && found=1
    done
    [ -n "${VK_ICD_FILENAMES:-}${VK_DRIVER_FILES:-}" ] && found=1
    [ $found = 1 ] || missing+=("controlador Vulkan de la placa de video")
  fi
  if [ ${#missing[@]} -gt 0 ]; then
    list=$(printf '\n  - %s' "${missing[@]}")
    die "Falta instalar:$list"$'\n\n'"Ejecuta esto y vuelve a abrir el juego:"$'\n'"  $(install_hint)"
  fi
}

check_space() { # bytes needed
  local free; free=$(df -PB1 "$BASE" | awk 'NR==2{print $4}')
  [ "$free" -ge "$1" ] || die "Falta espacio en disco: se necesitan $(human "$1") libres y hay $(human "$free") en $BASE. Para usar otro disco, define L2SUR_HOME con otra carpeta."
}

# ---------------------------------------------------------------- components

fetch_verified() { # url sha256 destination
  local url=$1 sha=$2 dest=$3 try rc progress=(-sS)
  sha_is "$dest" "$sha" && return 0
  [ -t 2 ] && progress=(--progress-bar)
  for try in 1 2; do
    curl -fL "${progress[@]}" --connect-timeout 15 --speed-limit 1024 --speed-time 60 --retry 2 -C - -o "$dest.part" "$url"; rc=$?
    if sha_is "$dest.part" "$sha"; then mv -f "$dest.part" "$dest"; return 0; fi
    # A finished or refused download with the wrong content can never be resumed.
    case $rc in 0|22|33|36) rm -f "$dest.part" ;; esac
  done
  return 1
}

# The client's protection misreads `movq m64,xmm` at the start of kernel32 functions
# and the game crashes at login. `nop; movlps` stores the same 8 bytes.
patch_kernel32() {
  sha_is "$1" "$KERNEL32_PATCHED_SHA" && return 0
  sha_is "$1" "$KERNEL32_SHA" || return 1
  LC_ALL=C sed 's/\x66\x0f\xd6/\x90\x0f\x13/g' "$1" > "$1.new" || return 1
  sha_is "$1.new" "$KERNEL32_PATCHED_SHA" || { rm -f "$1.new"; return 1; }
  mv -f "$1.new" "$1"
}

install_wine() {
  [ -f "$WINE_DIR/.listo" ] && return 0
  local pkg=$STAGE/wine.tar.xz tmp=$BASE/tmp/wine
  check_space 2500000000
  say "Descargando Wine $WINE_VERSION (unos 100 MB)..."
  fetch_verified "$WINE_URL" "$WINE_SHA" "$pkg" || die "No se pudo descargar Wine. Revisa tu conexión y vuelve a intentarlo."
  rm -rf "$tmp"; mkdir -p "$tmp"
  tar -xJf "$pkg" -C "$tmp" --strip-components=1 || die "No se pudo descomprimir Wine."
  patch_kernel32 "$tmp/lib/wine/i386-windows/kernel32.dll" || die "El Wine descargado no es el esperado. Avísanos para corregirlo."
  touch "$tmp/.listo"
  rm -rf "$WINE_DIR"; mv "$tmp" "$WINE_DIR" || die "No se pudo instalar Wine en $WINE_DIR."
  rm -f "$pkg"
}

setup_environment() {
  unset WINEARCH WINELOADER WINESERVER WINEDLLPATH
  export WINEPREFIX=$PREFIX WINEDEBUG=${L2SUR_WINEDEBUG:--all} PATH=$WINE_DIR/bin:$PATH
  export WINEDLLOVERRIDES="mscoree,mshtml=;winemenubuilder.exe=d;d3d9=n;d3dx9_40=n;d3dcompiler_47=n;d3dcompiler_43=n"
  export DXVK_LOG_PATH=$LOGS
}

prepare_prefix() {
  local stamp="$WINE_VERSION/$DXVK_VERSION/$PREFIX_REVISION" pkg=$STAGE/dxvk.tar.gz tmp=$BASE/tmp/dxvk win=$PREFIX/drive_c/windows link old
  if [ "$(cat "$STATE/prefix" 2>/dev/null)" != "$stamp" ]; then
    say "Preparando Wine (puede tardar un minuto)..."
    fetch_verified "$DXVK_URL" "$DXVK_SHA" "$pkg" || die "No se pudo descargar DXVK. Revisa tu conexión y vuelve a intentarlo."
    wineboot -u > "$LOGS/prefix.log" 2>&1 9>&-
    wineserver -w 9>&-
    [ -f "$win/syswow64/kernel32.dll" ] || die "Wine no pudo preparar su carpeta. Detalles en $LOGS/prefix.log"
    # Keep the game out of the player's own folders.
    while IFS= read -r -d '' link; do rm -f "$link"; mkdir -p "$link"; done < <(find "$PREFIX/drive_c/users" -type l -print0)
    rm -rf "$tmp"; mkdir -p "$tmp"
    tar -xzf "$pkg" -C "$tmp" --strip-components=1 || die "No se pudo descomprimir DXVK."
    { cp -f "$tmp/x32/d3d9.dll" "$win/syswow64/d3d9.dll" && cp -f "$tmp/x64/d3d9.dll" "$win/system32/d3d9.dll"; } || die "No se pudo instalar DXVK."
    rm -rf "$tmp" "$pkg"
    # The client opens C:\windows\Fonts\*.ttf directly and a new prefix has none.
    { mkdir -p "$win/Fonts" && cp -f "$WINE_DIR"/share/wine/fonts/*.ttf "$win/Fonts/"; } || die "No se pudieron instalar las fuentes."
    rm -f "$STATE/tahoma"
    printf '%s\n' "$stamp" > "$STATE/prefix"
    for old in "$BASE"/wine-*; do [ "$old" = "$WINE_DIR" ] || rm -rf "$old"; done
  fi
  [ -f "$STATE/tahoma" ] || install_tahoma || warn "no se pudo instalar la fuente Tahoma; se usará la de Wine y se reintentará la próxima vez."
}

install_tahoma() {
  local tmp=$BASE/tmp/tahoma fonts=$PREFIX/drive_c/windows/Fonts
  rm -rf "$tmp"; mkdir -p "$tmp/out"
  fetch_verified "$TAHOMA_URL" "$TAHOMA_CAB_SHA" "$tmp/IELPKTH.CAB" 2>/dev/null || return 1
  (cd "$tmp" && timeout 60 wine extrac32 /Y /E /L out IELPKTH.CAB) >/dev/null 2>&1 9>&-
  wineserver -w 9>&-
  { sha_is "$tmp/out/tahoma.ttf" "$TAHOMA_SHA" && sha_is "$tmp/out/tahomabd.ttf" "$TAHOMABD_SHA"; } || return 1
  mv -f "$tmp/out/tahoma.ttf" "$tmp/out/tahomabd.ttf" "$fonts/" || return 1
  rm -rf "$tmp"; touch "$STATE/tahoma"
}

# ---------------------------------------------------------------- client files

# Files the game or the player changes: installed once, replaced only by --reparar.
is_once() {
  case "${1,,}" in system/user.ini|system/voice.ini|system/l2compiledshader.bin) return 0 ;; esac
  return 1
}

# files.xml -> "HASH<tab>compressed size<tab>path". Refuses the whole list if anything looks wrong.
parse_manifest() {
  local xml=$1 out=$2
  grep -q '</data>' "$xml" || return 1
  sed -nE 's/^.*<critical path="([^"]+)" hash="([0-9A-Fa-f]{32})" size="([0-9]+)".*$/\2\t\3\t\1/p' "$xml" | tr '\\' '/' > "$out"
  [ "$(grep -c '<critical' "$xml")" = "$(grep -c '' "$out")" ] || return 1
  LC_ALL=C awk -F'\t' '
    $3 ~ /[^A-Za-z0-9 _.()+,=@\/-]/ || $3 ~ /^\// || $3 ~ /\/\// || $3 ~ /\/$/ || $3 ~ /(^|\/)\.\.?(\/|$)/ { bad=1 }
    tolower($3) == "system/l2.exe" { exe=1 }
    END { exit (bad || !exe) }' "$out"
}

load_registry() {
  local hash path
  REG=()
  [ -f "$REGISTRY" ] || return 0
  while IFS=$TAB read -r hash path; do [ -n "$path" ] && REG[$path]=$hash; done < "$REGISTRY"
  return 0
}

is_installed() { [ -f "$STATE/files.xml" ] && [ -f "$CLIENT/system/L2.exe" ]; }

# Runs in its own process, one file per call. Only verified files get their final name.
worker() {
  local hash size path staged part try rc query=
  IFS=$TAB read -r hash size path <<< "$1"
  staged=$STAGE/$hash; part=$staged.bz2.part
  [ -f "$staged" ] && exit 0
  for try in 1 2 3; do
    [ "$(size_of "$part")" -gt "$size" ] && rm -f "$part"
    if [ "$(size_of "$part")" != "$size" ]; then
      curl -gfsS --connect-timeout 15 --speed-limit 1024 --speed-time 30 -C - -o "$part" "$FILES_URL/${path// /%20}.bz2$query" 2>> "$LOGS/descargas.log"; rc=$?
      if [ $rc != 0 ]; then
        case $rc in 22|33|36) rm -f "$part" ;; esac
        sleep "$try"; continue
      fi
    fi
    if [ "$(size_of "$part")" = "$size" ] && bzip2 -dc < "$part" > "$staged.tmp" 2>> "$LOGS/descargas.log" && md5_is "$staged.tmp" "$hash"; then
      mv -f "$staged.tmp" "$staged" && rm -f "$part" && exit 0
    fi
    rm -f "$part" "$staged.tmp"
    query="?v=$hash" # skip a stale copy in the CDN
  done
  printf '%s\n' "$path" >> "$STAGE/fallidos"
  exit 255 # makes xargs stop; the next start resumes
}

progress() { # pending list, total bytes
  find "$STAGE" -maxdepth 1 -type f -printf '%f\t%s\n' 2>/dev/null | LC_ALL=C awk -F'\t' -v total="$2" '
    NR==FNR { size[$1]=$2; next }
    $1 in size { done+=size[$1]; next }
    { h=$1; if (sub(/\.bz2\.part$/, "", h) && h in size) done+=$2 }
    END { if (total<1) total=1; if (done>total) done=total; printf "%d%%  %.2f de %.2f GB", 100*done/total, done/1e9, total/1e9 }' "$1" -
}

download_all() { # pending list
  local list=$STATE/descargar.tsv total pid rc last= now
  awk -F'\t' '!seen[$1]++' "$1" > "$list"
  total=$(awk -F'\t' '{t+=$2} END{printf "%.0f", t}' "$list")
  rm -f "$STAGE/fallidos"; : > "$LOGS/descargas.log"
  say "Descargando $(grep -c '' "$list") archivos del juego ($(human "$total")). Puedes cerrar y seguir después."
  export L2SUR_HOME=$BASE L2SUR_FILES_URL=$FILES_URL
  setsid xargs -d '\n' -n 1 -P "$JOBS" "$BASH" "$SELF" __worker < "$list" 2>/dev/null &
  pid=$!
  # shellcheck disable=SC2064
  trap "kill -- -$pid 2>/dev/null; echo; echo 'Descarga detenida. La próxima vez sigue desde aquí.'; exit 130" INT TERM HUP
  while kill -0 "$pid" 2>/dev/null; do
    now=$(progress "$list" "$total")
    if [ -t 1 ]; then printf '\r  %s   ' "$now"; elif [ "${now%%%*}" != "$last" ]; then last=${now%%%*}; say "  $now"; fi
    sleep 1
  done
  wait "$pid"; rc=$?
  trap - INT TERM HUP
  [ -t 1 ] && printf '\r  %s   \n' "$(progress "$list" "$total")"
  [ $rc = 0 ]
}

# Puts an already downloaded and verified update in place. Safe to repeat after a power cut.
finish_apply() {
  local plan=$STATE/aplicar.tsv hash size path target
  [ -f "$plan" ] || return 0
  [ -f "$STATE/nuevo.tsv" ] && [ -f "$STATE/nuevo.xml" ] || return 1
  load_registry
  local -A uses=() wanted=()
  while IFS=$TAB read -r hash size path; do uses[$hash]=$(( ${uses[$hash]:-0} + 1 )); done < "$plan"
  while IFS=$TAB read -r hash size path; do
    target=$CLIENT/$path
    if [ -f "$STAGE/$hash" ]; then
      [ -d "${target%/*}" ] || mkdir -p "${target%/*}" || return 1
      if [ "${path,,}" = system/user.ini ] && [ -f "$target" ]; then cp -f "$target" "$target.bak"; fi
      if [ "${uses[$hash]}" -gt 1 ]; then
        { cp -f "$STAGE/$hash" "$target.l2sur-new" && mv -f "$target.l2sur-new" "$target"; } || return 1
      else
        mv -f "$STAGE/$hash" "$target" || return 1
      fi
    else
      md5_is "$target" "$hash" || return 1
    fi
    REG[$path]=$hash
    printf '%s\t%s\n' "$hash" "$path" >> "$REGISTRY"
  done < "$plan"
  while IFS=$TAB read -r hash size path; do wanted[$path]=1; done < "$STATE/nuevo.tsv"
  for path in "${!REG[@]}"; do
    if [ -n "${wanted[$path]:-}" ]; then printf '%s\t%s\n' "${REG[$path]}" "$path"; else rm -f -- "$CLIENT/$path"; fi
  done > "$REGISTRY.new"
  { mv -f "$REGISTRY.new" "$REGISTRY" && cp -f "$STATE/nuevo.xml" "$STATE/files.xml.new" && mv -f "$STATE/files.xml.new" "$STATE/files.xml"; } || return 1
  cp -f "$STATE/nuevo.etag" "$STATE/etag"
  rm -f "$plan" "$STATE"/nuevo.* "$STATE/pendiente.tsv" "$STATE/descargar.tsv"
  find "$STAGE" -maxdepth 1 -type f -delete
}

# Rebuilds the registry from what is really on disk.
verify_disk() {
  local hash size path; local -A wanted=()
  say "Revisando todos los archivos del juego (puede tardar varios minutos)..."
  mkdir -p "$CLIENT"; load_registry
  while IFS=$TAB read -r hash size path; do
    wanted[$path]=1
    [ -f "$CLIENT/$path" ] && printf '%s\0' "$path"
  done < "$STATE/nuevo.tsv" > "$STATE/revisar.lst"
  (cd "$CLIENT" && xargs -0 -r -n 32 -P 4 md5sum -- < "$STATE/revisar.lst") |
    sed -nE 's/^([0-9a-f]{32})  (.+)$/\U\1\E\t\2/p' > "$REGISTRY.new"
  # Files that left the list stay registered, so they are still removed.
  for path in "${!REG[@]}"; do [ -n "${wanted[$path]:-}" ] || printf '%s\t%s\n' "${REG[$path]}" "$path"; done >> "$REGISTRY.new"
  mv -f "$REGISTRY.new" "$REGISTRY"; rm -f "$STATE/revisar.lst"
}

# Returns 0 when the client can be started.
update_client() {
  local code headers=$STATE/nuevo.cabeceras etag=() hash size path need orphans=0
  finish_apply || { rm -f "$STATE/aplicar.tsv"; warn "la actualización anterior quedó a medias; se revisan todos los archivos."; REPAIR=1; }
  is_installed && [ $REPAIR = 0 ] && [ -s "$STATE/etag" ] && etag=(-H "If-None-Match: $(cat "$STATE/etag")")
  code=$(curl -sS --connect-timeout 10 --max-time 60 "${etag[@]}" -D "$headers" -o "$STATE/nuevo.xml" -w '%{http_code}' "$FILES_URL/files.xml" 2>> "$LOGS/descargas.log") || code=0
  case $code in
    304) cp -f "$STATE/files.xml" "$STATE/nuevo.xml"; cp -f "$STATE/etag" "$STATE/nuevo.etag" ;;
    200) tr -d '\r' < "$headers" | sed -nE 's/^[Ee][Tt][Aa][Gg]: *//p' | tail -n 1 > "$STATE/nuevo.etag" ;;
    *)   code=0 ;;
  esac
  rm -f "$headers"
  if [ "$code" = 0 ] || ! parse_manifest "$STATE/nuevo.xml" "$STATE/nuevo.tsv"; then
    rm -f "$STATE"/nuevo.*
    if is_installed && [ $REPAIR = 0 ]; then warn "no se pudo consultar las actualizaciones; se abre la versión instalada."; return 0; fi
    die "No se pudo consultar la lista de archivos del juego. Revisa tu conexión y vuelve a intentarlo."
  fi

  [ $REPAIR = 1 ] && verify_disk
  load_registry
  local -A wanted=()
  while IFS=$TAB read -r hash size path; do
    wanted[$path]=1
    if [ -f "$CLIENT/$path" ]; then
      [ "${REG[$path]:-}" = "$hash" ] && continue
      [ $REPAIR = 0 ] && is_once "$path" && continue
    fi
    printf '%s\t%s\t%s\n' "$hash" "$size" "$path"
  done < "$STATE/nuevo.tsv" > "$STATE/pendiente.tsv"
  for path in "${!REG[@]}"; do [ -n "${wanted[$path]:-}" ] || orphans=$((orphans + 1)); done
  if [ $orphans -gt 50 ] && [ $((orphans * 2)) -gt ${#REG[@]} ]; then
    rm -f "$STATE"/nuevo.*
    warn "la lista de archivos del servidor parece incompleta; se abre la versión instalada."; return 0
  fi

  if [ -s "$STATE/pendiente.tsv" ]; then
    # Decompressed files take about twice their download size.
    need=$(awk -F'\t' '{t+=$2} END{printf "%.0f", t*2+500000000}' "$STATE/pendiente.tsv")
    need=$(( need - $(du -sB1 "$STAGE" | cut -f1) )); [ $need -gt 0 ] && check_space "$need"
    download_all "$STATE/pendiente.tsv" || return 1
  fi
  { cp -f "$STATE/pendiente.tsv" "$STATE/aplicar.new" && mv -f "$STATE/aplicar.new" "$STATE/aplicar.tsv"; } || return 1
  finish_apply || die "No se pudieron copiar los archivos del juego en $CLIENT."
}

write_options() {
  local ini=$CLIENT/system/Option.ini
  [ -f "$ini" ] && return 0
  printf '%s\r\n' '[Video]' 'GamePlayViewportX=1280' 'GamePlayViewportY=800' 'StartupFullScreen=False' \
    'UseBorderlessWindow=False' 'PostProc=3' 'GPUAnimation=True' > "$ini"
}

# ---------------------------------------------------------------- the script itself

script_version() { sed -nE 's/^VERSION=([0-9.]+)$/\1/p' "$1" 2>/dev/null | head -n 1; }
newer() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$1" ]; }

# Keeps one copy in the game folder: the shortcut opens it and it is the one that updates itself.
adopt_script() {
  local own; own=$(script_version "$INSTALLED")
  if [ "$SELF" != "$INSTALLED" ] && { [ -z "$own" ] || newer "$VERSION" "$own"; }; then
    { cp -f "$SELF" "$INSTALLED.new" && chmod 755 "$INSTALLED.new" && mv -f "$INSTALLED.new" "$INSTALLED"; } || die "No se pudo escribir en $BASE."
  fi
}

update_script() {
  local new=$STAGE/l2sur.sh.new version
  [ -n "${L2SUR_UPDATED:-}${L2SUR_NO_SELF_UPDATE:-}" ] && return 0
  curl -fsSL --connect-timeout 10 --max-time 30 -o "$new" "$SELF_URL" 2>/dev/null || { rm -f "$new"; return 0; }
  version=$(script_version "$new")
  if [ -n "$version" ] && newer "$version" "$VERSION" && [ "$(head -c 19 "$new")" = '#!/usr/bin/env bash' ] && bash -n "$new" 2>/dev/null; then
    say "Actualizando este programa a la versión $version..."
    chmod 755 "$new" && mv -f "$new" "$INSTALLED" && L2SUR_HOME=$BASE L2SUR_UPDATED=1 exec "$BASH" "$INSTALLED" "$@"
  fi
  rm -f "$new"
}

write_shortcut() {
  [ -f "$SHORTCUT" ] && return 0
  mkdir -p "${SHORTCUT%/*}" && cat > "$SHORTCUT" <<EOF
[Desktop Entry]
Type=Application
Name=L2 Sur
Comment=Lineage II - servidor L2 Sur
Exec="$INSTALLED"
Icon=applications-games
Terminal=true
Categories=Game;
EOF
}

diagnose() {
  local out=$LOGS/diagnostico.txt f
  [ -f "$STATE/l2sur" ] || die "No hay una instalación de L2 Sur en $BASE."
  mkdir -p "$LOGS"
  {
    echo "l2sur.sh $VERSION / Wine $WINE_VERSION / DXVK $DXVK_VERSION"
    (. /etc/os-release; echo "Sistema: ${PRETTY_NAME:-desconocido} / $(uname -r) / ${XDG_SESSION_TYPE:-?} / ${XDG_CURRENT_DESKTOP:-?}")
    command -v lspci >/dev/null && lspci | grep -iE 'vga|3d|display'
    df -h "$BASE" | tail -n 1
    echo "Archivos instalados: $(grep -c '' "$REGISTRY")"
    find "$CLIENT/system" -maxdepth 1 -name '*.dmp' -printf 'Caída: %f\n'
    for f in "$LOGS"/*.log; do [ -f "$f" ] && { echo "== ${f##*/}"; tail -n 60 "$f"; }; done
  } 2>/dev/null | sed "s|$HOME|~|g" > "$out"
  say "Diagnóstico guardado en: $out"
}

uninstall() {
  local answer
  say "Se va a borrar el juego completo, con su configuración: $BASE"
  read -r -p "Escribe SI para confirmar: " answer || answer=
  [ "${answer^^}" = SI ] || { say "No se borró nada."; exit 0; }
  rm -rf -- "$BASE"/wine-* "$PREFIX" "$CLIENT" "$STAGE" "$LOGS" "$BASE/tmp" "$STATE" "$INSTALLED"
  rm -f -- "$SHORTCUT"; rmdir "$BASE" 2>/dev/null
  say "L2 Sur fue desinstalado."
}

launch() {
  local start=$SECONDS rc
  say "Abriendo L2 Sur..."
  cd "$CLIENT/system" || die "No se encuentra el juego en $CLIENT."
  wine L2.exe > "$LOGS/wine.log" 2>&1; rc=$?
  if [ $rc != 0 ] && [ $((SECONDS - start)) -lt 30 ]; then
    die "El juego se cerró al abrir (código $rc). Ejecuta \"$INSTALLED\" --log y envíanos el archivo que genera."
  fi
}

usage() {
  cat <<EOF
L2 Sur para Linux $VERSION

Uso: l2sur.sh [opción]
  (sin opción)       instala o actualiza el juego, y lo abre
  --sin-actualizar   abre el juego sin buscar actualizaciones
  --reparar          revisa todos los archivos, repone los dañados y restablece la configuración
  --log              guarda un diagnóstico para pedir ayuda
  --desinstalar      borra el juego y todo lo que instaló este programa
  --version, --ayuda

Carpeta del juego: $BASE  (se cambia con la variable L2SUR_HOME)
EOF
}

main() {
  local action=play
  [ -f "$SELF" ] || die "Descarga el archivo l2sur.sh y ejecútalo; no funciona desde una tubería."
  case ${1:-} in
    __worker) worker "$2" ;;
    '') ;;
    --sin-actualizar) action=offline ;;
    --reparar) REPAIR=1 ;;
    --log) diagnose; exit 0 ;;
    --desinstalar) action=uninstall ;;
    --version) say "$VERSION"; exit 0 ;;
    --ayuda|--help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
  [ "$(id -u)" != 0 ] || [ -n "${L2SUR_ALLOW_ROOT:-}" ] || die "No ejecutes este programa con sudo ni como root."
  case $BASE in /*) ;; *) die "L2SUR_HOME debe ser una ruta completa, que empiece con /." ;; esac
  if [ $action = play ]; then
    check_machine
    if [ ! -f "$STATE/l2sur" ] && [ -d "$BASE" ] && [ -n "$(ls -A "$BASE")" ]; then die "La carpeta $BASE ya tiene otras cosas. Elige una vacía con L2SUR_HOME."; fi
    { mkdir -p "$STATE" "$STAGE" "$LOGS" "$BASE/tmp" && touch "$STATE/l2sur"; } || die "No se pudo escribir en $BASE."
    ln -sfn . "$BASE/tmp/enlace" 2>/dev/null || die "El disco de $BASE no admite enlaces (¿NTFS o exFAT?). Usa una carpeta en un disco de Linux con L2SUR_HOME."
    rm -f "$BASE/tmp/enlace"
  else
    [ -f "$STATE/l2sur" ] || die "No hay una instalación de L2 Sur en $BASE."
  fi

  # Exclusive while installing, shared while playing. Wine inherits it, so it lasts as long as the game.
  exec 9> "$STATE/candado"
  if ! flock -n -x 9; then
    flock -n -s 9 || die "Ya hay otra ventana instalando o actualizando el juego. Espera a que termine."
    if [ $action = uninstall ] || [ $REPAIR = 1 ] || ! is_installed; then die "Cierra el juego antes de continuar."; fi
    say "El juego ya está abierto: se abre otra ventana sin buscar actualizaciones."
    setup_environment; launch; exit 0
  fi
  if [ $action = uninstall ]; then uninstall; exit 0; fi
  if [ $action = play ]; then
    adopt_script
    update_script "$@"
    install_wine; setup_environment; prepare_prefix
    update_client || die "La descarga no terminó ($(tail -n 1 "$STAGE/fallidos" 2>/dev/null || echo "se interrumpió")). Vuelve a abrir el juego para seguir desde donde quedó."
    write_options; write_shortcut
  else
    { is_installed && [ -f "$WINE_DIR/.listo" ] && [ -f "$STATE/prefix" ]; } || die "El juego todavía no está instalado."
    finish_apply || die "Hay una actualización a medias. Abre el juego sin --sin-actualizar."
    setup_environment
  fi
  flock -s 9
  launch
}

main "$@"
exit 0
