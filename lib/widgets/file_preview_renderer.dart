import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_highlight/flutter_highlight.dart';
import 'package:flutter_highlight/themes/atom-one-dark.dart';
import 'package:flutter_highlight/themes/atom-one-light.dart';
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

/// Inline file preview renderer within chat turns using `AppPalette`.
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
  Future<String>? _contentFuture;
  Future<List<int>>? _imageBytesFuture;
  bool _hasError = false;
  String _diagnosticLogs = '';

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  void _loadAll() {
    setState(() {
      _hasError = false;
      _metadataFuture = _fetchMetadata();
    });
  }

  Future<AppFile> _fetchMetadata() async {
    try {
      final cp = Provider.of<ChatProvider>(context, listen: false);
      final staged = cp.selectedFiles.where((f) => f.fileId == widget.fileId);
      if (staged.isNotEmpty) {
        return staged.first;
      }

      final api = ApiService();
      final auth = Provider.of<AuthProvider>(context, listen: false);
      api.setToken(auth.user?.token);
      final meta = await api.getFileMetadata(widget.fileId);
      if (meta.status == FileUploadStatus.ready) {
        _triggerContentLoad(meta);
      }
      return meta;
    } catch (e, stack) {
      _handleCrash(e, stack);
      rethrow;
    }
  }

  void _triggerContentLoad(AppFile meta) {
    final api = ApiService();
    final auth = Provider.of<AuthProvider>(context, listen: false);
    api.setToken(auth.user?.token);

    if (_isImage(meta.language)) {
      _imageBytesFuture = _loadImageBytes(widget.fileId, auth.user?.token);
    } else {
      _contentFuture = api.downloadFileContent(widget.fileId);
    }
  }

  Future<List<int>> _loadImageBytes(String fileId, String? token) async {
    final url = '${ApiConfig.baseUrl}/api/file/$fileId';
    final headers = {
      if (token != null) 'Authorization': 'Bearer $token',
      'Bypass-Tunnel-Reminder': 'true',
      'ngrok-skip-browser-warning': 'true',
    };
    final response = await http.get(Uri.parse(url), headers: headers);
    if (response.statusCode == 200) {
      return response.bodyBytes;
    }
    throw Exception('Image fetch failed: ${response.statusCode}');
  }

  void _handleCrash(dynamic error, StackTrace stack) {
    if (!mounted) return;
    setState(() {
      _hasError = true;
      _diagnosticLogs = 'Error: $error\n\n$stack';
    });
  }

  bool _isImage(String language) {
    const imgTypes = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'image'};
    return imgTypes.contains(language.toLowerCase());
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    if (_hasError) {
      return _buildRecoveryUI(palette);
    }

    return AppCard(
      radius: 16,
      padding: EdgeInsets.zero,
      child: FutureBuilder<AppFile>(
        future: _metadataFuture,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return _buildErrorCard(palette, snapshot.error.toString());
          }
          if (!snapshot.hasData) {
            return _buildLoader(palette, 'Loading preview...');
          }

          final file = snapshot.data!;
          if (file.status != FileUploadStatus.ready) {
            return _buildProgressLifecycle(palette, file);
          }

          return _buildViewer(palette, file);
        },
      ),
    );
  }

  Widget _buildProgressLifecycle(AppPalette palette, AppFile file) {
    if (file.status == FileUploadStatus.quarantined) {
      return _buildQuarantinedCard(palette, file);
    }
    if (file.status == FileUploadStatus.failed) {
      return _buildErrorCard(palette, file.errorMessage ?? 'Upload failed.');
    }

    final label = switch (file.status) {
      FileUploadStatus.validating || FileUploadStatus.scanning => 'Checking file...',
      FileUploadStatus.parsing => 'Analyzing file...',
      _ => 'Uploading file...',
    };
    return _buildLoader(palette, label, progress: file.progress);
  }

  Widget _buildLoader(
    AppPalette palette,
    String label, {
    double progress = 0.3,
  }) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: palette.accent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  style: GoogleFonts.inter(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: palette.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: progress.clamp(0.05, 1.0),
              minHeight: 3,
              backgroundColor: palette.border,
              valueColor: AlwaysStoppedAnimation(palette.accent),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuarantinedCard(AppPalette palette, AppFile file) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.shield_outlined, color: palette.danger, size: 18),
              const SizedBox(width: 8),
              Text(
                'Blocked by security scan',
                style: GoogleFonts.inter(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: palette.danger,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            file.errorMessage ?? 'Prohibited payload detected.',
            style: GoogleFonts.inter(fontSize: 12.5, color: palette.muted),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorCard(AppPalette palette, String errorMsg) {
    return Padding(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: palette.danger, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              errorMsg.replaceAll('Exception: ', ''),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.inter(fontSize: 12.5, color: palette.muted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecoveryUI(AppPalette palette) {
    return AppCard(
      radius: 16,
      padding: const EdgeInsets.all(16),
      borderColor: palette.danger.withValues(alpha: 0.4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.broken_image_outlined, color: palette.danger, size: 20),
              const SizedBox(width: 10),
              Text(
                'Preview unavailable',
                style: GoogleFonts.inter(
                  fontWeight: FontWeight.w600,
                  fontSize: 13.5,
                  color: palette.text,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Unable to display preview, though the file remains attached.',
            style: GoogleFonts.inter(fontSize: 12.5, color: palette.muted),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: _loadAll,
                icon: const Icon(Icons.refresh_rounded, size: 15),
                label: const Text('Retry'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: palette.accent,
                  side: BorderSide(color: palette.border),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: () {
                  showDialog(
                    context: context,
                    builder: (ctx) => AppModalCard(
                      maxWidth: 440,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Preview diagnostics',
                            style: GoogleFonts.inter(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: palette.text,
                            ),
                          ),
                          const SizedBox(height: 10),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 240),
                            child: SingleChildScrollView(
                              child: Text(
                                _diagnosticLogs,
                                style: GoogleFonts.jetBrainsMono(
                                  fontSize: 11,
                                  color: palette.muted,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Align(
                            alignment: Alignment.centerRight,
                            child: TextButton(
                              onPressed: () => Navigator.pop(ctx),
                              child: Text(
                                'Close',
                                style: GoogleFonts.inter(color: palette.accent),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
                child: Text(
                  'Details',
                  style: GoogleFonts.inter(fontSize: 12, color: palette.muted),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildViewer(AppPalette palette, AppFile file) {
    if (_isImage(file.language)) {
      return _buildImageRenderer(palette, file);
    }

    return FutureBuilder<String>(
      future: _contentFuture,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildErrorCard(palette, 'Failed to load contents.');
        }
        if (!snapshot.hasData) {
          return _buildLoader(palette, 'Loading content...', progress: 0.8);
        }

        final content = snapshot.data!;
        final lower = file.language.toLowerCase();
        if (lower == 'csv') return _buildSpreadsheetRenderer(palette, file, content);
        if (lower == 'zip' || file.fileName.endsWith('.zip')) {
          return _buildRepoTreeRenderer(palette, file, content);
        }
        if (lower == 'pdf' || file.fileName.endsWith('.pdf')) {
          return _PaginatedTextShell(file: file, pages: _splitPages(content));
        }
        return _buildCodeViewerRenderer(palette, file, content);
      },
    );
  }

  List<String> _splitPages(String content) {
    if (content.contains('Page ')) {
      final regex = RegExp(r'(?=\[Page\s+\d+\]|Page\s+\d+)');
      final split = content.split(regex).where((p) => p.trim().isNotEmpty).toList();
      if (split.isNotEmpty) return split;
    }
    const chunkSize = 1000;
    final pages = <String>[];
    for (int i = 0; i < content.length; i += chunkSize) {
      final end = (i + chunkSize < content.length) ? i + chunkSize : content.length;
      pages.add(content.substring(i, end));
    }
    return pages.isEmpty ? [''] : pages;
  }

  Widget _buildImageRenderer(AppPalette palette, AppFile file) {
    return FutureBuilder<List<int>>(
      future: _imageBytesFuture,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _buildErrorCard(palette, 'Image decoding failed.');
        }
        if (!snapshot.hasData) {
          return _buildLoader(palette, 'Loading image...');
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildCardHeader(palette, file, Icons.image_outlined),
            ClipRRect(
              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(16)),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: Image.memory(
                  snapshot.data as Uint8List,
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

  Widget _buildSpreadsheetRenderer(
    AppPalette palette,
    AppFile file,
    String content,
  ) {
    final lines = content.split('\n').where((l) => l.trim().isNotEmpty).toList();
    if (lines.isEmpty) return _buildErrorCard(palette, 'CSV contains no rows.');

    final headers = lines.first.split(',');
    final rows = lines.skip(1).take(25).map((r) => r.split(',')).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildCardHeader(palette, file, Icons.grid_on_rounded),
        Container(
          height: 220,
          color: palette.background,
          child: SingleChildScrollView(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                columnSpacing: 20,
                headingRowHeight: 36,
                dataRowMinHeight: 30,
                dataRowMaxHeight: 34,
                headingRowColor: WidgetStateProperty.all(palette.chipSurface),
                columns: headers
                    .map(
                      (h) => DataColumn(
                        label: Text(
                          h.trim(),
                          style: GoogleFonts.inter(
                            fontWeight: FontWeight.w600,
                            fontSize: 12,
                            color: palette.text,
                          ),
                        ),
                      ),
                    )
                    .toList(),
                rows: rows
                    .map(
                      (r) => DataRow(
                        cells: r
                            .map(
                              (c) => DataCell(
                                Text(
                                  c.trim(),
                                  style: GoogleFonts.inter(
                                    fontSize: 12,
                                    color: palette.text,
                                  ),
                                ),
                              ),
                            )
                            .toList(),
                      ),
                    )
                    .toList(),
              ),
            ),
          ),
        ),
        _buildCardFooter(palette, 'Showing ${rows.length} rows'),
      ],
    );
  }

  Widget _buildRepoTreeRenderer(
    AppPalette palette,
    AppFile file,
    String content,
  ) {
    final paths =
        content.split('\n').map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
    if (paths.isEmpty) return _buildErrorCard(palette, 'Archive is empty.');

    final nodes = <_TreeNode>[];
    for (final path in paths) {
      _insertPathNode(nodes, path.split('/'), 0);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildCardHeader(palette, file, Icons.folder_zip_outlined),
        Container(
          height: 220,
          padding: const EdgeInsets.all(14),
          color: palette.background,
          child: ListView.builder(
            itemCount: nodes.length,
            itemBuilder: (_, idx) => _buildTreeNodeWidget(palette, nodes[idx], 0),
          ),
        ),
        _buildCardFooter(palette, 'Workspace archive'),
      ],
    );
  }

  void _insertPathNode(List<_TreeNode> siblingNodes, List<String> parts, int index) {
    if (index >= parts.length) return;
    final name = parts[index];
    final isDir = index < parts.length - 1;
    final existing = siblingNodes.where((n) => n.name == name);
    final node = existing.isNotEmpty ? existing.first : _TreeNode(name: name, isDir: isDir);
    if (existing.isEmpty) siblingNodes.add(node);
    if (isDir) _insertPathNode(node.children, parts, index + 1);
  }

  Widget _buildTreeNodeWidget(AppPalette palette, _TreeNode node, int depth) {
    return Padding(
      padding: EdgeInsets.only(left: depth * 14.0, top: 2, bottom: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                node.isDir ? Icons.folder_outlined : Icons.description_outlined,
                size: 14,
                color: node.isDir ? palette.accent : palette.muted,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  node.name,
                  style: GoogleFonts.jetBrainsMono(fontSize: 12, color: palette.text),
                ),
              ),
            ],
          ),
          if (node.isDir && node.children.isNotEmpty)
            ...node.children.map((c) => _buildTreeNodeWidget(palette, c, depth + 1)),
        ],
      ),
    );
  }

  Widget _buildCodeViewerRenderer(
    AppPalette palette,
    AppFile file,
    String content,
  ) {
    final cleanCode = content.length > 5000
        ? '${content.substring(0, 5000)}\n...[Truncated]...'
        : content;

    final theme = Map<String, TextStyle>.from(
      palette.isDark ? atomOneDarkTheme : atomOneLightTheme,
    );
    if (theme['root'] != null) {
      theme['root'] = theme['root']!.copyWith(backgroundColor: Colors.transparent);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildCardHeader(palette, file, Icons.code_rounded),
        Container(
          constraints: const BoxConstraints(maxHeight: 240),
          color: palette.background,
          child: SingleChildScrollView(
            child: HighlightView(
              cleanCode,
              language: file.language,
              theme: theme,
              padding: const EdgeInsets.all(14),
              textStyle: GoogleFonts.jetBrainsMono(fontSize: 12, height: 1.45),
            ),
          ),
        ),
        _buildCardFooter(palette, 'Attached to context'),
      ],
    );
  }

  Widget _buildCardHeader(AppPalette palette, AppFile file, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: palette.chipSurface,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: palette.accent),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              file.fileName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.inter(
                fontWeight: FontWeight.w600,
                fontSize: 13,
                color: palette.text,
              ),
            ),
          ),
          Text(
            file.sizeString,
            style: GoogleFonts.inter(fontSize: 11, color: palette.muted),
          ),
        ],
      ),
    );
  }

  Widget _buildCardFooter(AppPalette palette, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: palette.chipSurface,
        border: Border(top: BorderSide(color: palette.border)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            text,
            style: GoogleFonts.inter(fontSize: 11, color: palette.muted),
          ),
          AppPill(label: 'Ready', color: palette.accent),
        ],
      ),
    );
  }
}

class _TreeNode {
  final String name;
  final bool isDir;
  final List<_TreeNode> children = [];

  _TreeNode({required this.name, required this.isDir});
}

class _PaginatedTextShell extends StatefulWidget {
  final AppFile file;
  final List<String> pages;

  const _PaginatedTextShell({required this.file, required this.pages});

  @override
  State<_PaginatedTextShell> createState() => _PaginatedTextShellState();
}

class _PaginatedTextShellState extends State<_PaginatedTextShell> {
  int _currentPage = 0;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final pageText = widget.pages[_currentPage].trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: palette.chipSurface,
            border: Border(bottom: BorderSide(color: palette.border)),
          ),
          child: Row(
            children: [
              Icon(Icons.picture_as_pdf_outlined, size: 16, color: palette.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.file.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.inter(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                    color: palette.text,
                  ),
                ),
              ),
              Text(
                '${_currentPage + 1} / ${widget.pages.length}',
                style: GoogleFonts.inter(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  color: palette.muted,
                ),
              ),
            ],
          ),
        ),
        Container(
          height: 200,
          color: palette.background,
          padding: const EdgeInsets.all(16),
          child: SingleChildScrollView(
            child: SelectableText(
              pageText,
              style: GoogleFonts.sourceSerif4(
                fontSize: 14,
                height: 1.55,
                color: palette.text,
              ),
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: palette.chipSurface,
            border: Border(top: BorderSide(color: palette.border)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                onPressed: _currentPage > 0
                    ? () => setState(() => _currentPage--)
                    : null,
                icon: const Icon(Icons.chevron_left_rounded, size: 18),
                color: palette.accent,
                constraints: const BoxConstraints(),
                padding: const EdgeInsets.all(4),
              ),
              Text(
                'Page ${_currentPage + 1}',
                style: GoogleFonts.inter(fontSize: 11, color: palette.muted),
              ),
              IconButton(
                onPressed: _currentPage < widget.pages.length - 1
                    ? () => setState(() => _currentPage++)
                    : null,
                icon: const Icon(Icons.chevron_right_rounded, size: 18),
                color: palette.accent,
                constraints: const BoxConstraints(),
                padding: const EdgeInsets.all(4),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
