import 'package:file_picker/file_picker.dart' as fp;
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_palette.dart';

/// Responsive composer attach control: clean popover on wide viewports and
/// rounded bottom sheet on narrow viewports.
class AttachmentButton extends StatelessWidget {
  final Function(List<fp.PlatformFile>) onFilesSelected;
  final VoidCallback? onScanWorkspace;
  final bool isDark;
  final bool isLoading;

  const AttachmentButton({
    super.key,
    required this.onFilesSelected,
    this.onScanWorkspace,
    this.isDark = true,
    this.isLoading = false,
  });

  List<_AttachOption> _options() => [
        const _AttachOption(
          id: 'file',
          icon: Icons.description_outlined,
          label: 'Upload file',
          subtitle: 'Source code & documents',
        ),
        const _AttachOption(
          id: 'photo',
          icon: Icons.add_photo_alternate_outlined,
          label: 'Upload image / Screenshot-to-Code',
          subtitle: 'Convert UI screenshot or inspect image',
        ),
        if (onScanWorkspace != null)
          const _AttachOption(
            id: 'scan',
            icon: Icons.folder_copy_outlined,
            label: 'Scan workspace',
            subtitle: 'Analyze project structure & context',
          ),
      ];

  void _handleSelection(BuildContext context, String id) {
    if (id == 'photo') {
      _pickFiles(context, isImage: true);
    } else if (id == 'file') {
      _pickFiles(context, isImage: false);
    } else if (id == 'scan') {
      onScanWorkspace?.call();
    }
  }

  Future<void> _showMobileSheet(BuildContext context) async {
    final palette = AppPalette.of(context);
    final options = _options();

    final selected = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: palette.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: palette.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                ...options.map((opt) {
                  return InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => Navigator.pop(ctx, opt.id),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 12,
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: palette.chipSurface,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: palette.border),
                            ),
                            child: Icon(
                              opt.icon,
                              size: 18,
                              color: palette.accent,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  opt.label,
                                  style: GoogleFonts.inter(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w500,
                                    color: palette.text,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  opt.subtitle,
                                  style: GoogleFonts.inter(
                                    fontSize: 12,
                                    color: palette.muted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
              ],
            ),
          ),
        );
      },
    );

    if (selected != null && context.mounted) {
      _handleSelection(context, selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final isWide = MediaQuery.sizeOf(context).width > 700;
    final options = _options();

    final triggerIcon = SizedBox(
      width: 36,
      height: 36,
      child: Center(
        child: isLoading
            ? SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: palette.accent,
                ),
              )
            : Icon(
                Icons.add_rounded,
                size: 20,
                color: palette.muted,
              ),
      ),
    );

    if (!isWide) {
      return Tooltip(
        message: 'Attach or scan workspace',
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: isLoading ? null : () => _showMobileSheet(context),
          child: triggerIcon,
        ),
      );
    }

    return PopupMenuButton<String>(
      tooltip: 'Attach or scan workspace',
      offset: Offset(0, -(options.length * 56.0 + 16)),
      color: palette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: palette.border),
      ),
      elevation: 4,
      onSelected: (id) => _handleSelection(context, id),
      itemBuilder: (_) => options.map((opt) {
        return PopupMenuItem<String>(
          value: opt.id,
          child: Row(
            children: [
              Icon(opt.icon, size: 18, color: palette.accent),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      opt.label,
                      style: GoogleFonts.inter(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: palette.text,
                      ),
                    ),
                    Text(
                      opt.subtitle,
                      style: GoogleFonts.inter(
                        fontSize: 11,
                        color: palette.muted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      }).toList(),
      child: triggerIcon,
    );
  }

  Future<void> _pickFiles(BuildContext context, {required bool isImage}) async {
    try {
      final result = await fp.FilePicker.platform.pickFiles(
        allowMultiple: true,
        withData: true,
        type: isImage ? fp.FileType.image : fp.FileType.any,
      );

      if (result != null && result.files.isNotEmpty) {
        onFilesSelected(result.files);
      }
    } catch (e) {
      debugPrint('Error picking files: $e');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open file picker: $e')),
        );
      }
    }
  }
}

class _AttachOption {
  final String id;
  final IconData icon;
  final String label;
  final String subtitle;

  const _AttachOption({
    required this.id,
    required this.icon,
    required this.label,
    required this.subtitle,
  });
}
