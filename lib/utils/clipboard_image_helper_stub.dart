import 'package:file_picker/file_picker.dart';

/// No-op on non-web platforms; native text paste is handled by TextField.
class ClipboardImagePasteListener {
  ClipboardImagePasteListener({required void Function(List<PlatformFile>) onImages});
  void attach() {}
  void dispose() {}
}
