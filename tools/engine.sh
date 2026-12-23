#!/usr/bin/env bash
# Rust 엔진(정적 라이브러리)을 애플TV 용으로 짓는다: engine.sh sim|device.  결과는 prebuilt/<종류>/ 에 두고 캐시한다.
set -euo pipefail
CRATE=argosheet
K=$1; OUT="$PWD/prebuilt/$K/lib$CRATE.a"
if [ ! -s "$OUT" ]; then
  if [ "$K" = sim ]; then T=aarch64-apple-tvos-sim; [ "$(uname -m)" = x86_64 ] && T=x86_64-apple-tvos; SDK=appletvsimulator; else T=aarch64-apple-tvos; SDK=appletvos; fi
  rustup toolchain install nightly --profile minimal --component rust-src
  export SDKROOT="$(xcrun --sdk $SDK --show-sdk-path)" TVOS_DEPLOYMENT_TARGET=16.0 CARGO_TARGET_DIR="$HOME/cargo-$CRATE"
  # 표준 라이브러리까지 같이 짓는다(tvOS 는 Tier 3). panic_unwind: 문서 하나가 깨져도 앱이 죽지 않게 잡는다.
  (cd "rust/$CRATE" && cargo +nightly build --release --lib -Z build-std=std,panic_unwind --target "$T")
  mkdir -p "$(dirname "$OUT")"; cp "$CARGO_TARGET_DIR/$T/release/lib$CRATE.a" "$OUT"
fi
mkdir -p prebuilt/current; cp "$OUT" prebuilt/current/
ls -lh "$OUT"
