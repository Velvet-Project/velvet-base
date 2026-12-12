# velvet-base

The media and runtime base of the [Velvet](https://github.com/Velvet-Project/velvet) server image,
published as `ghcr.io/velvet-project/velvet-base`. It holds the slow, rarely changing layers (FFmpeg,
the GPU runtimes and the Intel media stack), so a server build only adds its own binaries.

> **Built with AI tools.** We use them on purpose, and so can you. A maintainer approves every
> change; you're responsible for every line you submit. We may decline any pull request. See
> [AI tools](https://github.com/Velvet-Project/velvet/blob/main/CONTRIBUTING.md#ai-tools).

## What's inside

Every architecture:

- `gcr.io/distroless/cc-debian13`, pinned by digest: glibc, libgcc, libstdc++, OpenSSL, CA
  certificates, time zones and the nonroot user 65532. No shell, package manager or coreutils.
- FFmpeg 8.1 (`/opt/velvet-media/bin/ffmpeg` and `ffprobe`): BtbN FFmpeg-Builds' static GPL build,
  pinned by SHA-256. Its lock, `media/ffmpeg.lock.json`, is installed at
  `/usr/share/velvet/ffmpeg.lock.json`.
- Mesa's VA-API drivers from Debian trixie with their library closure, linked into
  `/opt/velvet-media/dri` (`LIBVA_DRIVERS_PATH`).
- `nice` and `ionice` alone, for idle-priority frame grabs.
- License texts and notices under `/usr/share/licenses/velvet-server/`. Each copied Debian package
  keeps its copyright notice and dpkg record so scanners see it, and
  `/usr/share/velvet/runtime-packages.txt` lists them.

amd64 adds Intel's media stack built from pinned upstream source, with its lock and SBOM in
`/usr/share/velvet/` (see [`docs/intel-media-stack.md`](docs/intel-media-stack.md)). arm64 adds V4L2
M2M encoding through FFmpeg. NVIDIA's libraries and AMD's AMF runtime come from the host.

A Debian build stage checks the result: every dynamic ELF file loads through the image's own linker,
there is no shell or package manager, every copied package carries its notice, and the image's
FFmpeg, run as user 65532, matches the lock, has no nonfree parts, offers every codec, filter and
hardware path Velvet uses, and encodes and reads back an H.264 file.

The build mounts the downloaded archives and the assembled filesystem directly from their
stages. The check gets a temporary writable view for the linker cache and the encode test.
Only the cache and the dependency report are copied back into the final image.

## Tags

The publish workflow pushes one linux/amd64 and linux/arm64 index with SBOM and provenance
attestations, tagged `YYYY.MM.DD` (immutable, `.N` for a later publish the same day) and `latest`.
It publishes when the image's inputs change on `main`, weekly for Debian's security fixes, and on
demand. `scripts/scan.sh` blocks it on a fixable HIGH or CRITICAL vulnerability in the image or the
Intel stack's SBOM (exceptions in `.trivyignore.yaml`). The pinned Trivy cannot match advisories to
the SBOM yet, so check Intel's advisories by hand at each update.

The Velvet server never uses `latest`. Its `apps/server/Dockerfile` pins a dated tag by digest and
fails unless the base's FFmpeg lock matches the FFmpeg it expects.

## Building locally

```sh
docker buildx build --platform linux/arm64 --load -t velvet-base:local .
go test ./...
```

To build the server on this base, pass it from the Velvet checkout as
`--build-context velvet-base=docker-image://velvet-base:local`. `docker-container` builders need a
`type=oci,tar=false` export and `--build-context velvet-base=oci-layout://<dir>`.

## License

The Dockerfile, scripts and tests are licensed `AGPL-3.0-only` ([`LICENSE`](LICENSE)). Bundled
components keep their own licenses, recorded in [`media/NOTICE.md`](media/NOTICE.md) and shipped in
the image.
