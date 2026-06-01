#!/usr/bin/env bash
# Cross-compile a pure-C WinHTTP helper DLL (x64, /MT) using msvc-wine.
#
# This produces lib/http/http_async.dll, loaded by async.lua via ffi.load().
# The DLL links ONLY winhttp.lib + kernel32.lib (no LuaJIT) — keep it that way.
#
# Override any of these on the command line if your setup differs, e.g.:
#   MSVC=~/opt/msvc MQ_LUA=~/MQ/lua ./build.sh
#
#   MSVC     Path to your msvc-wine install (must contain bin/x64/msvcenv.sh).
#   MQ_LUA   Path to your MacroQuest lua dir; if it has lib/http/, the built
#            DLL is copied there too. Leave unset to skip that copy.
#   SRC      C source file to compile (default: http_async.c).
#   OUT      Output DLL name (default: derived from SRC, e.g. http_async.dll).
#
# See "Compiling the DLL yourself" in lib/http/README.md for installing msvc-wine.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MSVC="${MSVC:-$HOME/opt/msvc}"
MQ_LUA="${MQ_LUA:-$HOME/Games/MacroQuest/lua}"
SRC="${SRC:-http_async.c}"
OUT="${OUT:-${SRC%.c}.dll}"
OBJ="${SRC%.c}.obj"

if [[ ! -f "$MSVC/bin/x64/msvcenv.sh" ]]; then
    echo "error: msvc-wine not found at '$MSVC' (no bin/x64/msvcenv.sh)." >&2
    echo "       Set MSVC=/path/to/msvc, or see README for install steps." >&2
    exit 1
fi

source "$MSVC/bin/x64/msvcenv.sh"
export PATH="$MSVC/bin/x64:$PATH"

# WINEPATH z: fix (children inheriting bare Linux paths can't resolve them)
FIXED_WINEPATH=""
IFS=';' read -ra WP <<< "$WINEPATH"
for p in "${WP[@]}"; do
    [[ "$p" != z:* && "$p" != Z:* ]] && p="z:$p"
    FIXED_WINEPATH="${FIXED_WINEPATH:+$FIXED_WINEPATH;}$p"
done
export WINEPATH="$FIXED_WINEPATH"

cd "$HERE"
wine cl /nologo /c /W3 /O2 /MT /D_CRT_SECURE_NO_DEPRECATE "$SRC"
wine link /nologo /DLL /MACHINE:X64 /OUT:"$OUT" "$OBJ" winhttp.lib kernel32.lib

echo "== verify =="
file "$OUT"
objdump -p "$OUT" | grep "DLL Name:" || true

# install next to async.lua so ffi.load resolves it by absolute path
cp "$OUT" "$HERE/../$OUT"
echo "copied to lib/http/$OUT"

# also copy into a deployed MQ lua tree if present
if [[ -d "$MQ_LUA/lib/http" ]]; then
    cp "$OUT" "$MQ_LUA/lib/http/$OUT"
    echo "copied to $MQ_LUA/lib/http/$OUT"
fi
