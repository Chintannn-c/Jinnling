import 'dart:io';
import 'dart:typed_data';

/// Native (Android/Desktop) implementation: store temp recording in OS temp dir.
String tempRecordingPath(String ext) {
  final ts = DateTime.now().millisecondsSinceEpoch;
  return '${Directory.systemTemp.path}/jinnling_voice_$ts.$ext';
}

String recordingFilename() => 'voice.m4a';

Future<Uint8List> readRecordedAudioBytes(String pathOrUrl) async {
  return File(pathOrUrl).readAsBytes();
}

Future<void> deleteRecordedAudioFile(String pathOrUrl) async {
  try {
    final file = File(pathOrUrl);
    if (await file.exists()) {
      await file.delete();
    }
  } catch (_) {}
}
