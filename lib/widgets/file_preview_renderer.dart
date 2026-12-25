import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import '../config/api_config.dart';
import '../models/app_file.dart';
import '../providers/auth_provider.dart';
import '../providers/chat_provider.dart';
import '../services/api_service.dart';
import '../theme/app_palette.dart';
import 'design/app_primitives.dart';

/// Compact inline attachment card: shows type icon + filename for documents,
/// and inline preview for images.
class FilePreviewRenderer extends StatefulWidget {
  final String fileId;
  final bool isDark;

  const FilePreviewRenderer({
    super.key,
    required this.fileId,
    required this.isDark,
  });

  @override
  State<FilePreviewRenderer> createState() => _FilePreviewRendererState();
}

class _FilePreviewRendererState extends State<FilePreviewRenderer> {
  late Future<AppFile> _metadataFuture;
  Future<Uint8List>? _imageBytesFuture;

  @override
  void initState() {
    super.initState();
    _metadataFuture = _fetchMetadata();
  }

  Future<AppFile> _fetchMetadata() async {
    final cp = Provider.of<ChatProvider>(context, listen: false);
    final staged = cp.selectedFiles.where((f) => f.fileId == widget.fileId);
    if (staged.isNotEmpty) {
      final file = staged.first;
      if (file.status == FileUploadStatus.ready) _startImageLoadIfNeeded(file);
      return file;
    }

    final api = ApiService();
    final auth = Provider.of<AuthProvider>(context, listen: false);
    api.setToken(auth.user?.token);
    final meta = await api.getFileMetadata(widget.fileId);
    if (meta.status == FileUploadStatus.ready) _startImageLoadIfNeeded(meta);
    return meta;
  }

  void _startImageLoadIfNeeded(AppFile meta) {
    if (!_isImage(meta.language, meta.fileName)) return;
    final localBytes = meta.platformFile?.bytes;
    final token = Provider.of<AuthProvider>(context, listen: false).user?.token;
    _imageBytesFuture = localBytes != null
        ? Future.value(localBytes)
        : _loadImageBytes(widget.fileId, token);
  }

  Future<Uint8List> _loadImageBytes(String fileId, String? token) async {
    final response = await http.get(
      Uri.parse('${ApiConfig.baseUrl}/api/file/$fileId'),
      headers: ApiConfig.headers(token: token, json: false),
    );
    if (response.statusCode == 200) return response.bodyBytes;
    throw Exception('Image fetch failed: ${response.statusCode}');
  }

  bool _isImage(String language, [String fileName = '']) {
    const imgTypes = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'image'};
    if (imgTypes.contains(language.toLowerCase())) return true;
    return imgTypes.contains(_extension(fileName));
  }

  String _extension(String fileName) {
    final dot = fileName.lastIndexOf('.');
    return (dot != -1 && dot < fileName.length - 1)
        ? fileName.substring(dot + 1).toLowerCase()
        : '';
  }

  IconData _iconForFile(AppFile file) {
    if (_isImage(file.language, file.fileName)) return Icons.image_outlined;
    final ext = _extension(file.fileName);
    final lang = file.language.toLowerCase();
    if (ext == 'pdf' || lang == 'pdf') return Icons.picture_as_pdf_outlined;
    if (ext == 'doc' || ext == 'docx') return Icons.description_outlined;
    if (ext == 'xls' || ext == 'xlsx' || ext == 'csv' || lang == 'csv') {
      return Icons.grid_on_rounded;
    }
    if (ext == 'ppt' || ext == 'pptx') return Icons.slideshow_outlined;
    if (ext == 'zip' || ext == 'tar' || ext == 'gz' || lang == 'zip') {
      return Icons.folder_zip_outlined;
    }
    if (ext == 'txt' || ext == 'md' || lang == 'text' || lang == 'markdown') {
      return Icons.article_outlined;
    }
    return Icons.code_rounded;
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return AppCard(
      radius: 14,
      padding: EdgeInsets.zero,
      child: FutureBuilder<AppFile>(
        future: _metadataFuture,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return _buildErrorRow(palette, snapshot.error.toString());
          }
          if (!snapshot.hasData) {
            return _buildLoader(palette, 'Loading attachment...');
          }
          final file = snapshot.data!;
          if (file.status == FileUploadStatus.quarantined) {
            return _buildErrorRow(
              palette,
              file.errorMessage ?? 'Blocked by security scan.',
            );
          }
          if (file.status == FileUploadStatus.failed) {
            return _buildErrorRow(
              palette,
              file.errorMessage ?? 'Upload failed.',
            );
          }
          if (file.status != FileUploadStatus.ready) {
            return _buildLoader(palette, 'Uploading file...');
          }
          if (_isImage(file.language, file.fileName)) {
            return _buildImageRenderer(palette, file);
          }
          return _buildFileChip(palette, file);
        },
      ),
    );
  }

  Widget _buildFileChip(AppPalette palette, AppFile file) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(_iconForFile(file), size: 18, color: palette.accent),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              file.fileName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.inter(
                fontWeight: FontWeight.w500,
                fontSize: 13.5,
                color: palette.text,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildImageRenderer(AppPalette palette, AppFile file) {
    return FutureBuilder<Uint8List>(
      future: _imageBytesFuture,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildErrorRow(palette, 'Image preview failed.');
        }
        if (!snapshot.hasData) {
          return _buildLoader(palette, 'Loading image...');
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildFileChip(palette, file),
            Divider(height: 1, thickness: 1, color: palette.border),
            ClipRRect(
              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(14)),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: Image.memory(
                  snapshot.data!,
                  cacheHeight: 840,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => SizedBox(
                    height: 96,
                    child: Center(
                      child: Icon(Icons.broken_image_outlined, color: palette.danger),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildLoader(AppPalette palette, String label) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2, color: palette.accent),
          ),
          const SizedBox(width: 10),
          Text(
            label,
            style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorRow(AppPalette palette, String msg) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.warning_amber_rounded, color: palette.danger, size: 18),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              msg.replaceAll('Exception: ', ''),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.inter(fontSize: 12.5, color: palette.muted),
            ),
          ),
        ],
      ),
    );
  }
}
