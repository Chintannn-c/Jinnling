import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../providers/chat_provider.dart';
import '../theme/app_palette.dart';
import 'design/app_primitives.dart';

class WorkspaceSearchPanel extends StatefulWidget {
  final VoidCallback onClose;
  final Function(String code) onInsert;

  const WorkspaceSearchPanel({
    super.key,
    required this.onClose,
    required this.onInsert,
  });

  @override
  State<WorkspaceSearchPanel> createState() => _WorkspaceSearchPanelState();
}

class _WorkspaceSearchPanelState extends State<WorkspaceSearchPanel> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chatProvider = context.watch<ChatProvider>();
    final palette = AppPalette.of(context);

    return AppModalCard(
      maxWidth: 640,
      padding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 500),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(Icons.search_rounded, color: palette.accent, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Search workspace',
                    style: GoogleFonts.inter(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: palette.text,
                    ),
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.close_rounded, color: palette.muted, size: 20),
                  onPressed: widget.onClose,
                  tooltip: 'Close',
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              decoration: BoxDecoration(
                color: palette.background,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: palette.border),
              ),
              child: TextField(
                controller: _searchController,
                focusNode: _focusNode,
                style: GoogleFonts.inter(color: palette.text, fontSize: 14),
                decoration: InputDecoration(
                  hintText: 'Search files ',
                  hintStyle: GoogleFonts.inter(color: palette.muted, fontSize: 14),
                  prefixIcon: Icon(Icons.search_rounded, size: 18, color: palette.muted),
                  suffixIcon: _searchController.text.isNotEmpty
                      ? IconButton(
                          icon: Icon(Icons.clear_rounded, size: 18, color: palette.muted),
                          onPressed: () {
                            _searchController.clear();
                            chatProvider.clearWorkspaceSearchResults();
                            setState(() {});
                          },
                        )
                      : null,
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onChanged: (val) {
                  chatProvider.searchWorkspace(val);
                  setState(() {});
                },
              ),
            ),
            const SizedBox(height: 16),
            Flexible(
              child: chatProvider.isSearchingWorkspace
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 48),
                      child: Center(
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: palette.accent,
                        ),
                      ),
                    )
                  : chatProvider.workspaceSearchResults.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.symmetric(vertical: 48),
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  _searchController.text.isEmpty
                                      ? Icons.manage_search_rounded
                                      : Icons.search_off_rounded,
                                  size: 36,
                                  color: palette.muted,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  _searchController.text.isEmpty
                                      ? 'Type a query to search files semantically.'
                                      : 'No matching snippets found.',
                                  style: GoogleFonts.inter(
                                    color: palette.muted,
                                    fontSize: 13.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          itemCount: chatProvider.workspaceSearchResults.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final item = chatProvider.workspaceSearchResults[index];
                            final path = (item['path'] ?? 'Unknown file').toString();
                            final content = (item['content'] ?? '').toString();

                            return AppCard(
                              radius: 12,
                              padding: EdgeInsets.zero,
                              elevated: true,
                              child: ExpansionTile(
                                iconColor: palette.accent,
                                collapsedIconColor: palette.muted,
                                shape: const Border(),
                                collapsedShape: const Border(),
                                leading: Icon(
                                  Icons.description_outlined,
                                  size: 18,
                                  color: palette.accent,
                                ),
                                title: Text(
                                  path.split(RegExp(r'[\\/]')).last,
                                  style: GoogleFonts.inter(
                                    fontWeight: FontWeight.w600,
                                    color: palette.text,
                                    fontSize: 13.5,
                                  ),
                                ),
                                subtitle: Text(
                                  path,
                                  style: GoogleFonts.jetBrainsMono(
                                    color: palette.muted,
                                    fontSize: 11,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.stretch,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.all(12),
                                          decoration: BoxDecoration(
                                            color: palette.background,
                                            borderRadius: BorderRadius.circular(10),
                                            border: Border.all(color: palette.border),
                                          ),
                                          child: Text(
                                            content,
                                            style: GoogleFonts.jetBrainsMono(
                                              color: palette.text,
                                              fontSize: 12,
                                            ),
                                            maxLines: 10,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        Row(
                                          mainAxisAlignment: MainAxisAlignment.end,
                                          children: [
                                            TextButton.icon(
                                              icon: const Icon(Icons.copy_rounded, size: 15),
                                              label: const Text('Copy'),
                                              onPressed: () {
                                                Clipboard.setData(ClipboardData(text: content));
                                                ScaffoldMessenger.of(context).showSnackBar(
                                                  const SnackBar(
                                                    content: Text('Snippet copied to clipboard.'),
                                                    duration: Duration(seconds: 2),
                                                  ),
                                                );
                                              },
                                              style: TextButton.styleFrom(
                                                foregroundColor: palette.muted,
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            ElevatedButton.icon(
                                              icon: const Icon(Icons.input_rounded, size: 15),
                                              label: const Text('Insert context'),
                                              onPressed: () {
                                                widget.onInsert(content);
                                                widget.onClose();
                                              },
                                              style: ElevatedButton.styleFrom(
                                                backgroundColor: palette.buttonBg,
                                                foregroundColor: palette.buttonFg,
                                                elevation: 0,
                                                shape: RoundedRectangleBorder(
                                                  borderRadius: BorderRadius.circular(12),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}
