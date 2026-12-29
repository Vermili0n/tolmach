#!/usr/bin/env bash
# Builds the TinyASR runtime for iPhone from the official source (Rust, no dependencies)
# into Vendor/tinyasr: lib/libtinyasr.a and include/*.h. Runs on a Mac (CI).
set -euo pipefail
cd "$(dirname "$0")/.."

# Pinned commit of https://github.com/dkaraush/tinyasr (Apache-2.0). The model files the app
# downloads (ModelStore.swift) are pinned to the revision this commit reads.
REV=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
TARGET=aarch64-apple-ios
UP=.build/tinyasr
OUT=Vendor/tinyasr

export IPHONEOS_DEPLOYMENT_TARGET=18.0

if [[ ! -d "$UP/.git" ]]; then
  # Only the code: the repository also carries every model.
  git clone --filter=blob:none --no-checkout https://github.com/dkaraush/tinyasr.git "$UP"
  git -C "$UP" sparse-checkout init --cone
  git -C "$UP" sparse-checkout set src include
fi
if ! git -C "$UP" cat-file -e "$REV^{commit}" 2>/dev/null; then
  git -C "$UP" fetch --depth 1 origin "$REV"
fi
git -C "$UP" checkout --detach "$REV"

rustup toolchain install stable --profile minimal
rustup target add "$TARGET" --toolchain stable
cargo +stable build --manifest-path "$UP/Cargo.toml" --release --features c-api --target "$TARGET"

mkdir -p "$OUT/include" "$OUT/lib"
cp "$UP/include/"*.h "$OUT/include/"
cp "$UP/target/$TARGET/release/libtinyasr.a" "$OUT/lib/"
ls -lh "$OUT/lib/libtinyasr.a"
