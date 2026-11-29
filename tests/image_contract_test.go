package tests

import (
	"encoding/json"
	"regexp"
	"slices"
	"strings"
	"testing"
)

// The base is distroless: the pinned distroless image, the GPU runtimes with their whole library
// closure copied onto it, and no shell, package manager or coreutils. Nothing runs in the image
// while it is built: a Debian stage checks its root filesystem from outside, and the image copies
// that stage's output, so the checks cannot be skipped.
func TestBaseImageIsDistrolessAndChecked(t *testing.T) {
	dockerfile := string(mustRead(t, "../Dockerfile"))
	base, _ := dockerfileStage(t, dockerfile, "runtime-os")
	if !regexp.MustCompile(`^gcr\.io/distroless/cc-debian13@sha256:[0-9a-f]{64}$`).MatchString(base) {
		t.Errorf("runtime-os is %q, want gcr.io/distroless/cc-debian13 pinned by digest", base)
	}
	debian := "debian:trixie-slim@sha256:a29215f6a35e51e22adffa17f89e9d2ef06214e64a2bad10d765c46aea49f11f"
	for stage, want := range map[string]string{
		"runtime-libraries": debian,
		"base-rootfs":       "runtime-os",
		"base-check":        debian,
		"velvet-base":       "base-rootfs",
	} {
		if from, _ := dockerfileStage(t, dockerfile, stage); from != want {
			t.Errorf("stage %s is FROM %s, want %s", stage, from, want)
		}
	}
	// The published image is the last stage, so a build without --target builds it.
	if !strings.HasSuffix(strings.TrimSpace(strings.Split(dockerfile, "\nFROM ")[len(strings.Split(dockerfile, "\nFROM "))-1]), "ENV LIBVA_DRIVERS_PATH=/opt/velvet-media/dri") {
		t.Error("velvet-base is not the Dockerfile's last stage")
	}
	for _, stage := range []string{"base-rootfs", "velvet-base"} {
		_, body := dockerfileStage(t, dockerfile, stage)
		if regexp.MustCompile(`(?m)^RUN `).MatchString(body) {
			t.Errorf("stage %s runs a command, but the distroless image has no shell", stage)
		}
	}
	_, libraries := dockerfileStage(t, dockerfile, "runtime-libraries")
	_, rootfs := dockerfileStage(t, dockerfile, "base-rootfs")
	_, check := dockerfileStage(t, dockerfile, "base-check")
	_, final := dockerfileStage(t, dockerfile, "velvet-base")
	for _, fragment := range []struct{ stage, body, text string }{
		{"runtime-libraries", libraries, "COPY --from=runtime-os /var/lib/dpkg/status.d /tmp/base-status.d"},
		{"runtime-libraries", libraries, "RUN runtime-rootfs collect /tmp/base-status.d /out"},
		{"base-rootfs", rootfs, "COPY --from=runtime-libraries /out/ /"},
		{"base-rootfs", rootfs, "COPY --from=media /opt/velvet-media/bin /opt/velvet-media/bin"},
		{"base-rootfs", rootfs, "COPY media/ffmpeg.lock.json /usr/share/velvet/ffmpeg.lock.json"},
		{"base-check", check, "COPY --from=base-rootfs / /rootfs"},
		{"base-check", check, "RUN runtime-rootfs check /rootfs /out"},
		// The media contract runs the image's own FFmpeg, as the image's user.
		{"base-check", check, `exec chroot --userspec=65532:65532 /rootfs /opt/velvet-media/bin/%s`},
		{"base-check", check, "RUN ffmpeg=/usr/local/bin/ffmpeg"},
		{"base-check", check, `"$ffmpeg" -hide_banner -buildconf > /tmp/ffmpeg-buildconf`},
		{"base-check", check, "/usr/bin/nice -n 19 /usr/bin/ionice -c 3 -t /opt/velvet-media/bin/ffmpeg"},
		{"velvet-base", final, "COPY --from=base-check /out/ /"},
		{"velvet-base", final, "USER 65532:65532"},
	} {
		if !strings.Contains(fragment.body, fragment.text) {
			t.Errorf("stage %s is missing %q", fragment.stage, fragment.text)
		}
	}

	script := string(mustRead(t, "../scripts/runtime-rootfs.sh"))
	for _, required := range []string{
		// The closure: the image's own dynamic linker on every dynamic ELF file in it.
		`listing=$(chroot "$rootfs" "/$loader" --list "$path" 2>&1) || status=$?`,
		`0:*"not found"* | 0:*"cannot open"* | 0:*"error while loading"* | [1-9]*)`,
		`[ "$checked" -gt 0 ] || { echo "$0: no dynamic ELF file was checked" >&2; exit 1; }`,
		// Every library the runtimes resolve is copied with its package.
		`resolved_libraries "$root"`,
		`ldconfig -r "$rootfs"`,
		`cp "$rootfs/etc/ld.so.cache" "$out/etc/ld.so.cache"`,
		// What the image redistributes carries its notice and its record.
		`cp -L "$notice" "$out$notice"`,
		`dpkg-query --status "$package" >"$out/var/lib/dpkg/status.d/$package"`,
		`[ -f "$notice" ] || { echo "$0: $package has no $notice" >&2; exit 1; }`,
		"apt-get upgrade -y --no-install-recommends",
		// Intel's stack is built from source; Debian's GPU packages are Mesa's alone.
		`amd64) gpu="mesa-va-drivers" ;;`,
		`arm64) gpu="mesa-va-drivers" ;;`,
		"dpkg-query -W -f '${Package}=${Version}\\n' \"$package\"",
		`>"$out/usr/share/velvet/runtime-packages.txt"`,
		// LIBVA_DRIVERS_PATH is one directory: Mesa's drivers linked in, iHD beside them.
		`ln -s "$driver" "$out$built/dri/$(basename "$driver")"`,
	} {
		if !strings.Contains(script, required) {
			t.Errorf("runtime-rootfs.sh is missing %q", required)
		}
	}
	list, _, _ := strings.Cut(script[strings.Index(script, "for forbidden in ")+len("for forbidden in "):], "; do")
	refused := strings.Fields(strings.ReplaceAll(list, "\\\n", " "))
	for _, forbidden := range []string{"bin/sh", "usr/bin/sh", "usr/bin/apt", "usr/bin/apt-get", "usr/bin/dpkg", "usr/bin/busybox"} {
		if !slices.Contains(refused, forbidden) {
			t.Errorf("runtime-rootfs.sh does not refuse an image holding /%s", forbidden)
		}
	}
}

// The packaged media runtime is BtbN FFmpeg-Builds' static GPL build of FFmpeg release/8.1,
// downloaded, never compiled. The Dockerfile pins exactly the lock's per-architecture artifacts and
// binaries and checks the shipped binary against the lock's license contract.
func TestMediaRuntimeMatchesTheLock(t *testing.T) {
	contents := string(mustRead(t, "../Dockerfile"))
	var manifest struct {
		Version   string `json:"version"`
		Artifacts map[string]struct {
			URL      string `json:"url"`
			SHA256   string `json:"sha256"`
			Binaries struct {
				FFmpeg  string `json:"ffmpeg"`
				FFprobe string `json:"ffprobe"`
			} `json:"binaries"`
			StashParity any `json:"stashParity"`
		} `json:"artifacts"`
		BuildRecipe struct {
			Repository string `json:"repository"`
			Commit     string `json:"commit"`
		} `json:"buildRecipe"`
		License        string `json:"license"`
		LicenseProfile string `json:"licenseProfile"`
		Nonfree        bool   `json:"nonfree"`
		NonfreeCheck   struct {
			Absent []string `json:"absent"`
		} `json:"nonfreeCheck"`
		Libraries []struct {
			Name     string `json:"name"`
			License  string `json:"license"`
			Revision string `json:"revision"`
			Recipe   string `json:"recipe"`
		} `json:"libraries"`
	}
	if err := json.Unmarshal(mustRead(t, "../media/ffmpeg.lock.json"), &manifest); err != nil {
		t.Fatalf("decode FFmpeg lock: %v", err)
	}
	for _, architecture := range []string{"amd64", "arm64"} {
		artifact := manifest.Artifacts[architecture]
		if artifact.URL == "" || len(artifact.SHA256) != 64 {
			t.Fatalf("FFmpeg lock has no pinned %s artifact: %#v", architecture, artifact)
		}
		for _, fragment := range []string{artifact.URL, "--checksum=sha256:" + artifact.SHA256,
			"FROM scratch AS media-download-" + architecture,
			architecture + ") ffmpeg_sha=" + artifact.Binaries.FFmpeg + "; ffprobe_sha=" + artifact.Binaries.FFprobe + " ;;"} {
			if !strings.Contains(contents, fragment) {
				t.Errorf("Dockerfile diverges from FFmpeg lock: missing %s", fragment)
			}
		}
		// Stash parity is proven by the server's CI on the server image, and recorded there.
		if artifact.StashParity != nil {
			t.Errorf("%s: the base lock records Stash parity, which only the server image proves", architecture)
		}
	}
	if manifest.License != "GPL-3.0-or-later" || manifest.LicenseProfile != "gpl-compatible" || manifest.Nonfree {
		t.Errorf("FFmpeg lock license = %q/%q nonfree=%v, want GPL-3.0-or-later without nonfree parts",
			manifest.License, manifest.LicenseProfile, manifest.Nonfree)
	}
	if manifest.BuildRecipe.Repository != "https://github.com/BtbN/FFmpeg-Builds" || len(manifest.BuildRecipe.Commit) != 40 {
		t.Errorf("FFmpeg lock does not pin the build recipe: %#v", manifest.BuildRecipe)
	}
	for _, nonfree := range []string{"libfdk_aac", "decklink", "libtls", "libnpp"} {
		if !slices.Contains(manifest.NonfreeCheck.Absent, nonfree) {
			t.Errorf("FFmpeg lock does not record %s as absent", nonfree)
		}
	}
	if len(manifest.Libraries) < 50 {
		t.Fatalf("FFmpeg lock lists only %d libraries", len(manifest.Libraries))
	}
	for _, library := range manifest.Libraries {
		lower := strings.ToLower(library.Name + " " + library.Recipe)
		if strings.Contains(lower, "fdk") || strings.Contains(lower, "decklink") || strings.Contains(lower, "npp") {
			t.Errorf("FFmpeg lock lists nonfree library %q", library.Name)
		}
		if library.License == "" || library.Revision == "" {
			t.Errorf("FFmpeg lock library %q has no license or revision", library.Name)
		}
	}
	// Each listing is written to a file and must exit 0, and the build configuration and listings
	// are checked for the lock's whole absent list.
	for _, listing := range []string{"version", "buildconf", "encoders", "decoders", "filters", "hwaccels", "devices"} {
		if !strings.Contains(contents, `"$ffmpeg" -hide_banner -`+listing+` > /tmp/ffmpeg-`+listing) {
			t.Errorf("Dockerfile does not keep ffmpeg -%s in a file it checks", listing)
		}
	}
	const listingLoop = "for name in "
	start := strings.Index(contents, listingLoop)
	if start < 0 {
		t.Fatal("Dockerfile has no listing loop over the absent entries")
	}
	loop, _, _ := strings.Cut(contents[start+len(listingLoop):], "; do")
	names := strings.Fields(loop)
	for _, absent := range manifest.NonfreeCheck.Absent {
		for _, spelling := range []string{strings.ReplaceAll(absent, "_", "-"), strings.ReplaceAll(absent, "-", "_")} {
			if !slices.Contains(names, spelling) {
				t.Errorf("the listing loop does not look for %s (from absent %s)", spelling, absent)
			}
		}
	}
	for _, fragment := range []string{
		`! grep -q -i -F -- "${name}" /tmp/ffmpeg-encoders /tmp/ffmpeg-decoders /tmp/ffmpeg-filters /tmp/ffmpeg-devices /tmp/ffmpeg-hwaccels || exit 1;`,
		"for flag in --enable-nonfree --enable-libfdk-aac --enable-decklink --enable-libtls --enable-libnpp --enable-cuda-nvcc; do",
		"grep -q -- '--disable-libfdk-aac' /tmp/ffmpeg-buildconf",
		"grep -q '^ffmpeg version " + manifest.Version + "' /tmp/ffmpeg-version",
		"grep -q ' libx264 ' /tmp/ffmpeg-encoders",
		"for filter in alimiter pan aformat scale zscale tonemap hwupload hwdownload scale_vaapi scale_cuda ${gpufilters}; do",
		`amd64) hwaccels="vaapi qsv cuda"; encoders="h264_vaapi h264_qsv h264_nvenc"; gpufilters="vpp_qsv scale_qsv" ;;`,
		`*) hwaccels="vaapi cuda"; encoders="h264_vaapi h264_nvenc h264_v4l2m2m"; gpufilters="" ;;`,
		"-c:v libx264 -pix_fmt yuv420p -f mp4 /tmp/encoder-smoke.mp4",
		`printf '%s  %s\n%s  %s\n' "$ffmpeg_sha" /tmp/ffmpeg/bin/ffmpeg "$ffprobe_sha" /tmp/ffmpeg/bin/ffprobe | sha256sum -c -`,
		`*) echo "no pinned FFmpeg for $TARGETARCH" >&2; exit 1 ;;`,
		"ENV LIBVA_DRIVERS_PATH=/opt/velvet-media/dri",
	} {
		if !strings.Contains(contents, fragment) {
			t.Errorf("Dockerfile diverges from FFmpeg lock: missing %s", fragment)
		}
	}
	for _, forbidden := range []string{"AS media-build", "./configure", "LIBVA_DRIVER_NAME"} {
		if strings.Contains(contents, forbidden) {
			t.Errorf("Dockerfile still contains %q", forbidden)
		}
	}
	// A bare global ARG TARGETARCH empties it in FROM media-download-${TARGETARCH}.
	globalScope, _, _ := strings.Cut(contents, "\nFROM ")
	if strings.Contains(globalScope, "ARG TARGETARCH") {
		t.Error("Dockerfile redeclares TARGETARCH before its first FROM")
	}
}

// What the base redistributes carries its notices at the path the server documents.
func TestBaseShipsItsLicenseNotices(t *testing.T) {
	assertFileContains(t, "../LICENSE", "GNU AFFERO GENERAL PUBLIC LICENSE")
	// BtbN's static build of FFmpeg release/8.1, GPL-3.0-or-later, without nonfree parts.
	for _, text := range []string{"FFmpeg 8.1", "GPL-3.0-or-later", "fdk-aac", "5031c6f1082414e53688d39e521849905071070d"} {
		assertFileContains(t, "../media/NOTICE.md", text)
	}
	contents := string(mustRead(t, "../Dockerfile"))
	for _, required := range []string{
		`org.opencontainers.image.licenses="AGPL-3.0-only AND GPL-3.0-or-later"`,
		"cp /tmp/ffmpeg/LICENSE.txt /out/licenses/FFmpeg-COPYING.GPLv3",
		"COPY --from=media /out/licenses /usr/share/licenses/velvet-server",
		"COPY media/NOTICE.md /usr/share/licenses/velvet-server/NOTICE.md",
		"COPY LICENSE /usr/share/licenses/velvet-base/AGPL-3.0-only.txt",
	} {
		if !strings.Contains(contents, required) {
			t.Errorf("the base's license contract is missing %q", required)
		}
	}
}
