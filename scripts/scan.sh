#!/bin/sh
# The publish vulnerability gate: fails on any fixable HIGH or CRITICAL vulnerability in the base
# image or in the Intel media stack's SBOM (its libraries are neither Debian packages nor language
# artifacts, so the image scan cannot see them), with the exceptions in .trivyignore.yaml. The
# pinned Trivy cannot match advisories to the SBOM's pkg:github purls yet.
#
#   scripts/scan.sh <image archive>
#
# The archive is an OCI layout tarball (buildx type=oci) or a `docker image save` tarball. Trivy is
# scripts/trivy.sh's pinned, checksum-verified release; its database is fetched each run. Exit 0
# when clean, 1 on a finding or an exception it does not accept, 2 on bad usage, 3 when Trivy could
# not run: a scan that did not run never passes. Runs in CI's Debian job container (GNU date).
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
if [ "$#" -ne 1 ] || [ ! -f "$1" ]; then
	echo "usage: $0 <image archive>" >&2
	exit 2
fi
archive=$(CDPATH='' cd -- "$(dirname -- "$1")" && pwd -P)/$(basename -- "$1")
cd "$root"

# Each exception names one CVE or GHSA, says why, and expires within 60 days (VELVET_TODAY tests).
today=${VELVET_TODAY:-$(date -u +%F)}
limit=$(date -u -d "$today + 60 days" +%F)
if ! awk -v today="$today" -v limit="$limit" '
	function flush() {
		if (id == "") return
		if (id !~ /^(CVE-[0-9][0-9][0-9][0-9]-[0-9]+|GHSA(-[23456789cfghjmpqrvwx][23456789cfghjmpqrvwx][23456789cfghjmpqrvwx][23456789cfghjmpqrvwx])+)$/) { print "scan: exception " id " is not one CVE or GHSA" > "/dev/stderr"; bad = 1 }
		if (expires == "" || expires < today || expires > limit) { print "scan: exception " id " expires " (expires == "" ? "never" : expires) ", want " today " to " limit > "/dev/stderr"; bad = 1 }
		if (!statement) { print "scan: exception " id " has no statement" > "/dev/stderr"; bad = 1 }
		id = ""
	}
	/^  - id: / { flush(); id = $3; expires = ""; statement = 0; next }
	/^    expired_at: / { expires = $2; next }
	/^    statement: / { statement = 1; next }
	/^    paths:/ { print "scan: exception " id " is limited by path, which the gate does not accept" > "/dev/stderr"; bad = 1 }
	END { flush(); exit bad }
' .trivyignore.yaml; then
	echo "scan: FAILED: an exception in .trivyignore.yaml is not one the gate accepts" >&2
	exit 1
fi

db_cache=${XDG_CACHE_HOME:-$HOME/.cache}/trivy
trivy() { sh scripts/trivy.sh "$@"; }
if ! trivy --version >/dev/null; then
	echo "scan: DID NOT RUN: could not fetch the pinned Trivy release" >&2
	exit 3
fi
if ! trivy image --cache-dir "$db_cache" --download-db-only --skip-version-check --no-progress; then
	echo "scan: DID NOT RUN: could not download Trivy's vulnerability database" >&2
	exit 3
fi

# Only fixable HIGH and CRITICAL findings fail; Trivy exits 2 for them, so any other non-zero
# exit is Trivy failing to scan.
found='' broken=''
scan() {
	label=$1
	shift
	echo "== $label"
	result=0
	trivy "$@" --cache-dir "$db_cache" --skip-db-update --skip-version-check --no-progress --scanners vuln \
		--ignore-unfixed --severity HIGH,CRITICAL --exit-code 2 --format table --table-mode detailed \
		--ignorefile .trivyignore.yaml || result=$?
	case "$result" in
	0) echo "ok: $label has no fixable HIGH or CRITICAL vulnerability" ;;
	2) found="$found $label;" ;;
	*) broken="$broken $label (Trivy exit $result);" ;;
	esac
}

# Trivy reads an OCI layout only as a directory.
input=$archive
if ! tar -tf "$archive" manifest.json >/dev/null 2>&1; then
	unpacked=$(mktemp -d "${TMPDIR:-/tmp}/velvet-base-scan.XXXXXX")
	trap 'rm -rf "$unpacked"' EXIT
	tar -xf "$archive" -C "$unpacked"
	input=$unpacked
fi
scan "base image ($1)" image --input "$input"
sbom=media/intel-media-stack.cdx.json
scan "Intel media stack SBOM ($sbom)" sbom "$sbom"

if [ -n "$broken" ]; then
	echo "scan: DID NOT RUN for:$broken so the gate does not pass" >&2
	exit 3
fi
if [ -n "$found" ]; then
	echo "scan: FAILED: fixable HIGH or CRITICAL vulnerabilities in:$found" >&2
	echo "scan: rebuild for Debian's fixes, bump a pinned input, or add a narrow, expiring exception." >&2
	exit 1
fi
echo "scan: passed: no fixable HIGH or CRITICAL vulnerabilities"
