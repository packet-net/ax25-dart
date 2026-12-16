#!/usr/bin/env bash
# Sync or check packages/ax25/test/traces against the resolved ax25sdl version.
set -euo pipefail

usage() {
  echo "usage: tool/sync_traces.sh [--check]" >&2
  exit 2
}

check=0
case "${1:-}" in
  "") ;;
  --check) check=1 ;;
  *) usage ;;
esac
[ "$#" -le 1 ] || usage

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
lock="$repo_root/pubspec.lock"
traces_dir="$repo_root/packages/ax25/test/traces"
remote="https://github.com/packet-net/ax25sdl.git"
fallback_version="0.1.0"
fallback_commit="1e95324d7d6aeadad4b333400a51f7c9cfeafa3e"

if [ ! -f "$lock" ]; then
  echo "missing $lock" >&2
  exit 1
fi

version="$(awk '
  /^  ax25sdl:$/ { found=1; next }
  found && /^  [^ ]/ { exit }
  found && /^    version: / { v=$2; gsub(/"/, "", v); print v; exit }
' "$lock")"
if [ -z "$version" ]; then
  echo "ax25sdl is not resolved in $lock" >&2
  exit 1
fi

tag="dart-v$version"
if git ls-remote --exit-code --tags "$remote" "refs/tags/$tag" >/dev/null 2>&1; then
  ref="$tag"
  source="tag $tag"
elif [ "$version" = "$fallback_version" ]; then
  ref="$fallback_commit"
  source="commit $fallback_commit"
else
  echo "ax25sdl tag $tag does not exist and no fallback commit is recorded for $version" >&2
  exit 1
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

curl -sSfL "https://github.com/packet-net/ax25sdl/archive/$ref.tar.gz" -o "$tmp/src.tar.gz"
mkdir -p "$tmp/src"
tar -xzf "$tmp/src.tar.gz" -C "$tmp/src" --strip-components=1 --wildcards '*/traces/*'

expected="$tmp/expected"
mkdir -p "$expected"
shopt -s nullglob
trace_files=("$tmp/src/traces"/*.trace.yaml)
shopt -u nullglob
if [ "${#trace_files[@]}" -eq 0 ]; then
  echo "no trace files found for ax25sdl $version ($source)" >&2
  exit 1
fi
cp "${trace_files[@]}" "$expected/"
printf '%s\n' "$source" > "$expected/SOURCE"

if [ "$check" -eq 0 ]; then
  mkdir -p "$traces_dir"
  find "$traces_dir" -maxdepth 1 -type f -name '*.trace.yaml' -delete
  cp "$expected"/*.trace.yaml "$traces_dir/"
  cp "$expected/SOURCE" "$traces_dir/SOURCE"
  echo "synced ${#trace_files[@]} traces from ax25sdl $version ($source)"
  exit 0
fi

status=0
if [ ! -f "$traces_dir/SOURCE" ] || ! cmp -s "$expected/SOURCE" "$traces_dir/SOURCE"; then
  status=1
fi
for file in "$expected"/*.trace.yaml; do
  name="$(basename "$file")"
  if [ ! -f "$traces_dir/$name" ] || ! cmp -s "$file" "$traces_dir/$name"; then
    status=1
  fi
done
shopt -s nullglob
for file in "$traces_dir"/*.trace.yaml; do
  name="$(basename "$file")"
  if [ ! -f "$expected/$name" ]; then
    status=1
  fi
done
shopt -u nullglob

if [ "$status" -ne 0 ]; then
  echo "traces differ from ax25sdl $version ($source): run tool/sync_traces.sh" >&2
  exit 1
fi
echo "traces match ax25sdl $version ($source)"
