# syntax=docker/dockerfile:1.7.1@sha256:a57df69d0ea827fb7266491f2813635de6f17269be881f696fbfdf2d83dda33e

# The media and runtime base of the Velvet server image, which pins it by digest (README.md).

# BtbN's unpatched GPL FFmpeg build, pinned by SHA-256 (media/ffmpeg.lock.json). It loads only
# glibc and libgcc; GPU runtimes are opened at run time.
FROM scratch AS media-download-amd64
ADD --checksum=sha256:41e9c565594c390622cf968d82fa4135d9e9a11d06c1515644288cbc844e3380 \
    https://github.com/BtbN/FFmpeg-Builds/releases/download/autobuild-2026-10-31-12-59/ffmpeg-n8.1.3-27-g8dca1586f4-linux64-gpl-8.1.tar.xz \
    /ffmpeg.tar.xz

FROM scratch AS media-download-arm64
ADD --checksum=sha256:a08c0ee6e1c4e02139344b303002dcc7c37cf125d639f1fbd15dabee40fcb525 \
    https://github.com/BtbN/FFmpeg-Builds/releases/download/autobuild-2026-10-31-12-59/ffmpeg-n8.1.3-27-g8dca1586f4-linuxarm64-gpl-8.1.tar.xz \
    /ffmpeg.tar.xz

# Don't declare a global ARG TARGETARCH: with this frontend it empties BuildKit's value here.
FROM media-download-${TARGETARCH} AS media-download

# Checks the extracted binaries against the lock, not only the archive. xz-utils, only for tar -J,
# cannot change what ships: the stage exports just the checked binaries and the GPL text.
FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS media
ARG TARGETARCH
COPY --from=media-download /ffmpeg.tar.xz /tmp/ffmpeg.tar.xz
RUN apt-get update && apt-get install -y --no-install-recommends xz-utils && \
    rm -rf /var/lib/apt/lists/* && \
    mkdir -p /tmp/ffmpeg /opt/velvet-media/bin /out/licenses && \
    tar -xJf /tmp/ffmpeg.tar.xz -C /tmp/ffmpeg --strip-components=1 && \
    case "$TARGETARCH" in \
      amd64) ffmpeg_sha=6ad8e7b802374502e927fdcf6de8019f4f24cac3c80fbfe3b41eda6f08648b55; ffprobe_sha=8c638116ac7d084ad516656e8e2541c888339a93538b8759ddcd4d766aad1601 ;; \
      arm64) ffmpeg_sha=81055f3832d40695f98af62842459e67ec52d638a402ef133fdc726f5690d89e; ffprobe_sha=cdf7721f7a2b8cdd8b783f18d367c26d484b38e2aeaa2ac99942a77b0592ca1b ;; \
      *) echo "no pinned FFmpeg for $TARGETARCH" >&2; exit 1 ;; \
    esac && \
    printf '%s  %s\n%s  %s\n' "$ffmpeg_sha" /tmp/ffmpeg/bin/ffmpeg "$ffprobe_sha" /tmp/ffmpeg/bin/ffprobe | sha256sum -c - && \
    install -m 0755 /tmp/ffmpeg/bin/ffmpeg /tmp/ffmpeg/bin/ffprobe /opt/velvet-media/bin/ && \
    cp /tmp/ffmpeg/LICENSE.txt /out/licenses/FFmpeg-COPYING.GPLv3 && \
    rm -rf /tmp/ffmpeg /tmp/ffmpeg.tar.xz

# FFmpeg's vendored license texts (media/NOTICE.md): every file must match SHA256SUMS and no
# unlisted file may be present. Installed read-only.
FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS ffmpeg-licenses
COPY media/licenses /tmp/ffmpeg-licenses
RUN cd /tmp/ffmpeg-licenses && \
    sha256sum --check --strict --quiet SHA256SUMS && \
    test "$(find . -type f ! -name SHA256SUMS | wc -l)" -eq "$(wc -l < SHA256SUMS)" && \
    rm SHA256SUMS && \
    mkdir -p /out && cp -R /tmp/ffmpeg-licenses /out/ffmpeg && \
    find /out/ffmpeg -type d -exec chmod 0555 {} + && \
    find /out/ffmpeg -type f -exec chmod 0444 {} +

# Intel's media stack from pinned upstream source (docs/intel-media-stack.md). Intel ships the
# driver and runtime for x86-64 only, so arm64 gets an empty tree.
FROM scratch AS intel-media-sources
ADD --checksum=sha256:94d0038ef92bb65b86d08f004197c56f8d81f82f9ac7a25c202a88afd653a30b \
    https://github.com/intel/gmmlib/archive/refs/tags/intel-gmmlib-22.10.2.tar.gz /gmmlib.tar.gz
ADD --checksum=sha256:eec6050b52876f229bd35e9df17cd31a06785e18e6f7990c445b584628483d67 \
    https://github.com/intel/libva/releases/download/2.24.1/libva-2.24.1.tar.bz2 /libva.tar.bz2
ADD --checksum=sha256:76f41c06cefc91d57e0b7d366b7a91b8420ec77939326491795f9fb26afca7e7 \
    https://github.com/intel/media-driver/archive/refs/tags/intel-media-26.3.5.tar.gz /media-driver.tar.gz
ADD --checksum=sha256:92867a0f8c09d81419102a61713e9f98dfd2af3fc9c91c6f4fb6d0c784c8e442 \
    https://github.com/intel/vpl-gpu-rt/archive/refs/tags/intel-onevpl-26.3.5.tar.gz /vpl-gpu-rt.tar.gz

FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS intel-media-amd64
RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential cmake ninja-build meson pkgconf python3 libdrm-dev bzip2 && \
    rm -rf /var/lib/apt/lists/*
COPY --from=intel-media-sources / /tmp/intel-media-sources/
COPY media/intel-media-stack.lock.json /tmp/intel-media-stack.lock.json
COPY media/intel-media-stack.cdx.json /tmp/intel-media-stack.cdx.json
COPY scripts/build-intel-media.sh /usr/local/bin/build-intel-media
RUN build-intel-media /tmp/intel-media-stack.lock.json /tmp/intel-media-stack.cdx.json /tmp/intel-media-sources /out

FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS intel-media-arm64
RUN mkdir /out

FROM intel-media-${TARGETARCH} AS intel-media

# Distroless, pinned by its multi-architecture index digest.
FROM gcr.io/distroless/cc-debian13@sha256:e8343d4a7da8bb210df0c3ea29de38bbadbba6c773bed0cd8bde506fca3a5c44 AS runtime-os

# The GPU runtimes FFmpeg opens and their Debian closure (scripts/runtime-rootfs.sh collect). The
# Intel tree is copied in so its libraries' Debian dependencies are collected too. Copied packages
# get Debian's current fixes on each build; distroless's own change only with its digest.
FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS runtime-libraries
ARG TARGETARCH
COPY --from=runtime-os /var/lib/dpkg/status.d /tmp/base-status.d
COPY --from=intel-media /out/ /
COPY scripts/runtime-rootfs.sh /usr/local/bin/runtime-rootfs
RUN runtime-rootfs collect /tmp/base-status.d /out

# The license directory keeps the path the server documents; the server adds its own texts there.
FROM runtime-os AS base-rootfs
COPY --from=runtime-libraries /out/ /
COPY --from=intel-media /out/ /
COPY --from=media /opt/velvet-media/bin /opt/velvet-media/bin
COPY --from=media /out/licenses /usr/share/licenses/velvet-server
# /out holds only ffmpeg/, so the directory keeps its read-only mode.
COPY --from=ffmpeg-licenses /out/ /usr/share/licenses/velvet-server/
COPY media/ffmpeg.lock.json /usr/share/velvet/ffmpeg.lock.json
COPY media/NOTICE.md /usr/share/licenses/velvet-server/NOTICE.md
COPY LICENSE /usr/share/licenses/velvet-base/AGPL-3.0-only.txt

# The rootfs has no shell, so Debian checks it at /rootfs and runs its binaries in a chroot
# (scripts/runtime-rootfs.sh check).
FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS base-check
ARG TARGETARCH
RUN apt-get update && apt-get install -y --no-install-recommends binutils jq && rm -rf /var/lib/apt/lists/*
COPY --from=base-rootfs / /rootfs
COPY scripts/runtime-rootfs.sh /usr/local/bin/runtime-rootfs
RUN runtime-rootfs check /rootfs /out && \
    for tool in ffmpeg ffprobe; do \
      printf '#!/bin/sh\nexec chroot --userspec=65532:65532 /rootfs /opt/velvet-media/bin/%s "$@"\n' "$tool" > "/usr/local/bin/$tool" && \
      chmod 0755 "/usr/local/bin/$tool"; \
    done && \
    chroot --userspec=65532:65532 /rootfs /usr/bin/nice -n 19 /usr/bin/ionice -c 3 -t /opt/velvet-media/bin/ffmpeg -hide_banner -version | \
      grep -q '^ffmpeg version '
# FFmpeg's static libva (ffmpeg.lock.json, libva f052e984: VA-API 1.25) probes
# __vaDriverInit_1_<minor> from its own minor down. Raise ffmpeg_va_minor with that libva, never
# to suit a driver.
RUN if [ "${TARGETARCH}" = amd64 ]; then \
      ffmpeg_va_minor=25 && \
      ihd=/rootfs/opt/velvet-media/dri/iHD_drv_video.so && \
      strings -a "$ihd" | grep -q -F 'Intel iHD driver for Intel(R) Gen Graphics - 26.3.5' && \
      minors=$(readelf --dyn-syms --wide "$ihd" | sed -n -E 's/.* __vaDriverInit_1_([0-9]+)(@.*)?$/\1/p') && \
      usable= && \
      for minor in $minors; do if [ "$minor" -le "$ffmpeg_va_minor" ]; then usable=$minor; fi; done && \
      { [ -n "$usable" ] || { echo "iHD exports __vaDriverInit_1_{$(echo $minors)}, none at or below FFmpeg's libva 1.$ffmpeg_va_minor" >&2; exit 1; }; } && \
      readelf --dyn-syms --wide /rootfs/opt/velvet-media/lib/libmfx-gen.so.1.2 | grep -q -E ' MFXInitialize(@|$)'; \
    fi
# Checks the shipped FFmpeg as user 65532: version, no nonfree parts (the lock's nonfreeCheck.absent)
# and what Velvet uses. Listings go to files and must exit 0, so a failing ffmpeg cannot pass an
# absence check. Both spellings and derived names (scale_npp) are checked.
RUN ffmpeg=/usr/local/bin/ffmpeg && \
    "$ffmpeg" -hide_banner -version > /tmp/ffmpeg-version && \
    "$ffmpeg" -hide_banner -buildconf > /tmp/ffmpeg-buildconf && \
    "$ffmpeg" -hide_banner -encoders > /tmp/ffmpeg-encoders && \
    "$ffmpeg" -hide_banner -decoders > /tmp/ffmpeg-decoders && \
    "$ffmpeg" -hide_banner -filters > /tmp/ffmpeg-filters && \
    "$ffmpeg" -hide_banner -bsfs > /tmp/ffmpeg-bsfs && \
    "$ffmpeg" -hide_banner -hwaccels > /tmp/ffmpeg-hwaccels && \
    "$ffmpeg" -hide_banner -devices > /tmp/ffmpeg-devices && \
    grep -q '^ffmpeg version n8.1.3-27-g8dca1586f4' /tmp/ffmpeg-version && \
    grep -q -- '--enable-gpl' /tmp/ffmpeg-buildconf && \
    grep -q -- '--disable-libfdk-aac' /tmp/ffmpeg-buildconf && \
    for flag in --enable-nonfree --enable-libfdk-aac --enable-decklink --enable-libtls --enable-libnpp --enable-cuda-nvcc; do \
      ! grep -q -- "${flag}" /tmp/ffmpeg-buildconf || exit 1; \
    done && \
    for name in libfdk_aac libfdk-aac decklink libtls libnpp cuda-nvcc cuda_nvcc; do \
      ! grep -q -i -F -- "${name}" /tmp/ffmpeg-encoders /tmp/ffmpeg-decoders /tmp/ffmpeg-filters /tmp/ffmpeg-devices /tmp/ffmpeg-hwaccels || exit 1; \
    done && \
    ! grep -q -i -E 'fdk|decklink|libtls|_npp|cuda_nvcc' /tmp/ffmpeg-encoders /tmp/ffmpeg-decoders /tmp/ffmpeg-filters /tmp/ffmpeg-devices && \
    ! grep -q 'libfdk_aac' /tmp/ffmpeg-encoders /tmp/ffmpeg-decoders && \
    grep -q ' png ' /tmp/ffmpeg-decoders && \
    grep -q ' libdav1d ' /tmp/ffmpeg-decoders && \
    grep -q ' mjpeg ' /tmp/ffmpeg-encoders && \
    grep -q ' libx264 ' /tmp/ffmpeg-encoders && \
    case "${TARGETARCH}" in \
      amd64) hwaccels="vaapi qsv cuda"; encoders="h264_vaapi h264_qsv h264_nvenc"; gpufilters="vpp_qsv scale_qsv" ;; \
      *) hwaccels="vaapi cuda"; encoders="h264_vaapi h264_nvenc h264_v4l2m2m"; gpufilters="" ;; \
    esac && \
    for filter in alimiter pan aformat scale zscale tonemap hwupload hwdownload scale_vaapi scale_cuda ${gpufilters}; do \
      grep -q " ${filter} " /tmp/ffmpeg-filters || exit 1; \
    done && \
    for bsf in dovi_rpu filter_units; do \
      grep -qx "${bsf}" /tmp/ffmpeg-bsfs || exit 1; \
    done && \
    for hwaccel in ${hwaccels}; do \
      grep -qx "${hwaccel}" /tmp/ffmpeg-hwaccels || exit 1; \
    done && \
    for encoder in ${encoders}; do \
      grep -q " ${encoder} " /tmp/ffmpeg-encoders || exit 1; \
    done && \
    rm /tmp/ffmpeg-version /tmp/ffmpeg-buildconf /tmp/ffmpeg-encoders /tmp/ffmpeg-decoders \
      /tmp/ffmpeg-filters /tmp/ffmpeg-bsfs /tmp/ffmpeg-hwaccels /tmp/ffmpeg-devices && \
    "$ffmpeg" -hide_banner -v error -f lavfi -i color=c=black:s=32x32:r=1:d=1 \
      -c:v libx264 -pix_fmt yuv420p -f mp4 /tmp/encoder-smoke.mp4 && \
    /usr/local/bin/ffprobe -v error -select_streams v:0 -show_entries stream=codec_name \
      -of default=nw=1:nk=1 /tmp/encoder-smoke.mp4 | grep -qx h264 && \
    rm /rootfs/tmp/encoder-smoke.mp4

# Copying base-check's output makes every build of this stage run its checks.
FROM base-rootfs AS velvet-base
COPY --from=base-check /out/ /

ARG VERSION=dev
ARG COMMIT=unknown
ARG BUILT_AT=unknown
LABEL org.opencontainers.image.title="Velvet Base" \
      org.opencontainers.image.description="Media and runtime base of the Velvet server image: distroless Debian 13, the pinned FFmpeg and its GPU runtimes" \
      org.opencontainers.image.source="https://github.com/Velvet-Project/velvet-base" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${COMMIT}" \
      org.opencontainers.image.created="${BUILT_AT}" \
      org.opencontainers.image.licenses="AGPL-3.0-only AND GPL-3.0-or-later"

USER 65532:65532
ENV LIBVA_DRIVERS_PATH=/opt/velvet-media/dri
