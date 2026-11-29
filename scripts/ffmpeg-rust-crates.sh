#!/bin/sh
# Lists the Rust crates linked into the packaged FFmpeg by rav1e and librsvg, whose notices must
# ship, as JSON lines {parent, name, version, license, checksum} (the .crate SHA-256 from
# Cargo.lock). Features match BtbN's recipes at the lock's buildRecipe commit. Build scripts,
# dev-dependencies and proc macros are not linked, so they are left out. Needs network.
#
#   sh scripts/ffmpeg-rust-crates.sh > /tmp/crates.jsonl
set -eu

image=rust@sha256:628183ec0eb88ecc4f1f0c5299ab59565ba6ec732bc5bc52842f2720f32d34c2 # rust:1.92-slim-trixie
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fetch() { # repository commit directory
  git -C "$work" init -q "$3"
  git -C "$work/$3" fetch -q --depth 1 "$1" "$2"
  git -C "$work/$3" checkout -q FETCH_HEAD
}
fetch https://github.com/xiph/rav1e.git 31435de9d76fddd38f6dcc31d4014574cebb2092 rav1e
fetch https://github.com/GNOME/librsvg.git 0c074d0a25adefd65843067306f9bc1fb609f68f librsvg

scripts=$(cd "$(dirname "$0")" && pwd)
docker run --rm --volume "$work:/work" --volume "$scripts:/scripts:ro" --workdir /work "$image" sh -eu -c '
  # As the BtbN rav1e recipe does; cc is build-only.
  (cd rav1e && cargo update -q cc)
  sh /scripts/ffmpeg-rust-crates-resolve.sh rav1e rav1e --features capi
  sh /scripts/ffmpeg-rust-crates-resolve.sh librsvg librsvg -p librsvg-c --features avif,capi
'
