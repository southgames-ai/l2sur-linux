#!/usr/bin/env bash
# Functional tests for l2sur.sh: local file server, fake Wine, nothing outside a temporary folder.
# usage: tests/run.sh [name filter]
set -uo pipefail
REPO=$(dirname "$(dirname "$(readlink -f "$0")")")
ROOT=$(mktemp -d); PASS=0; FAIL=0; SERVER=
trap '[ -n "$SERVER" ] && kill "$SERVER" 2>/dev/null; rm -rf "$ROOT"' EXIT

sha() { sha256sum < "$1" | cut -d' ' -f1; }
ok()  { if "${@:2}" >/dev/null 2>&1; then :; else printf '    FAILED: %s\n' "$1"; BAD=1; fi; }
no()  { if "${@:2}" >/dev/null 2>&1; then printf '    FAILED: %s\n' "$1"; BAD=1; fi; }
out_has() { ok "output has \"$1\"" grep -qF -- "$1" "$T/out"; }
runs() { cat "$T/wine.calls" 2>/dev/null | grep -c '^run'; }
runs_are() { ok "game started $1 times" [ "$(runs)" = "$1" ]; }
requests() { grep -v 'files.xml\|l2sur.sh' "$T/requests.log" 2>/dev/null; }

# ---- fixtures

fake_wine() {
  local w=$T/fix/wine
  mkdir -p "$w"/{bin,lib/wine/i386-windows,share/wine/fonts}
  printf 'AA\x66\x0f\xd6\x04BB\n\x00CC\x66\x0f\xd6\x05DD' > "$w/lib/wine/i386-windows/kernel32.dll"
  printf 'AA\x90\x0f\x13\x04BB\n\x00CC\x90\x0f\x13\x05DD' > "$T/fix/kernel32.patched"
  for f in tahoma arial times; do echo "wine $f" > "$w/share/wine/fonts/$f.ttf"; done
  cat > "$w/bin/wine" <<'W'
#!/usr/bin/env bash
case $1 in
  extrac32) printf 'ms tahoma' > out/tahoma.ttf; printf 'ms tahomabd' > out/tahomabd.ttf ;;
  L2.exe) echo "run $PWD $WINEDLLOVERRIDES" >> "$FAKE_CALLS"; [ -z "${FAKE_PLAY:-}" ] || sleep "$FAKE_PLAY"; exit "${FAKE_EXIT:-0}" ;;
esac
W
  cat > "$w/bin/wineboot" <<'W'
#!/usr/bin/env bash
mkdir -p "$WINEPREFIX"/drive_c/{windows/{syswow64,system32},users/yo}
touch "$WINEPREFIX/drive_c/windows/syswow64/kernel32.dll"
ln -sfn "$HOME" "$WINEPREFIX/drive_c/users/yo/Documents"
W
  printf '#!/bin/sh\n' > "$w/bin/wineserver"; chmod +x "$w"/bin/*
  tar -cJf "$T/www/wine.tar.xz" -C "$T/fix" wine
  mkdir -p "$T"/fix/dxvk/{x32,x64}; echo d32 > "$T/fix/dxvk/x32/d3d9.dll"; echo d64 > "$T/fix/dxvk/x64/d3d9.dll"
  tar -czf "$T/www/dxvk.tar.gz" -C "$T/fix" dxvk
  echo cab > "$T/www/tahoma.cab"; printf 'ms tahoma' > "$T/fix/t"; printf 'ms tahomabd' > "$T/fix/tb"
}

put() { mkdir -p "$T/src/$(dirname "$1")"; printf '%s' "$2" > "$T/src/$1"; } # path content
drop() { rm -f "$T/src/$1" "$T/www/files/$1.bz2"; }
publish() { # builds files.xml and the .bz2 files from src/
  local f rel
  rm -rf "$T/www/files"; mkdir -p "$T/www/files"
  { echo '<?xml version="1.0" encoding="UTF-8"?>'; echo '<data>'
    while IFS= read -r -d '' f; do
      rel=${f#"$T"/src/}; mkdir -p "$T/www/files/$(dirname "$rel")"; bzip2 -c "$f" > "$T/www/files/$rel.bz2"
      printf '\t<critical path="%s" hash="%s" size="%s" />\n' "${rel//\//\\}" "$(md5sum < "$f" | cut -c1-32 | tr a-f A-F)" "$(stat -c %s "$T/www/files/$rel.bz2")"
    done < <(find "$T/src" -type f -print0 | sort -z); echo '</data>'; } > "$T/www/files/files.xml"
}

setup() {
  T=$ROOT/$1; G="$T/home/juego con espacios"; mkdir -p "$T"/{home,www,src,fix}; : > "$T/requests.log"
  fake_wine
  put system/L2.exe exe1; put system/L2.ini ini1; put system/User.ini user1; put system/voice.ini voice1
  put "Maps/17 25.unr" mapa; put Textures/a.utx same; put Textures/b.utx same
  head -c 60000 /dev/urandom > "$T/src/Textures/big.utx"
  publish
  rm -f "$ROOT/port"; python3 "$REPO/tests/server.py" "$T" "$ROOT/port" & SERVER=$!
  while [ ! -f "$ROOT/port" ]; do sleep 0.05; done; URL=http://127.0.0.1:$(cat "$ROOT/port")
}

game() { # runs l2sur.sh with the fixtures; output in $T/out
  env -i PATH="$PATH" HOME="$T/home" LANG=C.UTF-8 L2SUR_HOME="$G" L2SUR_NO_GUI=1 L2SUR_SKIP_GRAPHICS=1 L2SUR_ALLOW_ROOT=1 \
    L2SUR_FILES_URL="$URL/files" L2SUR_SELF_URL="$URL/l2sur.sh" L2SUR_WINE_VERSION="${WV:-1}" \
    L2SUR_WINE_URL="$URL/wine.tar.xz" L2SUR_WINE_SHA="$(sha "$T/www/wine.tar.xz")" \
    L2SUR_KERNEL32_SHA="${KERNEL32:-$(sha "$T/fix/wine/lib/wine/i386-windows/kernel32.dll")}" L2SUR_KERNEL32_PATCHED_SHA="$(sha "$T/fix/kernel32.patched")" \
    L2SUR_DXVK_URL="$URL/dxvk.tar.gz" L2SUR_DXVK_SHA="$(sha "$T/www/dxvk.tar.gz")" \
    L2SUR_TAHOMA_URL="$URL/tahoma.cab" L2SUR_TAHOMA_CAB_SHA="$(sha "$T/www/tahoma.cab")" \
    L2SUR_TAHOMA_SHA="$(sha "$T/fix/t")" L2SUR_TAHOMABD_SHA="$(sha "$T/fix/tb")" \
    FAKE_CALLS="$T/wine.calls" FAKE_PLAY="${FAKE_PLAY:-}" FAKE_EXIT="${FAKE_EXIT:-}" \
    bash "${SCRIPT:-$REPO/l2sur.sh}" "$@" > "$T/out" 2>&1 < "${INPUT:-/dev/null}"
}
content() { [ "$(cat "$G/cliente/$1")" = "$2" ]; }
client_matches() { diff -r -x Option.ini "$T/src" "$G/cliente"; }

# ---- tests

t_install() {
  ok "exit 0" game; client=1; ok "client identical to the server" client_matches; runs_are 1
  ok "kernel32 patched" cmp "$T/fix/kernel32.patched" "$G/wine-1/lib/wine/i386-windows/kernel32.dll"
  ok "dxvk 32" grep -q d32 "$G/prefix/drive_c/windows/syswow64/d3d9.dll"; ok "dxvk 64" grep -q d64 "$G/prefix/drive_c/windows/system32/d3d9.dll"
  ok "real tahoma" cmp "$T/fix/t" "$G/prefix/drive_c/windows/Fonts/tahoma.ttf"; ok "wine arial" grep -q wine "$G/prefix/drive_c/windows/Fonts/arial.ttf"
  no "no link to the home folder" test -L "$G/prefix/drive_c/users/yo/Documents"
  ok "options" grep -q PostProc=3 "$G/cliente/system/Option.ini"; ok "runs in system" grep -q "cliente/system mscoree" "$T/wine.calls"
  ok "shortcut" grep -qF "Exec=\"$G/l2sur.sh\"" "$T/home/.local/share/applications/l2sur.desktop"; ok "installed copy" cmp "$REPO/l2sur.sh" "$G/l2sur.sh"
  ok "identical files fetched once" [ "$(requests | grep -c 'Textures/[ab].utx')" = 1 ]
}
t_no_changes() {
  game; : > "$T/requests.log"; ok "exit 0" game; runs_are 2
  ok "conditional request" grep -q "304 files/files.xml" "$T/requests.log"; ok "no downloads" [ -z "$(requests)" ]
}
t_update() {
  game; echo mine > "$G/cliente/system/User.ini"; echo mine > "$G/cliente/system/propio.txt"; : > "$T/requests.log"
  put system/L2.ini ini2; put system/User.ini user2; put Maps/new.unr nuevo; drop "Maps/17 25.unr"; publish
  ok "exit 0" game; runs_are 2
  ok "L2.ini updated" content system/L2.ini ini2; ok "new file" content Maps/new.unr nuevo; no "old file removed" test -e "$G/cliente/Maps/17 25.unr"
  ok "User.ini kept" content system/User.ini mine; ok "player file kept" content system/propio.txt mine
  ok "only 2 downloads" [ "$(requests | wc -l)" = 2 ]
  : > "$T/requests.log"; game; ok "nothing left to do" [ -z "$(requests)" ]
}
t_offline() {
  game; kill "$SERVER"; wait "$SERVER" 2>/dev/null; SERVER=; ok "exit 0" game; runs_are 2; out_has "se abre la versión instalada"
}
t_offline_first_time() { kill "$SERVER"; wait "$SERVER" 2>/dev/null; SERVER=; no "fails" game; runs_are 0; out_has "No se pudo descargar Wine"; }
t_interrupted_update() {
  game; put system/L2.ini ini2; put system/L2.exe exe2; publish; echo "L2.exe 404" > "$T/faults"
  no "fails" game; runs_are 1; out_has "system/L2.exe"; ok "client untouched" content system/L2.ini ini1
  rm "$T/faults"; ok "resumes" game; runs_are 2; ok "L2.exe updated" content system/L2.exe exe2; ok "L2.ini updated" content system/L2.ini ini2
}
t_resume_partial_file() {
  echo "big.utx cut" > "$T/faults"; game; runs_are 0; rm "$T/faults"; ok "part kept" compgen -G "$G/descargas/*.part"
  : > "$T/requests.log"; ok "exit 0" game; ok "continued" grep -q "206 files/Textures/big.utx" "$T/requests.log"; ok "client identical" client_matches
}
t_corrupt_file() {
  echo "big.utx corrupt" > "$T/faults"; no "fails" game; runs_are 0; no "not installed" test -e "$G/cliente/Textures/big.utx"
  rm "$T/faults"; ok "recovers" game; ok "client identical" client_matches
}
t_power_cut_while_applying() {
  game; put system/L2.ini ini2; put system/L2.exe exe2; publish; echo "L2.exe 404" > "$T/faults"; L2=$(md5sum < "$T/src/system/L2.exe" | cut -c1-32 | tr a-f A-F)
  game; rm "$T/faults"; cp "$T/src/system/L2.exe" "$G/descargas/$L2"; H=$(md5sum < "$T/src/system/L2.ini" | cut -c1-32 | tr a-f A-F)
  cp "$T/src/system/L2.ini" "$G/descargas/$H"; cp "$G/estado/pendiente.tsv" "$G/estado/aplicar.tsv"
  mv "$G/descargas/$H" "$G/cliente/system/L2.ini" # moved, but the cut came before it was registered
  ok "starts" game --sin-actualizar; runs_are 2; ok "client identical" client_matches; no "plan finished" test -e "$G/estado/aplicar.tsv"
}
t_repair() {
  game; echo broken > "$G/cliente/Textures/big.utx"; rm "$G/cliente/Textures/a.utx"; echo mine > "$G/cliente/system/User.ini"; : > "$T/requests.log"
  ok "exit 0" game --reparar; ok "client identical" diff -r -x Option.ini -x User.ini.bak "$T/src" "$G/cliente"; ok "backup" grep -q mine "$G/cliente/system/User.ini.bak"
  ok "only 3 downloads" [ "$(requests | wc -l)" = 3 ]
}
t_missing_file() { game; rm "$G/cliente/Textures/a.utx"; ok "exit 0" game; ok "restored" content Textures/a.utx same; }
t_bad_manifest() {
  game; cp "$T/www/files/files.xml" "$T/good.xml"
  for bad in 's|Textures.a.utx|..\\..\\x|' 's|Textures.a.utx|\\etc\\x|' 's|Textures.a.utx|C:\\x|' '/L2.exe/d' 's|hash="[^"]*"|hash="zz"|' '$d'; do
    sed "$bad" "$T/good.xml" > "$T/www/files/files.xml"; ok "still starts: $bad" game; out_has "se abre la versión instalada"; ok "untouched: $bad" client_matches
  done
}
t_second_window() {
  game; put system/L2.ini ini2; publish; FAKE_PLAY=6 game & first=$!; sleep 3; put system/L2.ini ini3; publish
  ok "opens" game; out_has "otra ventana"; ok "not updated" content system/L2.ini ini2
  no "repair refused" game --reparar; out_has "Cierra el juego"; wait $first; runs_are 3
}
t_two_installs() {
  echo "big.utx slow" > "$T/faults"; game & first=$!; sleep 2; mv "$T/out" "$T/out1"; no "refused" game; out_has "Ya hay otra ventana"; wait $first; runs_are 1
}
t_stop_download() {
  echo "big.utx slow" > "$T/faults"; game & first=$!; sleep 2.2; pkill -TERM -f "^bash $REPO/l2sur.sh\$"; wait $first; runs_are 0
  no "no download left running" pgrep -f "__worker"; rm "$T/faults"; ok "resumes" game; ok "client identical" client_matches
}
t_self_update() {
  sed 's/^VERSION=.*/VERSION=99.0/' "$REPO/l2sur.sh" > "$T/www/l2sur.sh"; ok "exit 0" game; out_has "a la versión 99.0"; runs_are 1
  ok "installed" grep -q '^VERSION=99.0' "$G/l2sur.sh"; ok "repo copy untouched" [ "$(grep -c 99.0 "$REPO/l2sur.sh")" = 0 ]
  echo '<html>' > "$T/www/l2sur.sh"; ok "html ignored" game; printf '#!/usr/bin/env bash\nVERSION=100.0\nif\n' > "$T/www/l2sur.sh"; ok "broken script ignored" game; ok "still 99" grep -q '^VERSION=99.0' "$G/l2sur.sh"
}
t_self_update_redirect() {
  sed 's/^VERSION=.*/VERSION=99.0/' "$REPO/l2sur.sh" > "$T/www/l2sur.sh"; echo "l2sur.sh moved" > "$T/faults"
  ok "exit 0" game; ok "redirect followed" grep -q "302 l2sur.sh" "$T/requests.log"; ok "installed" grep -q '^VERSION=99.0' "$G/l2sur.sh"
}
t_default_update_url() { ok "domain" grep -qx 'SELF_URL=${L2SUR_SELF_URL:-https://l2sur.cl/linux.sh}' "$REPO/l2sur.sh"; }
t_wine_upgrade() { game; WV=2 game; runs_are 2; ok "new wine" test -d "$G/wine-2"; no "old wine removed" test -d "$G/wine-1"; ok "client kept" client_matches; }
t_wrong_wine() { KERNEL32=$(sha "$T/fix/t") && no "refused" game; runs_are 0; out_has "no es el esperado"; no "not installed" test -e "$G/wine-1"; }
t_no_tahoma() { echo "tahoma 404" > "$T/faults"; ok "still starts" game; runs_are 1; out_has "Tahoma"; rm "$T/faults"; game; ok "retried" cmp "$T/fix/t" "$G/prefix/drive_c/windows/Fonts/tahoma.ttf"; }
t_crash_at_start() { FAKE_EXIT=5 game; out_has "código 5"; out_has "--log"; game --log; ok "diagnostic" test -s "$G/logs/diagnostico.txt"; no "no home path" grep -qF "$T/home" "$G/logs/diagnostico.txt"; }
t_uninstall() {
  game; echo mine > "$G/nota.txt"; echo no > "$T/in"; INPUT=$T/in game --desinstalar; ok "kept without SI" test -d "$G/cliente"
  echo SI > "$T/in"; INPUT=$T/in ok "exit 0" game --desinstalar; ok "only the foreign file is left" [ "$(ls -A "$G")" = nota.txt ]; no "shortcut removed" test -e "$T/home/.local/share/applications/l2sur.desktop"
}
t_foreign_folder() { mkdir -p "$G"; echo mine > "$G/x"; no "refused" game; out_has "otras cosas"; no "uninstall refused" game --desinstalar; ok "untouched" [ "$(ls -A "$G")" = x ]; }
t_installed_copy_knows_its_folder() { game; G2=$G; G=; SCRIPT="$G2/l2sur.sh" game --ayuda; out_has "Carpeta del juego: $G2 "; G=$G2; }

for name in $(declare -F | sed -nE 's/^declare -f t_//p'); do
  [[ $name == *${1:-}* ]] || continue
  BAD=0; unset WV FAKE_PLAY FAKE_EXIT INPUT SCRIPT KERNEL32; setup "$name"; "t_$name"
  [ -n "$SERVER" ] && kill "$SERVER" 2>/dev/null; wait 2>/dev/null; SERVER=
  if [ $BAD = 0 ]; then PASS=$((PASS + 1)); echo "ok   $name"; else FAIL=$((FAIL + 1)); echo "FAIL $name"; sed 's/^/    | /' "$T/out" | tail -n 8; fi
done
echo "$PASS passed, $FAIL failed"
[ $FAIL = 0 ]
