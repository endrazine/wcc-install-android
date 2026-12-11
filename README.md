# wcc-install-android

Reproducible Android (Bionic) build of the
[Witchcraft Compiler Collection](https://github.com/endrazine/wcc) and its
`wsh` shell — the host for the SAL fault-injection oracle. One `make` produces
both **AArch64** (`wsh-arm64`) and **ARM32** (`wsh-arm32`) binaries.

Everything is built **from source** inside a pinned Docker image, so the
result is deterministic and host-independent. No prebuilt binaries are
fetched.

## Quick start

Build from a **local** WCC checkout (no push needed — uses its committed `HEAD`):

```sh
make WCC_SRC=/path/to/wcc           # -> ./out/wsh-arm64 + ./out/wsh-arm32
adb push ./out/wsh-arm64 /data/local/tmp/wsh-test/
adb shell -t 'cd /data/local/tmp/wsh-test && ./wsh-arm64 -S ./scripts'
```

Both ABIs build by default (`ABIS="arm64 arm32"`); build one only with
`make ABIS=arm64 WCC_SRC=…`.

`WCC_SRC` is bind-mounted read-only and exported with `git archive`, so only
**committed** files enter the container — commit your changes first, and no
build artifacts from the host leak in.

Build from a **remote** branch once it's pushed:

```sh
make WCC_REPO=https://github.com/endrazine/wcc.git WCC_REF=master
```

Debug the build environment interactively:

```sh
make shell           # bash inside the container, then run /work/build.sh
```

## How it works

The image is the clean room. It is **not** a Bionic chroot and uses **no
qemu**: the Android **NDK r29** ships the Bionic sysroot (headers +
`libc.so`/`libz.so`) and the target clangs (`aarch64-linux-android29-clang`,
`armv7a-linux-androideabi29-clang`), so clang cross-compiles against Bionic
directly. (The full Android SDK isn't needed — only the NDK; `adb`, for
deployment, runs on your host.)

For each ABI, `build.sh` builds every dependency statically against that
sysroot (into its own `prefix-<abi>`) and links `wsh`:

| Component          | Version | Notes for Bionic                                            |
|--------------------|---------|-------------------------------------------------------------|
| zstd               | 1.5.7   | `libzstd.a`                                                 |
| binutils           | 2.45    | `libbfd.a` / `libiberty.a` / `libsframe.a`; `libbfd.a` is at `bfd/.libs/` |
| capstone           | 5.0.6   | `CAPSTONE_BUILD_CORE_ONLY=yes` (no `cstool` link)           |
| argp-standalone    | meson   | Bionic lacks `argp_parse`                                   |
| obstack            | (carved)| `obstack.o` extracted from `libiberty.a` → `libobstack.a` (elfutils needs `_obstack_free`) |
| elfutils           | 0.192   | needs argp + obstack + the `libintl.h` stub; `-Wno-error -Wno-format-nonliteral -Wno-format-security` |
| Lua                | 5.3.6   | static, `LUA_USE_POSIX`, **no readline**                    |

### Bionic deltas (`patches/`)

- `android_compat.h` — maps glibc's `program_invocation_short_name` /
  `program_invocation_name` onto Bionic's `getprogname()`
  (force-included via `-include`).
- `libintl.h` — no-op gettext shims; elfutils includes `<libintl.h>`, which
  Bionic doesn't provide.

### Why these CFLAGS

- `-D_GNU_SOURCE` **on the command line** (before the forced `-include`) so
  `<sched.h>` exposes `cpu_set_t` / `CPU_SET` / `sched_setaffinity`.
- `-Wno-int-conversion -Wno-incompatible-pointer-types …` — turn clang's
  stricter Bionic defaults back into warnings (WCC's `read_argN` macros).

## Output

Both are stripped PIE executables for Android 29, pushed to
`/data/local/tmp/` and run from there (SELinux-enforcing is fine, no root):

- `./out/wsh-arm64` — ELF 64-bit, ARM aarch64, interpreter `/system/bin/linker64`
- `./out/wsh-arm32` — ELF 32-bit, ARM (EABI5), interpreter `/system/bin/linker`

`deploy.sh` in [wcc-install-android-bin](https://github.com/endrazine/wcc-install-android-bin)
picks the matching one from the device ABI automatically.

## Bionic porting notes

Findings from bringing WCC/wsh to Android Bionic (useful if you port further):

**The SAL oracle is architecture- and libc-independent — confirmed, not assumed.**
The fault-injection oracle (`libcall` → poison pointer args → catch `SIGSEGV` →
classify READ/WRITE → `learn_proto`) produces the *same* prototype on x86,
ARM32 and AArch64/Bionic: `memcpy argument1 _output_ptr`, `argument2
_input_ptr`. Nothing in the oracle is arch-specific beyond the fault
decoder (`classify_fault`/`get_fault_pc`, which already dispatch per arch —
AArch64 reads the `WnR` bit from the `ESR_MAGIC` block in
`uc_mcontext.__reserved`).

**Reflected calls work unchanged on Bionic.** `resolve_addr()` uses
`dlsym()`, which on Bionic returns correct runtime addresses including
STT_GNU_IFUNC targets (`memcpy`/`strlen` resolve to the chosen
implementation, e.g. `memmove`). No special-casing was needed; an early
"every call faults" symptom was a stale binary, not a dispatch bug.

**Portability fix:** the fault report must use `get_fault_pc(u)` (defined
per-arch), not raw `uc_mcontext.pc`/`.sp` — those field names are
AArch64-only; ARM32 uses `arm_pc`/`arm_sp`. Raw field access breaks the
ARM32 build.

**Runtime specifics (device):**
- No chroot / qemu for the build — the NDK sysroot lets clang cross-compile
  against Bionic directly.
- stdout is fully buffered under `adb shell` (a pipe), so `wsh` sets
  `setvbuf(stdout, NULL, _IONBF, 0)` to keep prompt/`printf`/`TAG` output in
  real order. For an interactive prompt over adb, use `adb shell -t`.
- Run from `/data/local/tmp/…`; SELinux-enforcing is fine from there.

**Dependency deltas vs a glibc build** (all handled in `build.sh`):
- `argp-standalone` — Bionic has no `argp_parse`.
- `libobstack.a` carved from `libiberty.a` — elfutils needs `_obstack_free`.
- `libintl.h` no-op stub — Bionic has no gettext.
- `program_invocation_short_name` → `getprogname()` (`android_compat.h`).
- elfutils: `-Wno-error -Wno-format-nonliteral -Wno-format-security`.
- Lua static, `LUA_USE_POSIX`, **no readline**.
- capstone `CAPSTONE_BUILD_CORE_ONLY=yes`; pass its `CFLAGS` via the
  environment, not a make arg, or its own `-Iinclude` is lost.
- binutils `libbfd.a` is at `bfd/.libs/`; don't install its `getopt.h` into
  the shared prefix (it shadows Bionic's).

## Status

- x86 / ARM32 / AArch64-Bionic: wsh builds and runs; SAL oracle validated on
  all three with identical classification.
- One `make` produces `wsh-arm64` + `wsh-arm32` reproducibly from source.
