import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../models/chat.dart';
import '../providers/auth_provider.dart';
import '../providers/chat_provider.dart';
import '../theme/app_palette.dart';
import '../widgets/chat_list_tile.dart';
import '../widgets/design/app_primitives.dart';

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  String _searchQuery = '';
  Timer? _searchDebounce;
  bool _isFetchingMore = false;
  bool _hasMore = true;
  String? _loadMoreError;
  int _page = 1;
  static const int _limit = 20;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final chatProvider = context.read<ChatProvider>();
      if (chatProvider.chats.isEmpty) {
        chatProvider.loadChats();
      }
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_hasMore || _isFetchingMore || _searchQuery.isNotEmpty) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      _loadNextPage();
    }
  }

  Future<void> _refresh() async {
    _page = 1;
    _hasMore = true;
    _loadMoreError = null;
    await context.read<ChatProvider>().loadChats();
  }

  Future<void> _loadNextPage() async {
    final userId = context.read<AuthProvider>().user?.userId;
    if (userId == null) return;

    setState(() {
      _isFetchingMore = true;
      _loadMoreError = null;
    });
    try {
      final nextPage = _page + 1;
      final chats = await context.read<ChatProvider>().getChatsFromApi(
            userId,
            page: nextPage,
            limit: _limit,
          );
      if (!mounted) return;
      if (chats.isEmpty) {
        setState(() => _hasMore = false);
      } else {
        await context.read<ChatProvider>().appendChats(chats);
        setState(() {
          _page = nextPage;
          if (chats.length < _limit) _hasMore = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loadMoreError = 'Could not load more conversations.');
      }
    } finally {
      if (mounted) {
        setState(() => _isFetchingMore = false);
      }
    }
  }

  Future<void> _confirmDelete(BuildContext context, Chat chat) async {
    final palette = AppPalette.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppModalCard(
        maxWidth: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Delete conversation',
              style: GoogleFonts.inter(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: palette.text,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Remove "${chat.title.isEmpty ? 'Untitled chat' : chat.title}"? This cannot be undone.',
              style: GoogleFonts.inter(
                fontSize: 13,
                height: 1.45,
                color: palette.muted,
              ),
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(false),
                  child: Text(
                    'Cancel',
                    style: GoogleFonts.inter(color: palette.muted),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: palette.danger,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    'Delete',
                    style: GoogleFonts.inter(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );

    if (confirmed == true && context.mounted) {
      await context.read<ChatProvider>().deleteChat(chat.chatId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);

    return AppScaffold(
      title: 'History',
      maxWidth: 760,
      actions: [
        IconButton(
          tooltip: 'New chat',
          onPressed: () {
            context.read<ChatProvider>().newChat();
            Navigator.of(context).pop();
          },
          icon: Icon(Icons.add_rounded, color: palette.text),
        ),
      ],
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              controller: _searchController,
              onChanged: (value) {
                _searchDebounce?.cancel();
                _searchDebounce = Timer(const Duration(milliseconds: 400), () {
                  if (mounted) {
                    setState(() => _searchQuery = value.trim().toLowerCase());
                  }
                });
              },
              style: GoogleFonts.inter(fontSize: 14, color: palette.text),
              decoration: InputDecoration(
                hintText: 'Search conversations...',
                hintStyle:
                    GoogleFonts.inter(fontSize: 14, color: palette.muted),
                prefixIcon:
                    Icon(Icons.search_rounded, size: 18, color: palette.muted),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        tooltip: 'Clear search',
                        onPressed: () {
                          _searchDebounce?.cancel();
                          _searchController.clear();
                          setState(() => _searchQuery = '');
                        },
                        icon: Icon(Icons.close_rounded,
                            size: 18, color: palette.muted),
                      )
                    : null,
                filled: true,
                fillColor: palette.surface,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: palette.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: palette.accent, width: 1.5),
                ),
              ),
            ),
          ),
          Expanded(
            child: Consumer<ChatProvider>(
              builder: (context, chatProvider, _) {
                final items = _searchQuery.isEmpty
                    ? chatProvider.chats
                    : chatProvider.chats.where((c) {
                        return c.title.toLowerCase().contains(_searchQuery) ||
                            (c.lastMessageSnippet
                                    ?.toLowerCase()
                                    .contains(_searchQuery) ??
                                false);
                      }).toList();

                if (chatProvider.isLoading && chatProvider.chats.isEmpty) {
                  return Center(
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: palette.accent,
                    ),
                  );
                }

                if (items.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              color: palette.surface,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: palette.border),
                            ),
                            child: Icon(
                              Icons.chat_bubble_outline_rounded,
                              size: 22,
                              color: palette.muted,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            _searchQuery.isEmpty
                                ? 'No conversations yet'
                                : 'No matching conversations',
                            style: GoogleFonts.inter(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: palette.text,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _searchQuery.isEmpty
                                ? 'Start a new chat to see your history here.'
                                : 'Try a different keyword.',
                            style: GoogleFonts.inter(
                              fontSize: 13,
                              color: palette.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }

                return RefreshIndicator(
                  color: palette.accent,
                  onRefresh: _refresh,
                  child: ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                    itemCount: items.length +
                        ((_isFetchingMore || _loadMoreError != null) ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index == items.length) {
                        if (_loadMoreError != null && !_isFetchingMore) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  _loadMoreError!,
                                  style: GoogleFonts.inter(
                                    fontSize: 12.5,
                                    color: palette.danger,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                TextButton(
                                  onPressed: _loadNextPage,
                                  child: Text(
                                    'Retry',
                                    style: GoogleFonts.inter(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: palette.accent,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          child: Center(
                            child: SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: palette.accent,
                              ),
                            ),
                          ),
                        );
                      }

                      final chat = items[index];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: ChatListTile(
                          chat: chat,
                          isSelected: chatProvider.currentChatId == chat.chatId,
                          isDark: palette.isDark,
                          onTap: () {
                            chatProvider.openChat(chat.chatId);
                            Navigator.of(context).pop();
                          },
                          onDelete: () => _confirmDelete(context, chat),
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
