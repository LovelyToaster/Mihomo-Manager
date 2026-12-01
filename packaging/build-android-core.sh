#!/usr/bin/env bash
set -euo pipefail

version=${1:?需要指定正式内核标签}
[[ $version =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

git -c core.autocrlf=false clone --quiet --depth 1 --branch "$version" https://github.com/MetaCubeX/mihomo.git "$work/source"
commit=$(git -C "$work/source" rev-parse HEAD)
git -C "$work/source" apply --check "$root/android/core-patches/mihomo-v1.19.29-android-app.patch"
git -C "$work/source" apply "$root/android/core-patches/mihomo-v1.19.29-android-app.patch"
(
  cd "$work/source"
  GOOS=android GOARCH=arm64 CGO_ENABLED=0 go build -trimpath -buildvcs=false \
    -tags with_gvisor -ldflags "-s -w -X github.com/metacubex/mihomo/constant.Version=$version" \
    -o "$work/libmihomo.so" .
)
go version -m "$work/libmihomo.so" | grep -E 'build[[:space:]]+GOOS=android$'
go version -m "$work/libmihomo.so" | grep -E 'build[[:space:]]+GOARCH=arm64$'
readelf -h "$work/libmihomo.so" | grep -E 'Machine:.*AArch64'
mkdir -p "$root/build"
(
  cd "$work/source"
  git ls-files -z | tar --null -T - -czf "$root/build/MihomoCore-$version-src.tar.gz"
)
install -m 755 "$work/libmihomo.so" "$root/android/app/src/main/jniLibs/arm64-v8a/libmihomo.so"
printf '%s\n' "$version" > "$root/assets/mihomo.version"
printf '%s\n' "$commit" > "$root/build/android-core-commit.txt"
