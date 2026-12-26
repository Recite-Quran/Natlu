import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

/// Where a browser keeps recitations. The service worker spares this name when
/// it clears away an old release (web/sw.js).
const String _cacheName = 'recite-quran-audio';
const String _type = 'audio/mpeg';

Future<JSObject> _cache() async {
  final caches = globalContext['caches'] as JSObject;
  final opened =
      caches.callMethod<JSPromise<JSObject>>('open'.toJS, _cacheName.toJS);
  return opened.toDart;
}

JSObject _options(String key, JSAny value) =>
    JSObject()..setProperty(key.toJS, value);

Future<Uint8List?> readKeptAudio(String url) async {
  try {
    final kept = await (await _cache())
        .callMethod<JSPromise<JSObject?>>('match'.toJS, url.toJS)
        .toDart;
    if (kept == null) return null;
    final bytes =
        await kept.callMethod<JSPromise<JSArrayBuffer>>('arrayBuffer'.toJS).toDart;
    return bytes.toDart.asUint8List();
  } catch (_) {
    return null; // Private windows may keep nothing.
  }
}

Future<void> keepAudio(String url, Uint8List bytes) async {
  try {
    final response = (globalContext['Response'] as JSFunction)
        .callAsConstructor<JSObject>(
          bytes.toJS,
          _options('headers', _options('Content-Type', _type.toJS)),
        );
    await (await _cache())
        .callMethod<JSPromise<JSAny?>>('put'.toJS, url.toJS, response)
        .toDart;
  } catch (_) {
    // No room: it is still played, from memory.
  }
}

/// An address the player can open for [bytes]. They stay in memory until
/// [closeAudio].
String openAudio(Uint8List bytes) {
  final blob = (globalContext['Blob'] as JSFunction).callAsConstructor<JSObject>(
    [bytes.toJS].toJS,
    _options('type', _type.toJS),
  );
  return (globalContext['URL'] as JSObject)
      .callMethod<JSString>('createObjectURL'.toJS, blob)
      .toDart;
}

void closeAudio(String address) => (globalContext['URL'] as JSObject)
    .callMethod<JSAny?>('revokeObjectURL'.toJS, address.toJS);
