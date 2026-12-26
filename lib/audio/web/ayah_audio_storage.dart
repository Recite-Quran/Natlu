import 'dart:typed_data';

/// Only a browser keeps recitations this way; elsewhere they are files.
Future<Uint8List?> readKeptAudio(String url) async => null;
Future<void> keepAudio(String url, Uint8List bytes) async {}
String openAudio(Uint8List bytes) => '';
void closeAudio(String address) {}
