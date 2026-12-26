// Bridge between Sherpa-ONNX WebAssembly and Flutter Dart application
// Handles VFS initialization, audio chunk feeding, and IndexedDB model caching.

var Module = window.Module = window.Module || {};

Module.locateFile = function(path, scriptDirectory = '') {
  if (path.endsWith('.wasm')) {
    return 'wasm/' + path.replace(/^wasm\//, '');
  }
  return scriptDirectory ? (scriptDirectory + path) : path;
};

let recognizer = null;
let recognizerStream = null;
let isRecognizerReady = false;
let isWasmLoaded = false;
let initializationError = '';
let lastResult = '';
const SAMPLE_RATE = 16000;

Module.printErr = function(text) {
  console.error('[Sherpa WASM Error]', text);
};

Module.onAbort = function(what) {
  console.error('[Sherpa WASM Aborted]', what);
};

Module.onRuntimeInitialized = function() {
  console.log('[Sherpa] WASM runtime initialized.');
  isWasmLoaded = true;
};

window.isWasmModuleLoaded = () => isWasmLoaded;
window.getOfficialSherpaError = () => initializationError;
window.isOfficialSherpaReady = () => isRecognizerReady;

let isWasmScriptInjected = false;
window.loadSherpaWasmRuntime = function() {
  if (isWasmScriptInjected || isWasmLoaded) return;
  isWasmScriptInjected = true;
  const s = document.createElement('script');
  s.src = 'js/sherpa-onnx-wasm-main-asr.js';
  s.async = true;
  document.head.appendChild(s);
};

// Write asset bytes directly into Emscripten Virtual File System (VFS)
window.writeSherpaAssetToVFS = function(filename, bytes) {
  try {
    const cleanName = filename.replace(/^(\.\/|\/)/, '');
    const fullPath = '/' + cleanName;

    // 1. Emscripten Module.FS API
    if (Module.FS && Module.FS.writeFile) {
      try {
        if (Module.FS.analyzePath && Module.FS.analyzePath(fullPath).exists) {
          Module.FS.unlink(fullPath);
        }
      } catch (_) {}
      Module.FS.writeFile(fullPath, bytes);
      return true;
    }

    // 2. Emscripten FS_createDataFile / FS_unlink API
    if (Module.FS_createDataFile) {
      if (Module.FS_unlink) {
        try { Module.FS_unlink(fullPath); } catch (_) {}
      }
      Module.FS_createDataFile('/', cleanName, bytes, true, true, true);
      return true;
    }

    console.error('[Sherpa] No VFS API available on Module!');
    return false;
  } catch (e) {
    console.error(`[Sherpa] Failed to write ${filename} to VFS:`, e);
    return false;
  }
};

// Initialize the Sherpa OnlineRecognizer
window.initSherpaRecognizer = function(modelFilename, tokensFilename) {
  window.loadSherpaWasmRuntime();
  const cleanM = (modelFilename || 'zipformer_p_arabic_v3.int8.onnx').replace(/^(\.\/|\/)/, '');
  const cleanT = (tokensFilename || 'quran_tokens.txt').replace(/^(\.\/|\/)/, '');

  const fullM = '/' + cleanM;
  const fullT = '/' + cleanT;

  function cleanupVFS() {
    if (Module.FS && Module.FS.unlink) {
      try {
        if (Module.FS.analyzePath && Module.FS.analyzePath(fullM).exists) Module.FS.unlink(fullM);
      } catch (_) {}
    } else if (Module.FS_unlink) {
      try { Module.FS_unlink(fullM); } catch (_) {}
    }
  }

  try {
    Module.modelPath = fullM;
    Module.tokensPath = fullT;

    recognizer = createOnlineRecognizer(Module);
    if (!recognizer || !recognizer.handle) {
      throw new Error('OnlineRecognizer handle is invalid');
    }
    isRecognizerReady = true;
    console.log('[Sherpa] Recognizer created successfully.');

    // Release 72MB VFS memory immediately after C++ engine loads weights into memory
    cleanupVFS();
    return true;
  } catch (e) {
    console.error('[Sherpa] Failed to create recognizer:', e);
    cleanupVFS();
    return false;
  }
};

function primeRecognizer() {
  if (recognizer && recognizerStream) {
    const priming = new Float32Array(4800); // 300ms silence
    recognizerStream.acceptWaveform(SAMPLE_RATE, priming);
    while (recognizer.isReady(recognizerStream)) {
      recognizer.decode(recognizerStream);
    }
  }
}

// Feed audio samples from Dart AudioProcessor into the Sherpa recognizer
window.feedSherpaAudioChunk = function(chunk, isFinal) {
  if (!chunk) return;
  let samples = chunk;
  if (!(samples instanceof Float32Array)) {
    if (samples && samples.buffer) {
      samples = new Float32Array(samples.buffer, samples.byteOffset || 0, samples.length);
    } else {
      samples = new Float32Array(chunk);
    }
  }
  if (!samples || samples.length === 0) return;

  if (!isRecognizerReady || !recognizer) return;

  if (!recognizerStream) {
    recognizerStream = recognizer.createStream();
    primeRecognizer();
  }

  recognizerStream.acceptWaveform(SAMPLE_RATE, samples);

  if (isFinal) {
    try {
      recognizerStream.inputFinished();
    } catch (_) {}
  }

  while (recognizer.isReady(recognizerStream)) {
    recognizer.decode(recognizerStream);
  }

  const isEndpoint = recognizer.isEndpoint(recognizerStream);
  const fullResult = recognizer.getResult(recognizerStream);
  const resultText = (fullResult && fullResult.text) ? fullResult.text : '';

  if (resultText && resultText !== lastResult) {
    lastResult = resultText;
    if (window.dartSherpaOnResult) {
      window.dartSherpaOnResult(JSON.stringify(fullResult), false);
    }
  }

  if ((isEndpoint || isFinal) && window.dartSherpaOnResult) {
    window.dartSherpaOnResult(JSON.stringify(fullResult), true);
  }
};
globalThis.feedSherpaAudioChunk = window.feedSherpaAudioChunk;

window.resetOfficialSherpaBuffer = function() {
  if (recognizer && recognizerStream) {
    recognizer.reset(recognizerStream);
    primeRecognizer();
  }
  lastResult = '';
};

// --- IndexedDB Caching ---
var DB_NAME = window.SHERPA_DB_NAME || 'SherpaModelDB';
var STORE_NAME = 'models';

function openDB() {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open(DB_NAME, 1);
    req.onupgradeneeded = (e) => {
      const db = e.target.result;
      if (!db.objectStoreNames.contains(STORE_NAME)) db.createObjectStore(STORE_NAME);
    };
    req.onsuccess = (e) => resolve(e.target.result);
    req.onerror = (e) => reject(e.target.error);
  });
}

async function getCachedModel(url) {
  try {
    const db = await openDB();
    return new Promise((resolve) => {
      const tx = db.transaction(STORE_NAME, 'readonly');
      const req = tx.objectStore(STORE_NAME).get(url);
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => resolve(null);
    });
  } catch (_) {
    return null;
  }
}

async function cacheModel(url, buffer) {
  try {
    const db = await openDB();
    const tx = db.transaction(STORE_NAME, 'readwrite');
    tx.objectStore(STORE_NAME).put(buffer, url);
    if (navigator.storage && navigator.storage.persist) {
      navigator.storage.persist().catch(() => {});
    }
  } catch (_) {}
}

// Check if model already exists locally in IndexedDB (> 50MB)
window.isSherpaModelCached = async function(modelFilename) {
  try {
    const filename = modelFilename || 'zipformer_p_arabic_v3.int8.onnx';
    const targetUrl = '/download-model?model=' + filename;
    const cached = await getCachedModel(targetUrl);
    return Boolean(cached && cached.byteLength > 50000000);
  } catch (_) {
    return false;
  }
};

// --- Progress Reporting to Flutter ---
function reportSherpaModelProgress(loaded, total) {
  const currentTotal = (total && total > 0) ? total : 72705392;
  const fraction = Math.min(1.0, Math.max(0.0, loaded / currentTotal));
  if (typeof window.dartOnModelDownloadProgress === 'function') {
    try {
      window.dartOnModelDownloadProgress(loaded, currentTotal, fraction);
    } catch (_) {}
  }
}
window.reportSherpaModelProgress = reportSherpaModelProgress;

// --- Downloader that a silent or dropped line cannot stop ---
const STALL_MS = 15000;
const MAX_FAILURES = 3;

// Fills [part] with the bytes from [start] on. A connection that breaks, or
// brings nothing for STALL_MS, is opened again from the last byte received.
async function downloadPart(url, start, part, onBytes) {
  let have = 0;
  let failures = 0;
  while (have < part.length) {
    const abort = new AbortController();
    let stall;
    const watch = () => {
      clearTimeout(stall);
      stall = setTimeout(() => abort.abort(), STALL_MS);
    };
    try {
      watch();
      const range = `bytes=${start + have}-${start + part.length - 1}`;
      const res = await fetch(url, { headers: { Range: range }, signal: abort.signal });
      if (res.status !== 206) throw new Error(`HTTP ${res.status}`);
      const reader = res.body.getReader();
      for (;;) {
        const { done, value } = await reader.read();
        if (done) break;
        watch();
        part.set(value, have);
        have += value.length;
        failures = 0;
        onBytes(value.length);
      }
      if (have < part.length) throw new Error('Connection ended early');
    } catch (e) {
      if (++failures > MAX_FAILURES) throw e;
      await new Promise((r) => setTimeout(r, 1000 * failures));
    } finally {
      clearTimeout(stall);
      abort.abort();
    }
  }
}

// --- Multi-Chunk Downloader with Live Progress Tracking ---
let activeModelDownloadPromise = null;

window.fetchSherpaModel = async function(url) {
  window.loadSherpaWasmRuntime();
  if (activeModelDownloadPromise) return activeModelDownloadPromise;

  activeModelDownloadPromise = (async () => {
    try {
      const targetUrl = (url && !url.includes('pythonanywhere') && !url.includes('tathbeet'))
        ? url
        : '/download-model?model=zipformer_p_arabic_v3.int8.onnx';

      const cached = await getCachedModel(targetUrl);
      if (cached && cached.byteLength > 50000000) {
        reportSherpaModelProgress(cached.byteLength, cached.byteLength);
        return new Uint8Array(cached);
      }

      // Initial progress report (0%)
      reportSherpaModelProgress(0, 72705392);

      // Probe size and range support
      let totalSize = 72705392;
      let supportsRanges = false;
      let activeUrl = targetUrl;

      try {
        let headRes = await fetch(activeUrl, { method: 'HEAD', signal: AbortSignal.timeout(STALL_MS) });
        const cType = headRes.headers.get('content-type') || '';
        const cLen = parseInt(headRes.headers.get('content-length') || '0', 10);

        // Fallback for local Flutter dev server (where /download-model serves index.html)
        if (!headRes.ok || cType.includes('text/html') || (headRes.status === 200 && cLen < 1000000)) {
          console.warn('[Sherpa] /download-model is not serving ONNX binary. Falling back to direct CDN mirror...');
          activeUrl = 'https://tathbeet.pythonanywhere.com/api/recitation/model/';
          headRes = await fetch(activeUrl, { method: 'HEAD', signal: AbortSignal.timeout(STALL_MS) }).catch(() => null);
        }

        if (headRes && headRes.ok) {
          const len = headRes.headers.get('content-length');
          if (len) totalSize = parseInt(len, 10);
          supportsRanges = headRes.headers.get('accept-ranges') === 'bytes';
        }
      } catch (e) {
        console.warn('[Sherpa] Probe HEAD failed, falling back:', e);
      }

      let arrayBuffer = null;
      if (supportsRanges && totalSize > 10000000) {
        try {
          // 4 connections at once, written straight into one buffer.
          const full = new Uint8Array(totalSize);
          const chunkSize = Math.ceil(totalSize / 4);
          let loaded = 0;
          await Promise.all([0, 1, 2, 3].map((i) => downloadPart(
            activeUrl,
            i * chunkSize,
            full.subarray(i * chunkSize, (i + 1) * chunkSize),
            (bytes) => reportSherpaModelProgress(loaded += bytes, totalSize),
          )));
          arrayBuffer = full.buffer;
        } catch (chunkErr) {
          console.warn('[Sherpa] Multi-chunk download failed, gracefully falling back to single stream:', chunkErr);
          arrayBuffer = null;
        }
      }

      if (!arrayBuffer) {
        // Single-stream fallback with live progress
        arrayBuffer = await new Promise((resolve, reject) => {
          const xhr = new XMLHttpRequest();
          xhr.open('GET', activeUrl, true);
          xhr.responseType = 'arraybuffer';
          let stall;
          const watch = () => {
            clearTimeout(stall);
            stall = setTimeout(() => xhr.abort(), STALL_MS);
          };
          watch();
          xhr.onprogress = (e) => {
            watch();
            reportSherpaModelProgress(e.loaded, e.total || totalSize);
          };
          xhr.onloadend = () => clearTimeout(stall);
          xhr.onabort = () => reject(new Error('Download stalled'));
          xhr.onload = () => {
            if (xhr.status >= 200 && xhr.status < 300 && xhr.response.byteLength > 1000000) {
              reportSherpaModelProgress(xhr.response.byteLength, xhr.response.byteLength);
              resolve(xhr.response);
            } else {
              reject(new Error(`HTTP ${xhr.status}`));
            }
          };
          xhr.onerror = () => reject(new Error('Network error'));
          xhr.send();
        });
      }

      cacheModel(targetUrl, arrayBuffer);
      reportSherpaModelProgress(totalSize, totalSize);
      return new Uint8Array(arrayBuffer);
    } catch (err) {
      console.error('[Sherpa] Model download failed:', err);
      return null;
    } finally {
      activeModelDownloadPromise = null;
    }
  })();

  return activeModelDownloadPromise;
};
