# Intel media stack in the base image

On amd64 the base builds Intel's VA-API and QSV userspace from pinned upstream source instead of
taking Debian trixie's packages. Debian's driver (`intel-media-va-driver` 25.2.3) can hang on i915
HEVC decode, and Debian 13 keeps the 25.2 driver for its whole life. The stack below is Intel's
2026Q3 release.

The record is [`media/intel-media-stack.lock.json`](../media/intel-media-stack.lock.json). The
Dockerfile's `intel-media-sources` stage pins each archive by SHA-256 (`ADD --checksum`).
[`scripts/build-intel-media.sh`](../scripts/build-intel-media.sh) builds them on Debian trixie in
the `intel-media-amd64` stage. `tests/intel_media_stack_contract_test.go` keeps the three in step.

## Licenses

Every component is MIT, or MIT with BSD-3-Clause portions. Redistribution requires the copyright
notices and license texts. The build copies them from the verified source archives to
`/usr/share/licenses/velvet-server/intel-media/<component>/` and checks each against the SHA-256 in
the lock, so a changed license fails the build. `runtime-rootfs.sh check` verifies them again in the
final image.

| Component | Version | Upstream | Archive SHA-256 | License |
|---|---|---|---|---|
| gmmlib | `intel-gmmlib-22.10.2` (733c91a1) | <https://github.com/intel/gmmlib> | `94d0038ef92bb65b86d08f004197c56f8d81f82f9ac7a25c202a88afd653a30b` | MIT (`LICENSE.md`, also covering the bundled spdlog and sse2neon notes) |
| libva | `2.24.1` (710eb465) | <https://github.com/intel/libva> | `eec6050b52876f229bd35e9df17cd31a06785e18e6f7990c445b584628483d67` | MIT (`COPYING`) |
| media-driver (iHD) | `intel-media-26.3.5` (1b5e6626) | <https://github.com/intel/media-driver> | `76f41c06cefc91d57e0b7d366b7a91b8420ec77939326491795f9fb26afca7e7` | MIT AND BSD-3-Clause (`LICENSE.md`, `third-party-programs.txt`, `media_driver/media_libvpx.LICENSE`), free-kernel build only (below) |
| vpl-gpu-rt | `intel-onevpl-26.3.5` (6fccf760) | <https://github.com/intel/vpl-gpu-rt> | `92867a0f8c09d81419102a61713e9f98dfd2af3fc9c91c6f4fb6d0c784c8e442` | MIT (`LICENSE`) |

libvpl is not built. FFmpeg statically links the oneVPL dispatcher (`media/ffmpeg.lock.json`,
libvpl at 674d015b, MIT), and its notice ships with FFmpeg's. The image adds only the GPU runtime
the dispatcher opens.

The archives are libva's release tarball and GitHub tag archives for the other three, fetched from
upstream at build time. Nothing is mirrored. The corresponding source is the upstream tag and commit
above.

### media-driver: free kernels only

`ENABLE_NONFREE_KERNELS` (on by default upstream) adds Intel's closed EU kernels: prebuilt GPU
binaries compiled in as C arrays, with no source. Their MIT header allows redistribution, but they
cannot be rebuilt, so Debian ships them in `non-free` as `intel-media-va-driver-non-free`. The image
uses the Free Kernel Build that Debian ships in main. The build fails unless CMake recorded
`ENABLE_NONFREE_KERNELS:BOOL=OFF`, and it uses the open kernels already in the source
(`BUILD_KERNELS=OFF`).

Fixed-function decode (every codec, including 8- and 10-bit HEVC) and low-power VDEnc encode are the
same in both builds. Velvet GPU-encodes only H.264 (`h264_vaapi`, `h264_qsv`, low-power first).
Other encodes and HDR tone mapping run on the CPU. GPU scaling on Broadwell to Kaby Lake needs the
non-free kernels, so Velvet's per-device probe falls back to CPU scaling there.

### vpl-gpu-rt

The runtime builds without OpenCL, tools, tests or the optional AENC extension
(`-DMFX_ENABLE_AENC=OFF`, which the build checks). Its media kernels ship with their CM source, as in
Debian's `libmfx-gen1.2`. The tree also holds a prebuilt `contrib/aenc/libaenc.a`, but no build file
references it, so nothing prebuilt is linked.

## Build hardening

Every component builds with Debian trixie's `dpkg-buildflags`, plus `hardening=+bindnow`, because
full RELRO needs `-z now` and Debian's default gives only `-z relro`. CMake never reads `CPPFLAGS`, so
the script appends them to `CFLAGS` and `CXXFLAGS` for gmmlib, the driver and the VPL runtime. libva
builds with Meson, which reads `CPPFLAGS` itself. The driver builds with `MEDIA_BUILD_HARDENING=OFF`:
that option adds a plain `-fstack-protector` and a fixed `-D_FORTIFY_SOURCE=2` after Debian's flags,
which would override them.

The build fails unless the flags took effect:
- **Compile commands.** Every C and C++ command in `compile_commands.json` must end with
  `_FORTIFY_SOURCE` at Debian's level, an optimization level above `-O0` and
  `-fstack-protector-strong` or `-fstack-protector-all`. The last option wins, as for the compiler.
- **RELRO.** Every shipped library has a `GNU_RELRO` segment and is `BIND_NOW`.
- **Fortified imports.** The driver, libva and the VPL runtime each import a glibc `__*_chk`
  function. gmmlib, libva-drm and the encode tools import none even with the flag, so their compile
  commands are the evidence.
- **Stripping.** No shipped library keeps debug sections or a symbol table.

gmmlib's CMake (`Source/GmmLib/Linux.cmake`) adds a plain `-fstack-protector` after Debian's flags,
and no option turns it off. The build rewrites its two exact `-fstack-protector` lines to
`-fstack-protector-strong` and fails if upstream moves them.

## Vulnerability tracking (SBOM)

Trivy's image scan cannot see the four components: they are neither Debian packages nor language
artifacts. [`media/intel-media-stack.cdx.json`](../media/intel-media-stack.cdx.json) is a CycloneDX
1.5 SBOM generated from the lock, with a `pkg:github/intel/<repo>@<tag>` purl, the pinned commit and
the source archive's SHA-256 for each component. The build checks it against the lock and ships it
at `/usr/share/velvet/intel-media-stack.cdx.json`. It sits outside the license directory because the
direct-install archive copies that directory but ships none of these libraries.

`TestIntelMediaSBOMMatchesTheLock` fails if the SBOM and the lock disagree. To regenerate it, run
`VELVET_UPDATE_INTEL_MEDIA_SBOM=1 go test -run TestIntelMediaSBOMMatchesTheLock ./tests/`.

`scripts/scan.sh` scans the SBOM with the image's rule and exceptions. Trivy 0.69.3 has no advisory
source for `pkg:github` purls and does no CPE matching, so this scan cannot fail yet. The SBOM is
there for scanners that can match it. Until then, check Intel's security advisories and the upstream
releases at each update.

## What the image ships, per vendor

| Vendor | In the image | From the host or container runtime |
|---|---|---|
| Intel (amd64) | iHD 26.3.5 at `/opt/velvet-media/dri/iHD_drv_video.so`; gmmlib, libva (DRM) and the VPL runtime in `/opt/velvet-media/lib`; FFmpeg's own static libva and oneVPL dispatcher | i915 or xe kernel driver and render node (`--device`, `--group-add <render gid>`) |
| AMD | Debian trixie's `mesa-va-drivers` (radeonsi, also r600, nouveau, virtio-gpu, d3d12) with LLVM and libdrm | amdgpu kernel driver and render node; AMF from the host |
| NVIDIA | nothing of NVIDIA's: FFmpeg's NVDEC/NVENC/CUDA support comes from nv-codec-headers | `libcuda`, `libnvcuvid`, `libnvidia-encode` from the host driver, injected by the NVIDIA Container Toolkit |
| ARM (arm64) | Mesa VA drivers; v4l2m2m is in FFmpeg | the kernel's V4L2 M2M devices |

Intel GPUs older than Broadwell need the i965 driver, which is not shipped, so they use software.
Intel ships neither driver nor runtime for arm64, so the `intel-media-arm64` stage is empty.

### Driver search path

`LIBVA_DRIVERS_PATH=/opt/velvet-media/dri` holds the source-built `iHD_drv_video.so` on amd64 and a
link to each Mesa driver in Debian's `/usr/lib/<triplet>/dri`. FFmpeg's static libva and the shipped
libva both search it. The image sets no `LIBVA_DRIVER_NAME`: libva picks each render node's driver
from its kernel driver (i915 or xe: iHD; amdgpu: radeonsi), so an AMD host never loads iHD.
Operators can still set it.

The built libraries carry a RUNPATH to `/opt/velvet-media/lib`, and
`/etc/ld.so.conf.d/velvet-media.conf` adds them to the linker cache. FFmpeg's oneVPL dispatcher
searches only fixed system directories, so `/usr/lib/x86_64-linux-gnu/libmfx-gen.so.1.2` links to the
built runtime. Mesa needs no libva, and iHD needs only gmmlib and libstdc++, so no Debian libva ships.
`runtime-rootfs.sh check` fails if this layout is incomplete, if a second iHD driver is present, or
if one of Debian's Intel media packages would ship beside the built stack.

### NVIDIA

The NVIDIA Container Toolkit, in its legacy hook and CDI modes, bind-mounts the host driver's
libraries into `/usr/lib/x86_64-linux-gnu` and refreshes the linker cache with the host's
`ldconfig`. Neither step needs a shell or `ldconfig` in the image:
- The image ships `/etc/ld.so.conf` (`include /etc/ld.so.conf.d/*.conf`), which distroless leaves
  out, so a rebuilt cache keeps both the toolkit's entries and `velvet-media.conf`.
- `/usr/lib/x86_64-linux-gnu` is on glibc's built-in search path, so `libcuda.so.1` and the rest
  resolve even if the toolkit cannot rewrite the cache on a read-only root filesystem.
- The Intel libraries resolve through their RUNPATH and the `/usr/lib/x86_64-linux-gnu` link, so a
  rewritten cache cannot lose them.

Verify on an NVIDIA host through the server's `/api/v1/system/media-capabilities`.

## Updating

Version bumps are manual. Take one Intel quarterly release at a time: media-driver's release notes
name the gmmlib and libva it was built against, and vpl-gpu-rt's name the driver.
1. Update the lock (version, tag, commit, URL, archive SHA-256, license files with their SHA-256).
2. Update the `ADD --checksum` lines in `intel-media-sources`.
3. Regenerate the SBOM (above).
4. Update the driver version `base-check` greps for, and the table above.
5. Check the new driver still exports a `__vaDriverInit_1_<minor>` at or below FFmpeg's libva
   (`ffmpeg_va_minor` in `base-check`; the build fails otherwise).
6. Check Intel's security advisories for the components.
7. Run `go test ./...` and an amd64 image build, then Velvet's `scripts/media/hw-smoke.sh` on an
   Intel host with a server image built on the new base:

   ```sh
   scripts/media/hw-smoke.sh --device /dev/dri/renderD128 velvet-server:<tag> hevc-8bit.mkv hevc-10bit.mkv
   ```

BuildKit caches the driver build, most of the amd64 build time, until the lock, the script or the
Debian base changes.
