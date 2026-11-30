#!/usr/bin/env bash
# Microsoft ships the same Apple Silicon library in its native NuGet package.
set -euo pipefail
version=1.29.0
root="$(cd "$(dirname "$0")/.." && pwd)"
dest="$root/Vendor/onnxruntime"
if [[ -f "$dest/lib/libonnxruntime.dylib" && -f "$dest/include/onnxruntime_c_api.h" ]]; then
    exit 0
fi
mkdir -p "$root/Vendor"
stage=$(mktemp -d "$root/Vendor/.onnxruntime.XXXXXX")
trap 'rm -rf "$stage"' EXIT
archive="$stage/runtime.nupkg"
curl -fsSL --retry 2 -o "$archive" "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/$version/microsoft.ml.onnxruntime.$version.nupkg"
echo "4557021fec4da3924e2e12ff44b1cc50b176de0d2c5c7daa89ab11c208b3a454  $archive" | shasum -a 256 -c -
mkdir -p "$stage/runtime/lib" "$stage/runtime/include"
unzip -jq "$archive" 'build/native/include/*' -d "$stage/runtime/include"
unzip -jq "$archive" runtimes/osx-arm64/native/libonnxruntime.dylib -d "$stage/runtime/lib"
unzip -jq "$archive" LICENSE ThirdPartyNotices.txt -d "$stage/runtime"
# This header comes from the matching upstream release and is absent from NuGet.
cp "$root/Sources/COnnxRuntime/coreml_provider_factory.h" "$stage/runtime/include/"
ln -s libonnxruntime.dylib "$stage/runtime/lib/libonnxruntime.1.dylib"
if [[ -e "$dest" ]]; then
    echo "Incomplete ONNX Runtime directory: $dest" >&2
    exit 1
fi
mv "$stage/runtime" "$dest"
