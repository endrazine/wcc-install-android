#!/usr/bin/env bash
#
# build.sh — runs INSIDE the wcc-android container. For each requested ABI it
# builds every dependency from pinned source against the NDK Bionic sysroot,
# then builds WCC/wsh, and drops the (stripped) binary in /out:
#
#   arm64 -> /out/wsh-arm64      arm32 -> /out/wsh-arm32
#
# Idempotent: a persistent cache (/work/cache) lets have() skip what's built.
#
#   docker run --rm -e ABIS="arm64 arm32" -e WCC_SRC=/wcc \
#     -v wcc-android-cache:/work/cache -v $PWD/out:/out wcc-android
#
set -euo pipefail

# ---------------- pinned versions ----------------
ZSTD_VER=1.5.7
BINUTILS_VER=2.45
CAPSTONE_VER=5.0.6
ELFUTILS_VER=0.192
LUA_VER=5.3.6

: "${WCC_REPO:=https://github.com/endrazine/wcc.git}"
: "${WCC_SRC:=}"
: "${WCC_REF:=HEAD}"
: "${ABIS:=arm64 arm32}"       # which ABIs to build
: "${NO_STRIP:=}"              # set to keep debug symbols in /out

# ---------------- fixed toolchain root ----------------
: "${NDK:=/opt/android-ndk}"
: "${API:=29}"
TC="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
export AR="$TC/llvm-ar" RANLIB="$TC/llvm-ranlib" NM="$TC/llvm-nm" STRIP="$TC/llvm-strip"

# ---------------- shared cache / output ----------------
: "${CACHE:=/work/cache}"
: "${OUT:=/out}"
DL="$CACHE/dl"
mkdir -p "$DL" "$OUT"
NPROC="$(nproc)"

log(){ echo -e "\n========== $* =========="; }
have(){ [ -f "$PREFIX/lib/$1" ]; }
fetch(){ [ -f "$DL/$2" ] || wget -q "$1" -O "$DL/$2"; }

# ======================================================================
# Per-ABI toolchain + layout
# ======================================================================
set_abi(){
  ABI="$1"
  case "$ABI" in
    arm64)
      export CC="$TC/aarch64-linux-android${API}-clang"
      HOST=aarch64-linux-android
      ARGP_CPU_FAMILY=aarch64; ARGP_CPU=aarch64
      OUTBIN=wsh-arm64 ;;
    arm32)
      export CC="$TC/armv7a-linux-androideabi${API}-clang"
      HOST=arm-linux-androideabi
      ARGP_CPU_FAMILY=arm; ARGP_CPU=armv7a
      OUTBIN=wsh-arm32 ;;
    *) echo "!! unknown ABI: $ABI"; exit 2 ;;
  esac
  export PREFIX="$CACHE/prefix-$ABI"
  export SRC="$CACHE/src-$ABI"
  mkdir -p "$PREFIX/include" "$PREFIX/lib" "$SRC"
  cp /work/patches/libintl.h        "$PREFIX/include/libintl.h"
  cp /work/patches/android_compat.h "$PREFIX/include/android_compat.h"
}

# ======================================================================
# Dependencies (each uses the current $CC / $HOST / $PREFIX / $SRC)
# ======================================================================
build_zstd(){
  have libzstd.a && { log "[$ABI] zstd (cached)"; return; }
  log "[$ABI] zstd $ZSTD_VER"
  fetch "https://github.com/facebook/zstd/releases/download/v$ZSTD_VER/zstd-$ZSTD_VER.tar.gz" zstd.tgz
  tar xf "$DL/zstd.tgz" -C "$SRC"
  local d="$SRC/zstd-$ZSTD_VER"
  make -C "$d/lib" clean >/dev/null 2>&1 || true
  make -C "$d/lib" -j"$NPROC" libzstd.a CC="$CC" AR="$AR" RANLIB="$RANLIB" CFLAGS="-O2 -fPIC"
  install -m644 "$d/lib/libzstd.a" "$PREFIX/lib/"
  install -m644 "$d/lib/zstd.h" "$d/lib/zdict.h" "$d/lib/zstd_errors.h" "$PREFIX/include/" || true
}

build_binutils(){
  have libbfd.a && have libobstack.a && { log "[$ABI] binutils (cached)"; return; }
  log "[$ABI] binutils $BINUTILS_VER"
  fetch "https://ftp.gnu.org/gnu/binutils/binutils-$BINUTILS_VER.tar.xz" binutils.txz
  rm -rf "$SRC/binutils-$BINUTILS_VER"; tar xf "$DL/binutils.txz" -C "$SRC"
  local d="$SRC/binutils-$BINUTILS_VER"
  ( cd "$d" && ./configure --host="$HOST" --disable-nls --disable-werror \
        --with-system-zlib --prefix="$PREFIX" \
        CC="$CC" AR="$AR" RANLIB="$RANLIB" CFLAGS="-O2 -fPIC" )
  make -C "$d" -j"$NPROC" all-libiberty all-bfd all-libsframe
  install -m644 "$d/bfd/.libs/libbfd.a"          "$PREFIX/lib/"
  install -m644 "$d/libiberty/libiberty.a"       "$PREFIX/lib/"
  install -m644 "$d/libsframe/.libs/libsframe.a" "$PREFIX/lib/"
  install -m644 "$d/bfd/bfd.h" "$PREFIX/include/" || true
  # install binutils headers EXCEPT getopt.h — it shadows Bionic's and spams
  # -Wdeprecated-non-prototype in every wsh TU that includes <getopt.h>.
  for h in "$d"/include/*.h; do
    case "$(basename "$h")" in getopt.h) continue ;; esac
    install -m644 "$h" "$PREFIX/include/" || true
  done
  # obstack for elfutils (_obstack_free): carve out of libiberty
  ( cd "$PREFIX/lib" && "$AR" x libiberty.a obstack.o && "$AR" rcs libobstack.a obstack.o && rm -f obstack.o )
  install -m644 "$d/include/obstack.h" "$PREFIX/include/" || true
}

build_capstone(){
  have libcapstone.a && { log "[$ABI] capstone (cached)"; return; }
  log "[$ABI] capstone $CAPSTONE_VER"
  fetch "https://github.com/capstone-engine/capstone/archive/refs/tags/$CAPSTONE_VER.tar.gz" capstone.tgz
  rm -rf "$SRC/capstone-$CAPSTONE_VER"; tar xf "$DL/capstone.tgz" -C "$SRC"
  local d="$SRC/capstone-$CAPSTONE_VER"
  # CFLAGS via ENV (not make arg) so capstone's own `CFLAGS += -Iinclude …` runs.
  CFLAGS="-O2 -fPIC" make -C "$d" -j"$NPROC" libcapstone.a \
       CAPSTONE_BUILD_CORE_ONLY=yes CAPSTONE_STATIC=yes CAPSTONE_SHARED=no \
       CC="$CC" AR="$AR" RANLIB="$RANLIB"
  install -m644 "$d/libcapstone.a" "$PREFIX/lib/"
  rm -rf "$PREFIX/include/capstone"; cp -r "$d/include/capstone" "$PREFIX/include/"
}

build_argp(){
  have libargp.a && { log "[$ABI] argp (cached)"; return; }
  log "[$ABI] argp-standalone"
  local d="$SRC/argp-standalone"
  [ -d "$d" ] || git clone --depth 1 https://github.com/argp-standalone/argp-standalone "$d"
  cat > "$d/cross-$ABI.ini" <<EOF
[binaries]
c = '$CC'
ar = '$AR'
strip = '$STRIP'
[host_machine]
system = 'android'
cpu_family = '$ARGP_CPU_FAMILY'
cpu = '$ARGP_CPU'
endian = 'little'
EOF
  rm -rf "$d/build-$ABI"
  meson setup "$d/build-$ABI" "$d" --cross-file "$d/cross-$ABI.ini" \
        --buildtype release -Ddefault_library=static
  ninja -C "$d/build-$ABI"
  find "$d/build-$ABI" -name 'libargp.a' -exec install -m644 {} "$PREFIX/lib/" \;
  find "$d" -name 'argp.h' | head -1 | xargs -I{} install -m644 {} "$PREFIX/include/"
}

build_elfutils(){
  have libelf.a && { log "[$ABI] elfutils (cached)"; return; }
  log "[$ABI] elfutils $ELFUTILS_VER"
  fetch "https://sourceware.org/elfutils/ftp/$ELFUTILS_VER/elfutils-$ELFUTILS_VER.tar.bz2" elfutils.tbz
  rm -rf "$SRC/elfutils-$ELFUTILS_VER"; tar xf "$DL/elfutils.tbz" -C "$SRC"
  local d="$SRC/elfutils-$ELFUTILS_VER"
  ( cd "$d" && ./configure --host="$HOST" --prefix="$PREFIX" \
      --disable-nls --disable-debuginfod --disable-libdebuginfod \
      --without-zstd --without-bzlib --without-lzma \
      CC="$CC" AR="$AR" RANLIB="$RANLIB" \
      CFLAGS="-O2 -fPIC -I$PREFIX/include -include $PREFIX/include/android_compat.h -Wno-error -Wno-format-nonliteral -Wno-format-security" \
      LDFLAGS="-L$PREFIX/lib" LIBS="-largp -lobstack" )
  make -C "$d/lib"    -j"$NPROC" || true
  make -C "$d/libelf" -j"$NPROC" libelf.a
  install -m644 "$d/libelf/libelf.a" "$PREFIX/lib/"
  install -m644 "$d/lib/libeu.a"     "$PREFIX/lib/" || true
  install -m644 "$d/libelf/libelf.h" "$d/libelf/gelf.h" "$PREFIX/include/" || true
}

build_lua(){
  have liblua.a && { log "[$ABI] lua (cached)"; return; }
  log "[$ABI] lua $LUA_VER"
  fetch "https://www.lua.org/ftp/lua-$LUA_VER.tar.gz" lua.tgz
  rm -rf "$SRC/lua-$LUA_VER"; tar xf "$DL/lua.tgz" -C "$SRC"
  local d="$SRC/lua-$LUA_VER"
  ( cd "$d/src"
    for s in *.c; do case "$s" in lua.c|luac.c) continue;; esac; "$CC" -O2 -fPIC -DLUA_USE_POSIX -c "$s"; done
    "$AR" rcs liblua.a ./*.o; "$RANLIB" liblua.a )
  install -m644 "$d/src/liblua.a" "$PREFIX/lib/"
  install -m644 "$d/src/lua.h" "$d/src/luaconf.h" "$d/src/lauxlib.h" "$d/src/lualib.h" "$PREFIX/include/"
}

# ======================================================================
# WCC / wsh
# ======================================================================
build_wcc(){
  local d="$SRC/wcc"
  rm -rf "$d"; mkdir -p "$d"
  if [ -n "$WCC_SRC" ] && [ -d "$WCC_SRC/.git" ]; then
    git config --global --add safe.directory "$WCC_SRC"
    if [ "$WCC_REF" = HEAD ] || [ "$WCC_REF" = WORKTREE ]; then
      log "[$ABI] WCC/wsh  local=$WCC_SRC  (working tree, no commit required)"
      ( cd "$WCC_SRC" && { git ls-files; git ls-files --others --exclude-standard; } ) \
        | tar -C "$WCC_SRC" -T - -cf - | tar -C "$d" -xf -
    else
      log "[$ABI] WCC/wsh  local=$WCC_SRC ref=$WCC_REF  (committed tree)"
      git -C "$WCC_SRC" archive --format=tar "$WCC_REF" | tar -C "$d" -xf -
    fi
  else
    local ref="$WCC_REF"; [ "$ref" = HEAD ] && ref=master   # port merged to master
    log "[$ABI] WCC/wsh  clone=$WCC_REPO ref=$ref"
    git clone --branch "$ref" --depth 1 "$WCC_REPO" "$d"
    # wsh needs the linenoise submodule; openlibm/wikidocs are unused -> skip them
    git -C "$d" submodule update --init --depth 1 src/wsh/linenoise \
      || git -C "$d" submodule update --init src/wsh/linenoise
  fi
  find "$d" -name '*.o' -delete 2>/dev/null || true
  rm -f "$d/src/wsh/wsh" "$d/src/wsh/lua/src/liblua.a" 2>/dev/null || true
  cd "$d/src/wsh"

  # bundled lua -> liblua.a (wsh links ./lua/src/liblua.a)
  ( cd lua/src
    for s in *.c; do case "$s" in lua.c|luac.c) continue;; esac; "$CC" -O2 -fPIC -fpie -DLUA_USE_POSIX -c "$s"; done
    "$AR" rcs liblua.a ./*.o; "$RANLIB" liblua.a )

  # Rust demangler: no-op stub if the tree didn't carry one.
  if [ ! -f rust_demangle_stub.c ]; then
    log "[$ABI] generating no-op rust_demangle_stub.c"
    printf '%s\n' 'char *rust_demangle(const char *m){(void)m;return 0;}' \
                  'void  rust_demangle_free(char *p){(void)p;}' > rust_demangle_stub.c
  fi

  export CFLAGS="-O2 -g -fPIC -fpie -D_GNU_SOURCE \
    -I. -I./include -I../../include -I./lua/src -I$PREFIX/include \
    -include $PREFIX/include/android_compat.h \
    -Wno-int-conversion -Wno-incompatible-pointer-types \
    -Wno-incompatible-pointer-types-discards-qualifiers \
    -Wno-error -Wno-implicit-function-declaration -Wno-macro-redefined \
    -Wno-format -Wno-format-nonliteral -Wno-format-security"
  local LDLIBS="-L$PREFIX/lib -Wl,--start-group \
    -lbfd -liberty -lsframe -lelf -leu -lcapstone -largp -lobstack -lzstd -lz \
    -Wl,--end-group -lm -ldl"

  "$CC" $CFLAGS -c ../wld/wld.c -o ../wld/wld.o
  local OBJS=""
  for f in disasm elfloader64 wsh helper wshmain rust_demangle_stub; do
    "$CC" $CFLAGS -c "$f.c" -o "$f.o"; OBJS="$OBJS $f.o"
  done
  "$CC" $CFLAGS -c linenoise/linenoise.c -o linenoise.o
  OBJS="$OBJS linenoise.o"

  "$CC" $CFLAGS ../wld/wld.o $OBJS ./lua/src/liblua.a -o wsh $LDLIBS
  install -m755 wsh "$OUT/$OUTBIN"
  [ -n "$NO_STRIP" ] || "$STRIP" --strip-unneeded "$OUT/$OUTBIN"
  file "$OUT/$OUTBIN"
  echo "== wrote $OUT/$OUTBIN"
}

# ======================================================================
# run every requested ABI
# ======================================================================
for abi in $ABIS; do
  set_abi "$abi"
  build_zstd
  build_binutils
  build_capstone
  build_argp
  build_elfutils
  build_lua
  build_wcc
done

log "DONE — binaries in $OUT"
ls -l "$OUT"
