#!/bin/sh
# usage: ffmpeg-rust-crates-resolve.sh <parent> <crate directory> <cargo tree arguments...>
#
# Prints one JSON line per crate linked into <parent> for both Linux targets. Each cargo tree is
# written to a file first so set -e catches a failure instead of printing a partial inventory. A
# crate without a Cargo.lock checksum fails the run.
set -eu
parent=$1; dir=$2; shift 2
trees=$(mktemp -d)
trap 'rm -rf "$trees"' EXIT
for target in x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu; do
  (cd "$dir" && cargo tree --locked -e normal,no-proc-macro --target "$target" --prefix none --format "{p}|{l}" "$@") \
    > "$trees/$target.tree"
done
cat "$trees"/*.tree | sed -e "/(\/work/d" -e "s/ (\*)\$//" | sort -u > "$trees/packages"
while IFS="|" read -r package license; do
  name=${package% v*}; version=${package##* v}; version=${version%% *}; license=${license%" (*)"}
  checksum=$(awk -v n="$name" -v v="$version" "
    /^\[\[package\]\]/ { found = 0 }
    \$1 == \"name\" && \$3 == \"\\\"\" n \"\\\"\" { named = 1; next }
    named && \$1 == \"version\" { found = (\$3 == \"\\\"\" v \"\\\"\"); named = 0 }
    found && \$1 == \"checksum\" { gsub(/\"/, \"\", \$3); print \$3; exit }
  " "$dir/Cargo.lock")
  if [ -z "$checksum" ]; then
    echo "ffmpeg-rust-crates: $name $version has no checksum in $dir/Cargo.lock" >&2
    exit 1
  fi
  printf "{\"parent\":\"%s\",\"name\":\"%s\",\"version\":\"%s\",\"license\":\"%s\",\"checksum\":\"%s\"}\n" \
    "$parent" "$name" "$version" "$license" "$checksum"
done < "$trees/packages"
