#!/bin/bash
set -e

# Always run from repository root
cd "$(dirname "$0")/../.."

echo "=== [1/4] Preparing Asset Placeholders for Web ==="
mkdir -p assets/model
[ -f assets/model/zipformer_p_arabic_v3.int8.onnx ] || touch assets/model/zipformer_p_arabic_v3.int8.onnx

echo "=== [2/4] Installing Flutter & Building Web App ==="
if ! command -v flutter &> /dev/null; then
    echo "Installing Flutter SDK (Stable)..."
    git config --global --add safe.directory "*" || true
    git clone https://github.com/flutter/flutter.git -b stable --depth 1 "$HOME/flutter"
    export PATH="$HOME/flutter/bin:$PATH"
    git config --global --add safe.directory "$HOME/flutter" || true
    flutter config --no-analytics
fi

flutter pub get
KEY_ARGS=()
# Quran Lab's web server only knows web keys: the mobile key gets a 404 there.
if [ -n "${QURANLAB_KEY_WEB:-}" ]; then
  KEY_ARGS+=(--dart-define="QURANLAB_KEY_WEB=${QURANLAB_KEY_WEB}")
elif [ -n "${QURANLAB_KEY:-}" ]; then
  echo "::warning::QURANLAB_KEY_WEB is not set. Unless QURANLAB_KEY is a web key, Primary cannot start."
  KEY_ARGS+=(--dart-define="QURANLAB_KEY=${QURANLAB_KEY}")
elif [ -f quranlab.json ]; then
  KEY_ARGS+=(--dart-define-from-file=quranlab.json)
fi
flutter build web --release --base-href "/" --pwa-strategy=none --no-web-resources-cdn --dart-define=RECITATION_MODEL_URL="/download-model?model=zipformer_p_arabic_v3.int8.onnx" "${KEY_ARGS[@]}"

echo "=== [3/4] Packaging the Release ==="
# Neutralize Flutter's default unregistering service worker stub to protect custom sw.js
echo "// Neutralized to protect custom sw.js" > build/web/flutter_service_worker.js

# Give the release its own folder (stops old and new files from mixing)
node web/scripts/package_release.js

# Downlevel JS for broad device and mobile browser compatibility
for f in "build/web/flutter_bootstrap.js" "build/web/flutter.js"; do
  [ -f "$f" ] && npx --yes esbuild "$f" --target=es2018 --outfile="$f" --allow-overwrite 2>/dev/null || true
done
for f in "build/web/js/sherpa-onnx-wasm-main-asr.js"; do
  [ -f "$f" ] && npx --yes esbuild "$f" --target=es2020 --outfile="$f" --allow-overwrite 2>/dev/null || true
done

# The page script must be the one of the installed qvp_flutter, like its wasm.
cp build/web/assets/packages/qvp_flutter/assets/js/qvp.js build/web/js/qvp.js

echo "=== [4/4] Setting Up Cloudflare Pages Artifacts ==="
cp web/cloudflare/_headers build/web/_headers 2>/dev/null || true
cp web/cloudflare/_redirects build/web/_redirects 2>/dev/null || true

# Provide all Cloudflare Pages Functions & .well-known files to root and output dir
mkdir -p functions build/web/functions build/web/.well-known
cp -R web/cloudflare/functions/* functions/ 2>/dev/null || true
cp -R web/cloudflare/functions/* build/web/functions/ 2>/dev/null || true
cp -R web/.well-known/* build/web/.well-known/ 2>/dev/null || true
cp web/cloudflare/wrangler.toml build/web/wrangler.toml 2>/dev/null || true
cp web/wasm/sherpa-onnx-wasm-main-asr.wasm build/web/sherpa-onnx-wasm-main-asr.wasm 2>/dev/null || true
rm -rf build/web/scripts build/web/cloudflare build/web/assets/packages/sherpa_onnx_web build/web/assets/assets/model build/web/assets/assets/pages.tar.xz 2>/dev/null || true

echo "=== Build Complete! Deploy directory: build/web ==="
