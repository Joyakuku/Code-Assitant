#!/usr/bin/env bash
set -euo pipefail
app=$(cd "$(dirname "$0")/.." && pwd)
cd "$app/../harmony/tsnet"
bin="${ANDROID_NDK_HOME:?Set ANDROID_NDK_HOME}/toolchains/llvm/prebuilt/linux-x86_64/bin"
# Attach the lifecycle JNI exports without writing to the upstream module.
mkdir -p "$app/build"
scratch=$(mktemp -d "$app/build/tsnet.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
python3 - "$scratch/overlay.json" "$app/android/app/src/main/cpp/lifecycle_android.c" <<'PYOVERLAY'
import json, pathlib, sys
overlay = {str(pathlib.Path.cwd() / 'flutter_lifecycle_android.c'): sys.argv[2]}
pathlib.Path(sys.argv[1]).write_text(json.dumps({'Replace': overlay}))
PYOVERLAY
for arch in arm64 amd64; do
  case $arch in
    arm64) abi=arm64-v8a; triple=aarch64 ;;
    amd64) abi=x86_64; triple=x86_64 ;;
  esac
  out="$app/android/app/src/main/jniLibs/$abi"
  mkdir -p "$out"
  GOOS=android GOARCH=$arch GOWORK=off CGO_ENABLED=1 CC="$bin/$triple-linux-android26-clang" \
    go build -overlay="$scratch/overlay.json" -mod=readonly -buildvcs=false -trimpath -tags=ts_omit_logtail,netcgo \
    -ldflags="-s -w -extldflags=-Wl,-z,max-page-size=16384" -buildmode=c-shared -o "$out/libbridge_tsnet.so" .
  "$bin/llvm-nm" -D --defined-only "$out/libbridge_tsnet.so" > "$scratch/exports"
  for method in start status stop park wake revision waitPhase; do
    grep -F " Java_io_github_try2love_codexbridge_PrivateNetwork_$method" "$scratch/exports" | grep -E "${method}$"
  done
done
