# velvet-base

The media and runtime base of the [Velvet](https://github.com/Velvet-Project/velvet) server image,
published as `ghcr.io/velvet-project/velvet-base`. It holds the slow, rarely changing layers (FFmpeg,
the GPU runtimes and the Intel media stack built from source), so a server build only adds its own
binaries on top.

> **Built with AI tools.** Velvet is developed with AI coding tools, openly and on purpose. We
> don't avoid them, and contributors are welcome to use them too. People direct the work and stand
> behind it: a maintainer approves every change before it's merged, and whoever submits a change is
> responsible for every line. We may decline any pull request. See
> [AI tools](https://github.com/Velvet-Project/velvet/blob/main/CONTRIBUTING.md#ai-tools).

## What's inside

Every architecture:

- `gcr.io/distroless/cc-debian13`, pinned by digest: glibc, libgcc, libstdc++, OpenSSL, CA
  certificates, time zones and the nonroot user 65532. No shell, package manager or coreutils.
- FFmpeg 8.1 (`/opt/velvet-media/bin/ffmpeg` and `ffprobe`): BtbN FFmpeg-Builds' static GPL build,
  downloaded and pinned by SHA-256, never compiled here. Its lock is `media/ffmpeg.lock.json`,
  installed at `/usr/share/velvet/ffmpeg.lock.json`.
- Mesa's VA-API drivers from Debian trixie (AMD radeonsi, nouveau, virtio-gpu) with their whole
  library closure, linked into `/opt/velvet-media/dri` (`LIBVA_DRIVERS_PATH`).
- `nice` and `ionice` alone, for idle-priority frame grabs.
- License texts and notices under `/usr/share/licenses/velvet-server/` (FFmpeg and every library it
  links, `NOTICE.md`), each copied Debian package's copyright notice under `/usr/share/doc/`, its
  dpkg record under `/var/lib/dpkg/status.d/` (so scanners see it), and the package list in
  `/usr/share/velvet/runtime-packages.txt`.

amd64 adds Intel's media stack built from pinned upstream source (gmmlib, libva, the iHD driver in
its free-kernel build and the VPL GPU runtime; see [`docs/intel-media-stack.md`](docs/intel-media-stack.md)),
with its lock and CycloneDX SBOM in `/usr/share/velvet/`. arm64 adds V4L2 M2M encoding through FFmpeg.

NVIDIA's CUDA, NVDEC and NVENC libraries and AMD's AMF runtime come from the host's driver at run
time; none of them ship here.

The build checks the result from a Debian stage: every dynamic ELF file loads through the image's own
dynamic linker, the image holds no shell or package manager, every copied package carries its
notice, and the image's FFmpeg (run as user 65532) matches the lock, has no nonfree parts, offers
every codec, filter and hardware path Velvet uses, and encodes and reads back an H.264 file.

## Tags

The publish workflow pushes one multi-architecture index (linux/amd64 and linux/arm64) with SBOM
and provenance attestations:

- `YYYY.MM.DD`, immutable, with `.N` appended for a later publish the same day;
- `latest`, which moves.

It publishes when the image's inputs change on `main`, weekly for Debian's security fixes, and on
demand. A fixable HIGH or CRITICAL vulnerability in the image or the Intel stack's SBOM blocks it
(`scripts/scan.sh`, exceptions in `.trivyignore.yaml`). The pinned Trivy cannot match advisories to
the SBOM yet, so check Intel's advisories by hand at each update.

The Velvet server never uses `latest`: `apps/server/Dockerfile` pins a dated tag by its index
digest, and its build fails unless the base's `/usr/share/velvet/ffmpeg.lock.json` matches the
FFmpeg the server expects. Moving the server to a new base is a reviewed change in that repository.

## Building locally

```sh
docker buildx build --platform linux/arm64 --load -t velvet-base:local .
go test ./...
```

To build the server on a local base, pass it as a named context from the Velvet checkout:
`--build-context velvet-base=docker-image://velvet-base:local` (or `oci-layout://<dir>` for a
`type=oci,tar=false` export, which `docker-container` builders need).

## License

The Dockerfile, scripts and tests are licensed `AGPL-3.0-only` ([`LICENSE`](LICENSE)). FFmpeg, the
libraries it links, the Debian packages and Intel's media stack keep their own licenses, recorded in
[`media/NOTICE.md`](media/NOTICE.md) and shipped in the image.
