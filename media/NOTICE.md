# Packaged media runtime notice

Velvet's official container and direct-install artifacts include FFmpeg 8.1 (`ffmpeg` and
`ffprobe`, version `n8.1.3-27-g8dca1586f4`): upstream FFmpeg's `release/8.1` branch at commit
`8dca1586f4`, without patches, as built by BtbN FFmpeg-Builds for the `linux64-gpl` and
`linuxarm64-gpl` targets with the `8.1` addin. The binaries come from that project's
`autobuild-2026-10-31-12-59` release, pinned by SHA-256. Velvet does not compile or modify them.
The lock (`media/ffmpeg.lock.json` in the velvet-base repository, installed at
`/usr/share/velvet/ffmpeg.lock.json`) records the artifacts, their digests, the build recipe commit
(`5031c6f1082414e53688d39e521849905071070d`) and every library the build links.

## License

The packaged FFmpeg is configured with `--enable-gpl --enable-version3` and is distributed under
`GPL-3.0-or-later`. The GPL version 3 text is installed at
`/usr/share/licenses/velvet-server/FFmpeg-COPYING.GPLv3`. OpenSSL 3 (`Apache-2.0`) is included, which
upstream FFmpeg allows in a GPL build only with `--enable-version3`.

It contains no nonfree parts: no `--enable-nonfree`, and none of `libfdk_aac`, `decklink`, `libtls`,
`libnpp` or the CUDA `nvcc` filters. Upstream FFmpeg and the FSF treat the FDK AAC license as
incompatible with the GPL, so fdk-aac is excluded. The image build checks the shipped binary
(`-buildconf` and its codec, filter and device listings) and fails if any of this changes.

FFmpeg is statically linked with the libraries the lock lists, each under its own license, recorded
there with its source and pinned revision. They are GPL-2.0-or-later, LGPL or permissive, and all
are compatible with distribution under `GPL-3.0-or-later`.

Their license texts and copyright notices are installed read-only at
`/usr/share/licenses/velvet-server/ffmpeg/<library>/` (in the direct-install archive,
`share/licenses/ffmpeg/<library>/`). This covers FFmpeg and every lock entry linked or compiled in
from headers, including the sub-dependencies the build recipes fetch themselves and the Rust crates
rav1e and librsvg link. For each: its license, notice, copyright and patent files, a REUSE
`LICENSES/` directory, the license files of code vendored in its tree, and `AUTHORS` where its
license names its authors there, at their original paths and as they read at the pinned revision
(for a crate, the `.crate` file the lock pins by SHA-256). Build-only tools the binary does not link
ship nothing. `media/ffmpeg-licenses.lock.json` lists every file with its revision and SHA-256, and
the image build fails if any differs.

Four entries have no license file at their pinned revision, so the text they carry ships instead:
libglvnd (the license section of its `README.md`), the AviSynth+ headers (the comment that opens
`avisynth_c.h`), nv-codec-headers (the comment that opens `nvEncodeAPI.h`) and the selectors crate
(the MPL-2.0 notice that opens its `lib.rs`). The av-metrics and profiling crates are packaged
without a license file, so theirs comes from their source repository at their release commit.

libaom, rav1e and SVT-AV1 are distributed with the AOM patent license 1.0. openh264 is built from
source, so Cisco's patent license, which covers only Cisco's own binaries, does not apply to it.
libdvdcss is free software but reads CSS-protected discs, which some jurisdictions restrict.

## Corresponding source

The complete corresponding source is upstream FFmpeg at the commit above
(<https://git.ffmpeg.org/ffmpeg.git>), the BtbN FFmpeg-Builds recipe at the commit above
(<https://github.com/BtbN/FFmpeg-Builds>), and each library at the revision the lock records. Velvet
Project does not claim ownership of FFmpeg or of those libraries, and does not relicense them under
Velvet's AGPL license.

## GPU runtimes

The container image is built on Google's distroless `cc-debian13`. It also ships Debian trixie's
`mesa-va-drivers` (MIT) with every Debian package its libraries load, and the `nice` and `ionice`
programs of coreutils and util-linux. Each of these Debian packages carries its copyright notice at
`/usr/share/doc/<package>/copyright`. The copied packages and their versions are listed in
`/usr/share/velvet/runtime-packages.txt`, and their corresponding source is Debian trixie's source
package of that version. NVIDIA's CUDA, NVDEC and NVENC libraries and AMD's AMF runtime are not
shipped: they come from the host's driver.

On amd64 the image also ships Intel's media stack, built from upstream source under
`/opt/velvet-media` (`docs/intel-media-stack.md`): gmmlib 22.10.2 (MIT), libva 2.24.1 (MIT), the
iHD driver 26.3.5 in its free-kernel build (MIT and BSD-3-Clause) and the VPL GPU runtime 26.3.5
(MIT). Their license texts are installed at `/usr/share/licenses/velvet-server/intel-media/<component>/`.
Their corresponding source is each project's upstream release (<https://github.com/intel/gmmlib>,
<https://github.com/intel/libva>, <https://github.com/intel/media-driver>,
<https://github.com/intel/vpl-gpu-rt>) at the tag, commit and archive SHA-256 recorded in
`/usr/share/velvet/intel-media-stack.lock.json`. None of Intel's closed, prebuilt kernels or
libraries is built in.

## An FFmpeg you supply yourself

An operator may mount their own FFmpeg and set `VELVET_FFMPEG_PATH` and `VELVET_FFPROBE_PATH` (see
`docs/deployment.md`, "Operator-supplied FFmpeg"). Velvet does not download, bundle or redistribute
such a build. Obtaining it, and complying with its license, is the operator's responsibility. Velvet
reports it as operator-supplied (path, version, build configuration, and whether it is nonfree or
links fdk-aac). This notice, the lock and the GPL texts cover only the packaged build.

The packaged build is BtbN's rather than Jellyfin's because jellyfin-ffmpeg's GPL builds link
`libfdk_aac`, so Velvet cannot redistribute them under the GPL.
