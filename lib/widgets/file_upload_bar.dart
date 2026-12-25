import 'dart:io' as io;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../models/app_file.dart';
import '../providers/chat_provider.dart';
import '../theme/app_palette.dart';
import '../theme/motion.dart';
import 'design/app_primitives.dart';

/// Compact horizontal attachment strip rendered inside the top of the composer.
class FileUploadBar extends StatelessWidget {
  final List<AppFile> files;
  final Function(String) onRemove;
  final Function(String) onAnalyze;
  final VoidCallback? onAnalyzeProject;
  final VoidCallback? onClearAll;
  final bool isDark;

  const FileUploadBar({
    super.key,
    required this.files,
    required this.onRemove,
    required this.onAnalyze,
    this.onAnalyzeProject,
    this.onClearAll,
    this.isDark = true,
  });

  @override
  Widget build(BuildContext context) {
    if (files.isEmpty) return const SizedBox.shrink();

    return SizedBox(
      height: 54,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        itemCount: files.length,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (context, index) {
          final file = files[index];
          return _AttachmentChip(
            key: ValueKey(file.fileId),
            file: file,
            onRemove: () => onRemove(file.fileId),
            onAnalyze: () => onAnalyze(file.fileId),
          );
        },
      ),
    );
  }
}

class _AttachmentChip extends StatefulWidget {
  final AppFile file;
  final VoidCallback onRemove;
  final VoidCallback onAnalyze;

  const _AttachmentChip({
    super.key,
    required this.file,
    required this.onRemove,
    required this.onAnalyze,
  });

  @override
  State<_AttachmentChip> createState() => _AttachmentChipState();
}

class _AttachmentChipState extends State<_AttachmentChip>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _fade;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: AppMotion.fast,
    );
    final curved = CurvedAnimation(
      parent: _controller,
      curve: AppMotion.standard,
    );
    _fade = curved;
    _scale = Tween<double>(begin: 0.94, end: 1.0).animate(curved);
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool get _isProcessing => switch (widget.file.status) {
        FileUploadStatus.preparing ||
        FileUploadStatus.encrypting ||
        FileUploadStatus.uploading ||
        FileUploadStatus.scanning ||
        FileUploadStatus.validating ||
        FileUploadStatus.parsing =>
          true,
        _ => false,
      };

  bool get _isError =>
      widget.file.status == FileUploadStatus.failed ||
      widget.file.status == FileUploadStatus.quarantined;

  bool get _isImage {
    final name = widget.file.fileName.toLowerCase();
    return name.endsWith('.png') ||
        name.endsWith('.jpg') ||
        name.endsWith('.jpeg') ||
        name.endsWith('.webp');
  }

  String _extensionLabel() {
    final name = widget.file.fileName;
    final dot = name.lastIndexOf('.');
    if (dot != -1 && dot < name.length - 1) {
      return name.substring(dot + 1).toUpperCase();
    }
    return widget.file.language.toUpperCase();
  }

  String _secondaryLabel() {
    final f = widget.file;
    final pct = (f.progress * 100).clamp(0, 100).toStringAsFixed(0);
    return switch (f.status) {
      FileUploadStatus.preparing || FileUploadStatus.encrypting => 'Preparing…',
      FileUploadStatus.uploading => 'Uploading · $pct%',
      FileUploadStatus.validating || FileUploadStatus.scanning => 'Checking…',
      FileUploadStatus.parsing => 'Analyzing…',
      FileUploadStatus.paused => 'Paused · Resume',
      FileUploadStatus.failed => 'Failed · Retry',
      FileUploadStatus.quarantined => 'Blocked · Details',
      FileUploadStatus.ready => '${_extensionLabel()} · ${f.sizeString}',
    };
  }

  IconData _fileIcon() {
    final ext = _extensionLabel().toLowerCase();
    if (ext == 'pdf') return Icons.picture_as_pdf_outlined;
    if (['dart', 'py', 'js', 'ts', 'tsx', 'java', 'cpp', 'go', 'rs'].contains(ext)) {
      return Icons.code_rounded;
    }
    return Icons.description_outlined;
  }

  void _onChipTap(BuildContext context) {
    final cp = context.read<ChatProvider>();
    switch (widget.file.status) {
      case FileUploadStatus.ready:
        widget.onAnalyze();
        break;
      case FileUploadStatus.failed:
        cp.retryUpload(widget.file.fileId);
        break;
      case FileUploadStatus.paused:
        cp.resumeUpload(widget.file.fileId);
        break;
      case FileUploadStatus.quarantined:
        _showQuarantineDialog(context);
        break;
      default:
        break;
    }
  }

  void _showQuarantineDialog(BuildContext context) {
    final palette = AppPalette.of(context);
    showDialog(
      context: context,
      builder: (ctx) => AppModalCard(
        maxWidth: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.shield_outlined, size: 20, color: palette.danger),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'File blocked',
                    style: GoogleFonts.inter(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: palette.text,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              widget.file.errorMessage ??
                  'This file was blocked by security scanning.',
              style: GoogleFonts.inter(
                fontSize: 13.5,
                height: 1.5,
                color: palette.muted,
              ),
            ),
            const SizedBox(height: 20),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  widget.onRemove();
                },
                child: Text(
                  'Remove file',
                  style: GoogleFonts.inter(
                    fontWeight: FontWeight.w600,
                    color: palette.danger,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLeading(AppPalette palette) {
    Widget visual;
    if (_isImage && widget.file.platformFile != null) {
      final pf = widget.file.platformFile!;
      if (kIsWeb && pf.bytes != null) {
        visual = Image.memory(pf.bytes!, fit: BoxFit.cover, cacheWidth: 96, cacheHeight: 96);
      } else if (!kIsWeb && pf.path != null) {
        visual = Image.file(io.File(pf.path!), fit: BoxFit.cover, cacheWidth: 96, cacheHeight: 96);
      } else {
        visual = Icon(Icons.image_outlined, size: 17, color: palette.muted);
      }
    } else if (_isError) {
      visual = Icon(Icons.error_outline_rounded, size: 17, color: palette.danger);
    } else if (widget.file.status == FileUploadStatus.paused) {
      visual = Icon(Icons.pause_rounded, size: 17, color: palette.muted);
    } else {
      visual = Icon(_fileIcon(), size: 17, color: palette.muted);
    }

    return Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: Opacity(
              opacity: _isProcessing ? 0.35 : 1.0,
              child: Center(child: visual),
            ),
          ),
          if (_isProcessing)
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                value: widget.file.progress > 0 && widget.file.progress < 1
                    ? widget.file.progress
                    : null,
                color: palette.accent,
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final file = widget.file;

    final chip = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52, maxHeight: 54, maxWidth: 220),
      child: Material(
        color: palette.chipSurface,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _onChipTap(context),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _isError
                    ? palette.danger.withValues(alpha: 0.45)
                    : palette.border,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _buildLeading(palette),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                file.fileName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.inter(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: palette.text,
                                ),
                              ),
                              Text(
                                _secondaryLabel(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.inter(
                                  fontSize: 11,
                                  color: _isError ? palette.danger : palette.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        Tooltip(
                          message: 'Remove ${file.fileName}',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: widget.onRemove,
                            child: Padding(
                              padding: const EdgeInsets.all(3),
                              child: Icon(
                                Icons.close_rounded,
                                size: 14,
                                color: palette.muted,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                AnimatedOpacity(
                  opacity: _isProcessing ? 1.0 : 0.0,
                  duration: disableAnimations
                      ? Duration.zero
                      : const Duration(milliseconds: 150),
                  child: SizedBox(
                    height: 2,
                    child: LinearProgressIndicator(
                      value: file.progress > 0 ? file.progress : null,
                      minHeight: 2,
                      backgroundColor: Colors.transparent,
                      valueColor: AlwaysStoppedAnimation<Color>(palette.accent),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (disableAnimations) return chip;
    return FadeTransition(
      opacity: _fade,
      child: ScaleTransition(scale: _scale, child: chip),
    );
  }
}
