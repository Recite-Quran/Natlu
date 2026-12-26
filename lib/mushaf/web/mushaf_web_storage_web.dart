import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import '../../core/app_state.dart';

const String qvpCdnBase = 'https://cdn.quran.ws/qvp/v0.4.0';
const Duration _idbTimeout = Duration(seconds: 3);
const Duration _cdnTimeout = Duration(seconds: 12);

final Map<String, Future<Uint8List?>> _inFlightCdnFetches = {};
bool _modelDownloadTrackerRegistered = false;

/// Web implementation using browser IndexedDB and CDN via JS interop.
Future<Uint8List?> getPageFromIndexedDb(String key) async {
  try {
    if (!globalContext.has('getPageFromDB')) return null;
    final jsFn = globalContext['getPageFromDB'] as JSFunction?;
    if (jsFn == null) return null;
    final promise = jsFn.callAsFunction(null, key.toJS) as JSPromise<JSAny?>;
    final jsVal = await promise.toDart.timeout(_idbTimeout);
    if (jsVal == null) return null;
    return (jsVal as JSUint8Array).toDart;
  } catch (_) {
    return null;
  }
}

Future<void> savePageToIndexedDb(String key, Uint8List bytes) async {
  try {
    if (!globalContext.has('saveMushafPageToDB')) return;
    final jsFn = globalContext['saveMushafPageToDB'] as JSFunction?;
    if (jsFn == null) return;
    final res = jsFn.callAsFunction(null, key.toJS, bytes.toJS);
    if (res != null && res.isA<JSPromise>()) {
      await (res as JSPromise<JSAny?>).toDart.timeout(_idbTimeout);
    }
  } catch (_) {}
}

/// Fetches a Mushaf page or atlas on-demand from the high-speed CDN with
/// in-flight deduplication and a hard network timeout.
Future<Uint8List?> fetchPageFromCdn(String filename) {
  final existing = _inFlightCdnFetches[filename];
  if (existing != null) return existing;

  final future = _fetchPageFromCdnInternal(filename);
  _inFlightCdnFetches[filename] = future;
  return future.whenComplete(() {
    if (identical(_inFlightCdnFetches[filename], future)) {
      _inFlightCdnFetches.remove(filename);
    }
  });
}

Future<Uint8List?> _fetchPageFromCdnInternal(String filename) async {
  try {
    if (!globalContext.has('fetchPageAsset')) return null;
    final jsFn = globalContext['fetchPageAsset'] as JSFunction?;
    if (jsFn == null) return null;
    final url = '$qvpCdnBase/$filename';
    final promise = jsFn.callAsFunction(null, url.toJS) as JSPromise<JSAny?>;
    final jsVal = await promise.toDart.timeout(_cdnTimeout);
    if (jsVal != null) {
      return (jsVal as JSUint8Array).toDart;
    }
  } catch (_) {}
  return null;
}

/// Registers Dart callback with the browser JS runtime for fallback model download progress.
void initModelDownloadTracker() {
  if (_modelDownloadTrackerRegistered) return;
  _modelDownloadTrackerRegistered = true;

  final JSFunction progressCallback =
      ((JSNumber loaded, JSNumber total, JSNumber fraction) {
    try {
      final int l = loaded.toDartInt;
      final int t = total.toDartInt;
      final double rawF = fraction.toDartDouble;
      final double? f = rawF.isFinite ? rawF.clamp(0.0, 1.0) : null;
      final bool isDownloading = f != null ? f < 1.0 : l > 0;
      AppState.instance.modelDownloadNotifier.value = isDownloading
          ? ModelDownloadProgress(
              isDownloading: true,
              progress: f,
              loadedBytes: l,
              totalBytes: t,
            )
          : const ModelDownloadProgress();
    } catch (_) {}
  }).toJS;

  globalContext.setProperty(
    'dartOnModelDownloadProgress'.toJS,
    progressCallback,
  );
}

/// Flutter does not tell of a browser tab that is being closed. Only what
/// [action] does at once still happens; the rest waits in case the browser
/// brings the page back.
void onPageClosed(void Function() action) {
  globalContext.callMethod(
    'addEventListener'.toJS,
    'pagehide'.toJS,
    ((JSObject _) => action()).toJS,
  );
}
