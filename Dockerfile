# Reproducible AArch64 / Android (Bionic) cross-build environment for WCC + wsh.
#
# The image is the clean room: Ubuntu + a pinned Android NDK (which ships the
# Bionic sysroot and the aarch64 clang). No chroot, no qemu — clang cross-
# compiles against Bionic directly. `build.sh` runs inside and produces
# /out/wsh-arm64 from source, dependencies included.
FROM ubuntu:24.04

ARG NDK_VERSION=r29
ARG NDK_ZIP=android-ndk-${NDK_VERSION}-linux.zip
ARG NDK_URL=https://dl.google.com/android/repository/${NDK_ZIP}

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential clang lld cmake meson ninja-build pkg-config \
      autoconf automake libtool bison flex texinfo gawk m4 \
      python3 python3-pip git wget ca-certificates unzip xz-utils bzip2 file \
 && rm -rf /var/lib/apt/lists/*

# Android NDK (pinned) — Bionic sysroot + aarch64 toolchain.
RUN wget -q "${NDK_URL}" -O /tmp/ndk.zip \
 && unzip -q /tmp/ndk.zip -d /opt \
 && rm -f /tmp/ndk.zip \
 && ln -sfn /opt/android-ndk-${NDK_VERSION} /opt/android-ndk

ENV NDK=/opt/android-ndk \
    API=29 \
    TARGET=aarch64-linux-android

WORKDIR /work
COPY build.sh /work/build.sh
COPY patches/ /work/patches/
RUN chmod +x /work/build.sh

# Binaries are written to /out (bind-mount it): docker run -v $PWD/out:/out ...
VOLUME ["/out"]
ENTRYPOINT ["/work/build.sh"]
