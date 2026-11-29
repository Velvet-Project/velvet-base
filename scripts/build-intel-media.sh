#!/bin/sh
# Builds Intel's media stack from pinned upstream source (docs/intel-media-stack.md).
#
#   build-intel-media.sh <lock> <sbom> <sources> <out>
#
# <lock> and <sbom> describe the stack, <sources> holds the archives the Dockerfile ADDed (named by
# each component's "archive" field), and <out> is the tree copied onto the image. FFmpeg's oneVPL
# dispatcher searches only fixed system directories, so /usr/lib/x86_64-linux-gnu links to the
# runtime.
#
# dash has no pipefail, so a failing producer piped into a loop would pass unseen. Every list is
# written to a file first, where set -e sees the producer fail.
set -eu
export LC_ALL=C

prefix=/opt/velvet-media

fail() {
	echo "$0: $*" >&2
	exit 1
}

# One field of one component, or every component's name with no arguments.
field() {
	python3 -I -c 'import json, sys
lock = json.load(open(sys.argv[1]))
if len(sys.argv) == 2:
    print("\n".join(c["name"] for c in lock["components"]))
else:
    print(next(c for c in lock["components"] if c["name"] == sys.argv[2])[sys.argv[3]])' "$lock" "$@"
}

# One component's license files as sha256sum --check lines.
licence_sums() {
	python3 -I -c 'import json, sys
lock = json.load(open(sys.argv[1]))
component = next(c for c in lock["components"] if c["name"] == sys.argv[2])
for entry in component["licenseFiles"]:
    print(entry["sha256"] + "  " + entry["path"])' "$lock" "$1"
}

# install_licences <name> <source tree> <destination>: verify against the lock, keep paths.
install_licences() {
	sums=$work/$1.licences
	licence_sums "$1" >"$sums"
	[ -s "$sums" ] || fail "the lock lists no license file for $1"
	(cd "$2" && sha256sum --check --strict --quiet) <"$sums" || fail "$1's license files differ from the lock"
	while read -r _ path; do
		mkdir -p "$3/$(dirname "$path")"
		cp "$2/$path" "$3/$path"
	done <"$sums"
}

# copy_libraries <from> <to>: versioned shared libraries and VPL's encode tools only.
copy_libraries() {
	(cd "$1" && find . \( -name '*.so.*' -o -path './libmfx-gen/*.so' \) \( -type f -o -type l \)) >"$work/libraries.found"
	sort "$work/libraries.found" >"$work/libraries"
	[ -s "$work/libraries" ] || fail "$1 holds no shared library"
	while IFS= read -r library; do
		install -d "$2/$(dirname "$library")"
		cp -a "$1/$library" "$2/$library"
	done <"$work/libraries"
}

check_stripped() {
	problems=0
	while IFS= read -r library; do
		readelf --section-headers --wide "$library" >"$work/sections" || fail "readelf cannot read $library"
		if grep -q -E ' \.(debug_|symtab )' "$work/sections"; then
			echo "$0: $library ships unstripped" >&2
			problems=1
		fi
	done <"$1"
	[ "$problems" = 0 ] || exit 1
}

# check_hardened <list>: full RELRO (GNU_RELRO and BIND_NOW or NOW), so the GOT is read-only
# after relocation.
check_hardened() {
	problems=0
	while IFS= read -r library; do
		readelf --program-headers --wide "$library" >"$work/segments" || fail "readelf cannot read $library"
		readelf --dynamic --wide "$library" >"$work/dynamic" || fail "readelf cannot read $library"
		grep -q -w GNU_RELRO "$work/segments" || {
			echo "$0: $library has no GNU_RELRO segment (not linked with -z relro)" >&2
			problems=1
		}
		grep -q -E '\(FLAGS\).*BIND_NOW|\(FLAGS_1\).*[[:space:]]NOW' "$work/dynamic" || {
			echo "$0: $library is not BIND_NOW (not linked with -z now)" >&2
			problems=1
		}
	done <"$1"
	[ "$problems" = 0 ] || exit 1
}

# check_fortify_imports <list>: each library imports a glibc __*_chk function. This corroborates
# fortify only where the compiler emits checked calls and cannot tell its level, so
# check_compile_flags is the main check.
check_fortify_imports() {
	problems=0
	while IFS= read -r library; do
		readelf --dyn-syms --wide "$library" >"$work/symbols" || fail "readelf cannot read $library"
		grep -q -E ' UND __[A-Za-z0-9_]+_chk(@|$)' "$work/symbols" || {
			echo "$0: $library imports no fortified glibc function (_FORTIFY_SOURCE did not take effect)" >&2
			problems=1
		}
	done <"$1"
	[ "$problems" = 0 ] || exit 1
}

# check_compile_flags <build directory> <level>: every C and C++ command in compile_commands.json
# must end up with _FORTIFY_SOURCE at <level>, optimization above -O0 (fortify needs it) and a
# strong or all stack protector. The last option wins, as for the compiler, so a project's later
# flags cannot weaken Debian's.
check_compile_flags() {
	python3 -I - "$1/compile_commands.json" "$2" <<'EOF' || fail "$1 compiled without Debian's hardening flags"
import json, shlex, sys

path, level = sys.argv[1], sys.argv[2]
protectors = {"-fstack-protector", "-fstack-protector-strong", "-fstack-protector-all", "-fno-stack-protector", "-fstack-protector-explicit"}
counts = {}
bad = []
for entry in json.load(open(path)):
    if not entry["file"].endswith((".c", ".cc", ".cpp", ".cxx")):
        continue
    arguments = entry.get("arguments") or shlex.split(entry["command"])
    fortify = optimisation = protector = None
    for argument in arguments:
        for option in argument[4:].split(",") if argument.startswith("-Wp,") else [argument]:
            if option.startswith("-D_FORTIFY_SOURCE"):
                fortify = option.partition("=")[2] or "1"
            elif option == "-U_FORTIFY_SOURCE":
                fortify = None
        if argument in protectors:
            protector = argument
        elif argument.startswith("-O"):
            optimisation = argument
    counts[protector] = counts.get(protector, 0) + 1
    if fortify != level or optimisation in (None, "-O0") or protector not in ("-fstack-protector-strong", "-fstack-protector-all"):
        bad.append("%s: _FORTIFY_SOURCE=%s, %s, %s" % (entry["file"], fortify, optimisation, protector))
if not counts:
    sys.exit("%s: no C or C++ compile command" % path)
for line in bad[:20]:
    print(line, file=sys.stderr)
if bad:
    sys.exit("%s: %d compile commands lack _FORTIFY_SOURCE=%s, optimization or a strong stack protector" % (path, len(bad), level))
print("%s: %d compile commands with _FORTIFY_SOURCE=%s (%s)" % (path, sum(counts.values()), level,
      ", ".join("%s: %d" % (k, v) for k, v in sorted(counts.items()))))
EOF
}

# check_sbom <lock> <sbom>: the SBOM and the lock must agree exactly.
check_sbom() {
	python3 -I - "$1" "$2" <<'EOF' || fail "$2 does not match $1"
import json, sys

lock = json.load(open(sys.argv[1]))
sbom = json.load(open(sys.argv[2]))
if sbom.get("bomFormat") != "CycloneDX":
    sys.exit("not a CycloneDX document")
want = {}
for c in lock["components"]:
    repository = c["repository"].removeprefix("https://github.com/")
    want["pkg:github/%s@%s" % (repository, c["tag"])] = (c["name"], c["version"], c["commit"], c["url"], c["sha256"], c["license"])
got = {}
for c in sbom.get("components", []):
    distribution = [r for r in c.get("externalReferences", []) if r.get("type") == "distribution"]
    sha = [h["content"] for r in distribution for h in r.get("hashes", []) if h.get("alg") == "SHA-256"]
    commits = [commit["uid"] for commit in c.get("pedigree", {}).get("commits", [])]
    licences = ",".join(l.get("expression") or l.get("license", {}).get("id", "") for l in c.get("licenses", []))
    got[c.get("purl")] = (c.get("name"), c.get("version"), ",".join(commits), distribution[0]["url"] if distribution else None, ",".join(sha), licences)
if got != want:
    sys.exit("lock %s, SBOM %s" % (sorted(want.items()), sorted(got.items())))
EOF
}

# cmake_build <component> <option>...: CMake ignores CPPFLAGS, so they are appended to CFLAGS and
# CXXFLAGS to keep Debian's fortify level.
cmake_build() {
	name=$1
	shift
	CFLAGS="$CFLAGS $CPPFLAGS" CXXFLAGS="$CXXFLAGS $CPPFLAGS" \
		cmake -S "$work/$name" -B "$work/$name/build" -G Ninja \
		-DCMAKE_BUILD_TYPE=Release \
		-DCMAKE_INSTALL_PREFIX="$prefix" \
		-DCMAKE_INSTALL_LIBDIR=lib \
		-DCMAKE_INSTALL_RPATH="$prefix/lib" \
		-DCMAKE_EXPORT_COMPILE_COMMANDS=ON \
		-DCMAKE_SHARED_LINKER_FLAGS="$LDFLAGS" \
		-DCMAKE_MODULE_LINKER_FLAGS="$LDFLAGS" \
		-DCMAKE_EXE_LINKER_FLAGS="$LDFLAGS" \
		"$@"
	cmake --build "$work/$name/build" --parallel "$jobs"
	check_compile_flags "$work/$name/build" "$fortify"
	cmake --install "$work/$name/build" --strip
}

main() {
	[ "$#" -eq 4 ] || { echo "usage: $0 <lock> <sbom> <sources> <out>" >&2; exit 2; }
	lock=$1 sbom=$2 sources=$3 out=$4
	jobs=$(nproc)

	# Debian's flags without debug info (the image ships no -dbgsym), plus bindnow: full RELRO
	# needs -z now, and Debian's default gives only -z relro.
	export DEB_BUILD_MAINT_OPTIONS=hardening=+bindnow
	export DEB_CFLAGS_MAINT_STRIP=-g DEB_CXXFLAGS_MAINT_STRIP=-g
	CFLAGS=$(dpkg-buildflags --get CFLAGS)
	CXXFLAGS=$(dpkg-buildflags --get CXXFLAGS)
	CPPFLAGS=$(dpkg-buildflags --get CPPFLAGS)
	LDFLAGS="$(dpkg-buildflags --get LDFLAGS) -Wl,-rpath,$prefix/lib"
	PKG_CONFIG_PATH=$prefix/lib/pkgconfig
	export CFLAGS CXXFLAGS CPPFLAGS LDFLAGS PKG_CONFIG_PATH
	fortify=$(printf '%s\n' "$CPPFLAGS" | sed -n 's/.*-D_FORTIFY_SOURCE=\([0-9]\).*/\1/p')
	[ -n "$fortify" ] || fail "dpkg-buildflags sets no _FORTIFY_SOURCE level in CPPFLAGS ($CPPFLAGS)"
	case "$LDFLAGS" in *-z,relro*-z,now* | *-z,now*-z,relro*) ;; *) fail "dpkg-buildflags' LDFLAGS lack -z,relro and -z,now ($LDFLAGS)" ;; esac

	work=$(mktemp -d)
	check_sbom "$lock" "$sbom"
	field >"$work/components"
	[ -s "$work/components" ] || fail "the lock names no component"
	licences=$out/usr/share/licenses/velvet-server/intel-media
	while IFS= read -r name; do
		archive=$(field "$name" archive)
		mkdir -p "$work/$name"
		tar -xf "$sources/$archive" -C "$work/$name" --strip-components=1
		install_licences "$name" "$work/$name" "$licences/$name"
		sed "s|  |  $name/|" "$work/$name.licences" >>"$work/SHA256SUMS"
	done <"$work/components"

	# gmmlib's Linux.cmake adds a plain -fstack-protector after Debian's flags, and the last one
	# wins. Rewrite its two exact lines and fail if upstream moves them.
	gmm_flags=$work/gmmlib/Source/GmmLib/Linux.cmake
	hits=$(grep -c '^[[:space:]]*-fstack-protector$' "$gmm_flags") || hits=0
	[ "$hits" -eq 2 ] || fail "gmmlib's stack protector moved: expected two exact -fstack-protector lines in $gmm_flags, found $hits"
	sed -i -E 's/^([[:space:]]*)-fstack-protector$/\1-fstack-protector-strong/' "$gmm_flags"
	cmake_build gmmlib -DRUN_TEST_SUITE=OFF

	meson setup "$work/libva/build" "$work/libva" \
		--prefix="$prefix" --libdir=lib --buildtype=release \
		-Ddriverdir="$prefix/dri" -Ddisable_drm=false \
		-Dwith_x11=no -Dwith_glx=no -Dwith_wayland=no -Dwith_win32=no -Denable_docs=false
	meson compile -C "$work/libva/build" -j "$jobs"
	check_compile_flags "$work/libva/build" "$fortify"
	meson install -C "$work/libva/build" --strip

	# Free kernels only. MEDIA_BUILD_HARDENING=OFF stops the driver adding a weaker protector and a
	# fixed fortify level after Debian's flags.
	cmake_build media-driver \
		-DENABLE_KERNELS=ON \
		-DENABLE_NONFREE_KERNELS=OFF \
		-DBUILD_KERNELS=OFF \
		-DBUILD_CMRTLIB=OFF \
		-DENABLE_PRODUCTION_KMD=OFF \
		-DINSTALL_DRIVER_SYSCONF=OFF \
		-DMEDIA_RUN_TEST_SUITE=OFF \
		-DMEDIA_BUILD_FATAL_WARNINGS=OFF \
		-DMEDIA_BUILD_HARDENING=OFF \
		-DLIBVA_DRIVERS_PATH="$prefix/dri" \
		-DARCH=64

	cmake_build vpl-gpu-rt \
		-DBUILD_RUNTIME=ON \
		-DBUILD_TESTS=OFF \
		-DBUILD_TOOLS=OFF \
		-DBUILD_TUTORIALS=OFF \
		-DMFX_ENABLE_AENC=OFF \
		-DENABLE_OPENCL=OFF

	install -d "$out$prefix/lib" "$out$prefix/dri"
	cp -a "$prefix/dri/iHD_drv_video.so" "$out$prefix/dri/"
	copy_libraries "$prefix/lib" "$out$prefix/lib"
	find "$out$prefix" -type f -name '*.so*' >"$work/shipped"
	[ -s "$work/shipped" ] || fail "nothing to ship in $out$prefix"
	# As dh_strip does; CMake's install --strip misses some targets.
	while IFS= read -r library; do
		strip --strip-unneeded --remove-section=.comment --remove-section=.note "$library"
	done <"$work/shipped"
	check_stripped "$work/shipped"
	check_hardened "$work/shipped"
	# gmmlib, libva-drm and the encode tools import no checked functions even with fortify;
	# check_compile_flags covers them.
	for library in dri/iHD_drv_video.so lib/libva.so.2 lib/libmfx-gen.so.1.2; do
		readlink -f "$out$prefix/$library"
	done >"$work/fortified"
	check_fortify_imports "$work/fortified"
	for required in libigdgmm.so.12 libva.so.2 libva-drm.so.2 libmfx-gen.so.1.2; do
		[ -e "$out$prefix/lib/$required" ] || fail "the build installed no $required"
	done
	find "$out$prefix" -name '*.a' -o -name '*.la' >"$work/static"
	[ ! -s "$work/static" ] || fail "static libraries would ship: $(tr '\n' ' ' <"$work/static")"
	# Free kernels only, and VPL's optional AENC stays off.
	grep -qx 'ENABLE_NONFREE_KERNELS:BOOL=OFF' "$work/media-driver/build/CMakeCache.txt" ||
		fail "the iHD driver was not configured without its non-free kernels"
	grep -qx 'MFX_ENABLE_AENC:BOOL=OFF' "$work/vpl-gpu-rt/build/CMakeCache.txt" ||
		fail "the VPL runtime was configured with AENC"
	install -d "$out/etc/ld.so.conf.d" "$out/usr/lib/x86_64-linux-gnu" "$out/usr/share/velvet"
	echo "$prefix/lib" >"$out/etc/ld.so.conf.d/velvet-media.conf"
	ln -s "$prefix/lib/libmfx-gen.so.1.2" "$out/usr/lib/x86_64-linux-gnu/libmfx-gen.so.1.2"
	# The runtime loads its encode tools from libmfx-gen/ beside the link it was opened by.
	[ -f "$prefix/lib/libmfx-gen/enctools.so" ] || fail "the build installed no enctools.so"
	ln -s "$prefix/lib/libmfx-gen" "$out/usr/lib/x86_64-linux-gnu/libmfx-gen"
	cp "$lock" "$out/usr/share/velvet/intel-media-stack.lock.json"
	cp "$sbom" "$out/usr/share/velvet/intel-media-stack.cdx.json"
	cp "$work/SHA256SUMS" "$licences/SHA256SUMS"
	(cd "$licences" && sha256sum --check --strict --quiet SHA256SUMS) || fail "the installed license texts differ from the lock"
	find "$licences" -type d -exec chmod 0555 {} +
	find "$licences" -type f -exec chmod 0444 {} +
	rm -rf "$work"
	echo "build-intel-media: $(field | tr '\n' ' ')built into $prefix"
}

# Lets the contract tests source the functions without running the build.
[ "${BUILD_INTEL_MEDIA_FUNCTIONS_ONLY:-}" = 1 ] || main "$@"
