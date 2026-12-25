import 'package:file_picker/file_picker.dart' as fp;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import '../theme/app_palette.dart';
import 'design/bouncy_popup_menu.dart';

/// Composer attachment button with a 240px floating menu anchored 8px above
/// the `+` button (never covers the input). Supports hover, keyboard focus,
/// outside-click dismiss, and Escape dismiss.
class AttachmentButton extends StatefulWidget {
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

  @override
  State<AttachmentButton> createState() => _AttachmentButtonState();
}

class _AttachmentButtonState extends State<AttachmentButton> {
  final GlobalKey _anchorKey = GlobalKey();
  final OverlayPortalController _portalCtrl = OverlayPortalController();
  final FocusNode _menuFocus = FocusNode();
  Rect? _anchorRect;
  bool _isOpen = false;
  int _hoveredIndex = -1;

  @override
  void dispose() {
    _menuFocus.dispose();
    super.dispose();
  }

  List<_AttachOption> _options() => [
        const _AttachOption(
          id: 'file',
          icon: Icons.description_outlined,
          label: 'Upload file',
          tooltip: 'Upload source code & documents',
        ),
        const _AttachOption(
          id: 'photo',
          icon: Icons.add_photo_alternate_outlined,
          label: 'Upload image',
          tooltip: 'Upload image or convert UI screenshot to code',
        ),
        if (widget.onScanWorkspace != null)
          const _AttachOption(
            id: 'scan',
            icon: Icons.folder_copy_outlined,
            label: 'Scan workspace',
            tooltip: 'Analyze project structure & context',
          ),
      ];

  void _toggleMenu() {
    if (widget.isLoading) return;
    if (_isOpen) {
      _closeMenu();
    } else {
      final box = _anchorKey.currentContext?.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        _anchorRect = box.localToGlobal(Offset.zero) & box.size;
      }
      _portalCtrl.show();
      setState(() {
        _isOpen = true;
        _hoveredIndex = 0;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _isOpen) _menuFocus.requestFocus();
      });
    }
  }

  void _closeMenu() {
    if (!_isOpen) return;
    _portalCtrl.hide();
    setState(() {
      _isOpen = false;
      _hoveredIndex = -1;
    });
  }

  void _selectOption(String id) {
    _closeMenu();
    if (id == 'photo') {
      _pickFiles(isImage: true);
    } else if (id == 'file') {
      _pickFiles(isImage: false);
    } else if (id == 'scan') {
      widget.onScanWorkspace?.call();
    }
  }

  KeyEventResult _handleMenuKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final options = _options();
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _closeMenu();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      setState(() => _hoveredIndex = (_hoveredIndex + 1) % options.length);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      setState(() =>
          _hoveredIndex = (_hoveredIndex - 1 + options.length) % options.length);
      return KeyEventResult.handled;
    }
    if ((event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.space) &&
        _hoveredIndex >= 0 &&
        _hoveredIndex < options.length) {
      _selectOption(options[_hoveredIndex].id);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _pickFiles({required bool isImage}) async {
    try {
      final result = await fp.FilePicker.platform.pickFiles(
        allowMultiple: true,
        withData: true,
        type: isImage ? fp.FileType.image : fp.FileType.any,
      );
      if (result != null && result.files.isNotEmpty) {
        widget.onFilesSelected(result.files);
      }
    } catch (e) {
      debugPrint('Error picking files: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open file picker: $e')),
        );
      }
    }
  }

  Widget _buildOverlay(BuildContext context) {
    final palette = AppPalette.of(context);
    final options = _options();
    final screen = MediaQuery.sizeOf(context);
    final anchor = _anchorRect;
    final left = anchor != null
        ? anchor.left.clamp(8.0, (screen.width - 248.0).clamp(8.0, screen.width))
        : 12.0;
    final bottom = anchor != null
        ? (screen.height - anchor.top + 8.0).clamp(8.0, screen.height - 64.0)
        : 80.0;

    return Stack(
      children: [
        // Outside-click dismiss barrier
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: _closeMenu,
            child: const SizedBox.expand(),
          ),
        ),
        Positioned(
          left: left,
          bottom: bottom,
          child: Focus(
            focusNode: _menuFocus,
            onKeyEvent: _handleMenuKey,
            child: BouncyPopoverTransition(
              alignment: Alignment.bottomLeft,
              slideOffset: const Offset(0, 0.08),
              child: Material(
                color: Colors.transparent,
                child: Container(
                  width: 240,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: palette.border, width: 1),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: palette.isDark ? 0.42 : 0.12),
                        blurRadius: 16,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < options.length; i++)
                        _MenuRow(
                          option: options[i],
                          palette: palette,
                          highlighted: _hoveredIndex == i,
                          onHoverChanged: (hovering) {
                            setState(() => _hoveredIndex = hovering ? i : -1);
                          },
                          onTap: () => _selectOption(options[i].id),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);

    return OverlayPortal(
      controller: _portalCtrl,
      overlayChildBuilder: _buildOverlay,
      child: KeyedSubtree(
        key: _anchorKey,
        child: Tooltip(
          message: 'Attach or scan workspace',
          child: SizedBox(
            width: 36,
            height: 36,
            child: Material(
              color: _isOpen
                  ? palette.accent.withValues(alpha: 0.14)
                  : Colors.transparent,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: widget.isLoading ? null : _toggleMenu,
                child: Center(
                  child: widget.isLoading
                      ? SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: palette.accent,
                          ),
                        )
                      : Icon(
                          Icons.add_rounded,
                          size: 20,
                          color: _isOpen ? palette.accent : palette.muted,
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MenuRow extends StatelessWidget {
  final _AttachOption option;
  final AppPalette palette;
  final bool highlighted;
  final ValueChanged<bool> onHoverChanged;
  final VoidCallback onTap;

  const _MenuRow({
    required this.option,
    required this.palette,
    required this.highlighted,
    required this.onHoverChanged,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: option.tooltip,
      waitDuration: const Duration(milliseconds: 350),
      child: MouseRegion(
        onEnter: (_) => onHoverChanged(true),
        onExit: (_) => onHoverChanged(false),
        child: Material(
          color: highlighted
              ? palette.accent.withValues(alpha: 0.12)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onTap,
            child: SizedBox(
              height: 40,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Row(
                  children: [
                    Icon(
                      option.icon,
                      size: 18,
                      color: highlighted ? palette.accent : palette.muted,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        option.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.inter(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: palette.text,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AttachOption {
  final String id;
  final IconData icon;
  final String label;
  final String tooltip;

  const _AttachOption({
    required this.id,
    required this.icon,
    required this.label,
    required this.tooltip,
  });
}
