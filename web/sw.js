// Service worker of Recite Quran (اتلو القران). It keeps one whole release, so
// the site opens at once, works offline and never mixes files of two releases.
// The next release is fetched while the site is open and used from the start
// after that. It must not add a Cross-Origin-Embedder-Policy: that blocks Quran
// Lab's engine frame.

const RELEASE = 'dev'; // Put in by web/scripts/package_release.js.
const CACHE_NAME = `recite-quran-pwa-${RELEASE}`;
// Recitations, which the app keeps itself (lib/audio/web) for every release.
const AUDIO_CACHE_NAME = 'recite-quran-audio';

// Quran Lab's hosted web SDK loader. The Flutter page loads it as a
// cross-origin <script> on every start, even when the model is already
// downloaded, and the SDK's offline contract requires the page's own service
// worker to keep it: "Offline, after one online start, works when your page
// itself loads offline (its own service worker keeps the page and the script)."
// All five hosts answer a CORS fetch with `Access-Control-Allow-Origin: *`.
const QURANLAB_LOADER_URLS = [
  'https://web.quranlab.ai/4/loader.js',
  'https://web2.quranlab.ai/4/loader.js',
  'https://web-b.tajweedformer.com/4/loader.js',
  'https://web-g.tajweedformer.com/4/loader.js',
  'https://web-a.tajweedformer.com/4/loader.js'
];
// A dead host must never hold the install open: the next online start can
// still cache it, while the first host alone is enough for offline use.
const QURANLAB_LOADER_TIMEOUT_MS = 8000;

const PRECACHE = [
  './',
  'manifest.json',
  'version.json',
  'flutter_bootstrap.js',
  'icons/favicon.png',
  'icons/apple-touch-icon.png',
  'icons/Icon-192.png',
  'icons/Icon-512.png',
  'icons/Icon-maskable-192.png',
  'icons/Icon-maskable-512.png',
  'js/pwa_install.js',
  'js/qvp.js',
  'js/sherpa-onnx-asr.js',
  'js/sherpa_official_app.js',
  'js/sherpa-onnx-wasm-main-asr.js',
  'assets/AssetManifest.bin',
  'assets/AssetManifest.bin.json',
  'assets/FontManifest.json',
  'assets/assets/fonts/Onest-Variable.ttf',
  'assets/assets/fonts/Vazirmatn-Variable.ttf',
  'assets/assets/fonts/HafsSmart_08.ttf',
  'assets/fonts/MaterialIcons-Regular.otf',
  'assets/assets/icon/app_icon.png',
  'assets/assets/quran_words.json',
  'assets/assets/tajweed/dar-al-maarifa.qtd',
  'assets/packages/recite_quran/assets/model/tokens.txt',
  'assets/packages/qvp_flutter/assets/wasm/qvp_ffi.wasm',
  'assets/packages/quran_tarteel/assets/words_phonemes.json',
  'assets/packages/record_web/assets/js/record.worklet.js',
  'assets/shaders/ink_sparkle.frag',
  'assets/shaders/stretch_effect.frag'
];
// Chromium browsers draw with a smaller engine of their own.
const ENGINE =
  `r/${RELEASE}/canvaskit/${'v8BreakIterator' in Intl ? 'chromium/' : ''}canvaskit`;

const isPage = (res) => /text\/html/.test(res.headers.get('Content-Type'));

// Fetches a file and keeps it. Asks the server even when the browser has a
// copy: that one can be of an earlier release. The host answers for a missing
// file with the start page, which is not kept in its place.
async function fetchAndKeep(cache, request, options) {
  const res = await fetch(request, { cache: 'no-cache', ...options });
  if (res.status === 200 && !isPage(res)) {
    await cache.put(request, res.clone()).catch(() => {});
  }
  return res;
}

// By address and not by the page's own request, whose answer cannot be kept.
const keepLoader = (cache, url) => fetchAndKeep(cache, url, {
  signal: AbortSignal.timeout?.(QURANLAB_LOADER_TIMEOUT_MS)
});

async function install() {
  const cache = await caches.open(CACHE_NAME);
  const files = [`r/${RELEASE}/main.dart.js`, `${ENGINE}.js`, `${ENGINE}.wasm`, ...PRECACHE];
  // In batches of 4 to prevent QUIC stream congestion.
  while (files.length) {
    await Promise.all(files.splice(0, 4).map(async (file) => {
      // Half a release is of no use: without a file the one before stays, and
      // the browser tries again later.
      const res = await fetch(file, { cache: 'no-cache' });
      if (res.status !== 200 || (file !== './' && isPage(res))) {
        throw new Error(`[SW] ${file} is missing (${res.status})`);
      }
      await cache.put(file, res);
    }));
  }
  await self.skipWaiting();
}

async function activate() {
  const names = await caches.keys();
  await Promise.all(names.filter((name) => name !== CACHE_NAME && name !== AUDIO_CACHE_NAME).map((name) => caches.delete(name)));
  await self.clients.claim();
  // Warm Quran Lab's cross-origin loaders after claiming clients so a slow or
  // dead host never delays activating a new release.
  const cache = await caches.open(CACHE_NAME);
  await Promise.allSettled(QURANLAB_LOADER_URLS.map((url) => keepLoader(cache, url)));
}

self.addEventListener('install', (event) => event.waitUntil(install()));
self.addEventListener('activate', (event) => event.waitUntil(activate()));

self.addEventListener('fetch', (event) => {
  const { request } = event;
  const url = new URL(request.url);
  if (request.method !== 'GET') return;

  // Quran Lab's loader: the kept one at once, renewed behind it, so recording
  // does not wait for the network and starts offline too.
  if (QURANLAB_LOADER_URLS.includes(url.origin + url.pathname)) {
    const opened = caches.open(CACHE_NAME);
    const fresh = opened.then((cache) => keepLoader(cache, url.href)).catch(() => Response.error());
    event.waitUntil(fresh);
    event.respondWith(opened.then(async (cache) => (await cache.match(request)) || fresh));
    return;
  }

  // Left to the browser: other sites, room links, audio (read in ranges), and
  // models and Mushaf pages, which the app keeps itself.
  if (url.origin !== self.location.origin ||
      (request.mode === 'navigate' && url.pathname !== '/') ||
      /^\/(api\/|download-model)|\.mp3$/.test(url.pathname)) {
    return;
  }

  event.respondWith(caches.open(CACHE_NAME).then(async (cache) => {
    const kept = await cache.match(request, { ignoreSearch: true });
    return kept || fetchAndKeep(cache, request);
  }));
});
