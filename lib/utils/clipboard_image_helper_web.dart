import 'dart:js_interop';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:web/web.dart' as web;

/// Listens to browser `paste` events so Ctrl+V with an image attaches it cleanly
/// without hijacking normal text paste inside TextField.
class ClipboardImagePasteListener {
  final void Function(List<PlatformFile>) onImages;
  web.EventListener? _listener;

  ClipboardImagePasteListener({required this.onImages});

  void attach() {
    if (_listener != null) return;
    _listener = ((web.Event rawEvent) {
      final event = rawEvent as web.ClipboardEvent;
      final items = event.clipboardData?.items;
      if (items == null) return;
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        if (!item.type.startsWith('image/')) continue;
        final file = item.getAsFile();
        if (file == null) continue;
        final reader = web.FileReader();
        final ext = item.type.split('/').last.replaceAll('jpeg', 'jpg');
        final fileName = 'pasted_image_${DateTime.now().millisecondsSinceEpoch}.$ext';
        reader.onload = ((web.Event _) {
          final result = reader.result;
          if (result == null) return;
          final buffer = (result as JSArrayBuffer).toDart;
          final bytes = Uint8List.view(buffer);
          if (bytes.isNotEmpty) {
            onImages([
              PlatformFile(
                name: fileName,
                size: bytes.length,
                bytes: bytes,
              ),
            ]);
          }
        }).toJS;
        reader.readAsArrayBuffer(file);
      }
    }).toJS;
    web.window.addEventListener('paste', _listener!);
  }

  void dispose() {
    if (_listener != null) {
      web.window.removeEventListener('paste', _listener!);
      _listener = null;
    }
  }
}
