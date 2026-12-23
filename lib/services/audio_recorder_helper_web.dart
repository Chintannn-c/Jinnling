import 'dart:typed_data';
import 'package:http/http.dart' as http;

/// Web implementation: record writes to a browser blob URL; path is unused.
String tempRecordingPath(String ext) => '';

String recordingFilename() => 'voice.webm';

Future<Uint8List> readRecordedAudioBytes(String pathOrUrl) async {
  final response = await http.get(Uri.parse(pathOrUrl));
  if (response.statusCode != 200) {
    throw Exception('Failed to read recorded audio (${response.statusCode}).');
  }
  return response.bodyBytes;
}

Future<void> deleteRecordedAudioFile(String pathOrUrl) async {}
