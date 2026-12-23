import 'dart:typed_data';

Future<bool> triggerBrowserDownload(
  Uint8List bytes,
  String filename,
  String mimeType,
) async {
  // Non-web platforms do not trigger browser anchor downloads.
  return false;
}
