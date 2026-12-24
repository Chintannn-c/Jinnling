import 'dart:async';
import 'dart:convert';
import 'package:jinnling/widgets/code_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:flutter_animate/flutter_animate.dart';
import '../providers/auth_provider.dart';
import '../providers/chat_provider.dart';
import '../providers/theme_provider.dart';
import '../providers/settings_provider.dart';
import '../theme/app_palette.dart';
import '../widgets/chat_list_tile.dart';
import '../widgets/floating_mascot.dart';
import '../widgets/message_bubble.dart';
import '../widgets/chat_input.dart';
import '../widgets/attachment_button.dart';
import '../widgets/workspace_search_panel.dart';

import '../widgets/plan_questions_sheet.dart';
import '../widgets/diff_approval_modal.dart';
import '../providers/planning_provider.dart';
import '../providers/orchestration_provider.dart';
import '../services/haptic_service.dart';
import '../services/notification_service.dart';
import '../widgets/design/app_primitives.dart';
import '../widgets/thinking_indicator.dart';
import 'settings_screen.dart';

/// Main chat screen with sidebar and reading-first chat area.
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen>
    with TickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final ValueNotifier<bool> _showScrollButton = ValueNotifier<bool>(false);
  bool _isAtBottom = true;
  bool _scrollScheduled = false;
  int? _groupedChatsSignature;
  Map<String, List<dynamic>> _cachedGroupedChats = const {};
  bool _isForceScrolling = false;
  int _lastMessageCount = 0;
  AppLifecycleListener? _lifecycleListener;
  bool _showRightPanel = false;
  bool _isSidebarOpen = true;
  bool _showSearchPanel = false;
  final TextEditingController _searchController = TextEditingController();

  late AnimationController _panelController;
  late Animation<double> _panelAnimation;

  late AnimationController _sidebarController;
  late Animation<double> _sidebarAnimation;

  ChatProvider? _boundChatProvider;
  StreamSubscription<String?>? _navSubscription;

  @override
  void initState() {
    super.initState();
    HapticService.instance.isChatVisible = true;
    _lifecycleListener = AppLifecycleListener(
      onResume: () => HapticService.instance.isAppForeground = true,
      onInactive: () => HapticService.instance.isAppForeground = false,
      onHide: () => HapticService.instance.isAppForeground = false,
      onPause: () => HapticService.instance.isAppForeground = false,
      onDetach: () => HapticService.instance.isAppForeground = false,
    );
    _scrollController.addListener(_onScroll);

    _panelController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
    _panelAnimation = CurvedAnimation(
      parent: _panelController,
      curve: Curves.easeInOutCubic,
    );
    _panelController.value = 0.0;

    _sidebarController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    );
    _sidebarAnimation = CurvedAnimation(
      parent: _sidebarController,
      curve: Curves.easeInOutCubic,
    );
    _sidebarController.value = 1.0;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final cp = context.read<ChatProvider>();
      _boundChatProvider = cp;
      cp.initialize();
      cp.addListener(_handleProviderUpdates);
      cp.streamingText.addListener(_handleStreamingScroll);

      _navSubscription = NotificationService().navigationStream.listen((payload) {
        if (payload != null && mounted) {
          try {
            final Map<String, dynamic> data = jsonDecode(payload);
            final String? chatId = data['chatId'] ?? data['id'];
            if (chatId != null) {
              context.read<ChatProvider>().openChat(chatId);
              if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
                Navigator.pop(context);
              }
            }
          } catch (e) {
            debugPrint('Error parsing notification payload for redirect: $e');
          }
        }
      });
    });
  }

  void _handleProviderUpdates() {
    if (!mounted || _boundChatProvider == null) return;
    final cp = _boundChatProvider!;
    final ap = context.read<AuthProvider>();

    if (cp.errorMessage != null) {
      final error = cp.errorMessage!;
      if (error.contains('Could not validate credentials') ||
          error.contains('401')) {
        ap.signOut();
        cp.clearError();
        return;
      }

      final palette = AppPalette.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error, style: TextStyle(color: palette.text)),
          backgroundColor: palette.surface,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: palette.danger),
          ),
          action: SnackBarAction(
            label: 'Dismiss',
            textColor: palette.danger,
            onPressed: cp.clearError,
          ),
        ),
      );
      cp.clearError();
    }
  }

  void _handleStreamingScroll() {
    if (!mounted || !_isAtBottom || _isForceScrolling || _scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (mounted && _isAtBottom) _scrollToBottom();
    });
  }

  void _onScroll() {
    if (!mounted || !_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final isBottom = pos.maxScrollExtent - pos.pixels <= 80;
    final shouldShowPill = !isBottom && pos.maxScrollExtent > 40;

    _isAtBottom = isBottom;
    if (_showScrollButton.value != shouldShowPill) {
      _showScrollButton.value = shouldShowPill;
    }
  }

  void _scrollToBottom({bool force = false}) {
    if (!mounted || !_scrollController.hasClients) return;
    final cp = context.read<ChatProvider>();
    final maxExtent = _scrollController.position.maxScrollExtent;

    if (force) {
      _isAtBottom = true;
      if (_showScrollButton.value) {
        _showScrollButton.value = false;
      }
      if (MediaQuery.disableAnimationsOf(context)) {
        _scrollController.jumpTo(maxExtent);
      } else {
        _isForceScrolling = true;
        _scrollController
            .animateTo(
              maxExtent,
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
            )
            .whenComplete(() => _isForceScrolling = false);
      }
    } else if (_isAtBottom && !_isForceScrolling) {
      if (maxExtent > _scrollController.position.pixels + 1.0) {
        if (cp.isStreaming) {
          _scrollController.jumpTo(maxExtent);
        } else if (!MediaQuery.disableAnimationsOf(context)) {
          _isForceScrolling = true;
          _scrollController
              .animateTo(
                maxExtent,
                duration: const Duration(milliseconds: 140),
                curve: Curves.easeOutCubic,
              )
              .whenComplete(() => _isForceScrolling = false);
        } else {
          _scrollController.jumpTo(maxExtent);
        }
      }
    } else if (cp.isStreaming && !_showScrollButton.value) {
      _showScrollButton.value = true;
    }
  }

  @override
  void dispose() {
    HapticService.instance.isChatVisible = false;
    _lifecycleListener?.dispose();
    _boundChatProvider?.removeListener(_handleProviderUpdates);
    _boundChatProvider?.streamingText.removeListener(_handleStreamingScroll);
    _navSubscription?.cancel();
    _showScrollButton.dispose();
    _scrollController.dispose();
    _panelController.dispose();
    _sidebarController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _toggleSidebar() {
    setState(() {
      _isSidebarOpen = !_isSidebarOpen;
      if (_isSidebarOpen) {
        _sidebarController.forward();
      } else {
        _sidebarController.reverse();
      }
    });
  }

  // ANIM FIX: Toggle logic for explicit controller
  void _togglePanel() {
    final cp = context.read<ChatProvider>();
    setState(() {
      _showRightPanel = !_showRightPanel;
      if (_showRightPanel) {
        // Suppress Web view if Terminal is opened
        cp.setWebMode(false);
        _panelController.forward();
      } else {
        _panelController.reverse();
      }
    });
  }

  void _toggleWeb() {
    final cp = context.read<ChatProvider>();
    cp.toggleWebMode();

    setState(() {
      _showRightPanel = cp.isWebMode;
      if (cp.isWebMode) {
        _panelController.forward();
      } else {
        _panelController.reverse();
      }
    });
  }

  Map<String, List<dynamic>> _groupChats(List<dynamic> chats) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final last7Days = today.subtract(const Duration(days: 7));

    Map<String, List<dynamic>> groups = {
      'Today': [],
      'Yesterday': [],
      'Previous 7 Days': [],
      'Older': [],
    };

    for (var chat in chats) {
      final localUpdated = chat.updatedAt.toLocal();
      final chatDate = DateTime(
        localUpdated.year,
        localUpdated.month,
        localUpdated.day,
      );
      if (chatDate == today) {
        groups['Today']!.add(chat);
      } else if (chatDate == yesterday) {
        groups['Yesterday']!.add(chat);
      } else if (chatDate.isAfter(last7Days)) {
        groups['Previous 7 Days']!.add(chat);
      } else {
        groups['Older']!.add(chat);
      }
    }

    groups.removeWhere((key, value) => value.isEmpty);
    return groups;
  }

  Widget _buildGroupedChatList(ChatProvider cp, bool isDark) {
    final palette = AppPalette.of(context);
    final chats = cp.filteredChats;
    final signature = Object.hashAll(chats.map((chat) => Object.hash(
          chat.chatId,
          chat.title,
          chat.updatedAt,
          chat.messageCount,
          chat.lastMessageSnippet,
        )));
    if (_groupedChatsSignature != signature) {
      _groupedChatsSignature = signature;
      _cachedGroupedChats = _groupChats(chats);
    }
    final groups = _cachedGroupedChats;

    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: groups.keys.length,
      padding: const EdgeInsets.only(bottom: 12),
      itemBuilder: (context, gIndex) {
        final groupTitle = groups.keys.elementAt(gIndex);
        final groupChats = groups[groupTitle]!;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
              child: Text(
                groupTitle,
                style: GoogleFonts.inter(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: palette.muted,
                ),
              ),
            ),
            ...groupChats.map(
              (chat) => ChatListTile(
                chat: chat,
                isSelected: cp.currentChatId == chat.chatId,
                isDark: isDark,
                onTap: () => cp.openChat(chat.chatId),
                onDelete: () => _confirmDelete(cp, chat.chatId),
              ),
            ),
          ],
        );
      },
    );
  }

  void _confirmDelete(ChatProvider cp, String chatId) {
    final palette = AppPalette.of(context);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: palette.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: palette.border),
        ),
        title: Text(
          'Delete chat?',
          style: GoogleFonts.inter(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            color: palette.text,
          ),
        ),
        content: Text(
          'This conversation will be permanently removed.',
          style: GoogleFonts.inter(fontSize: 14, color: palette.muted),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(
              'Cancel',
              style: GoogleFonts.inter(color: palette.muted),
            ),
          ),
          TextButton(
            onPressed: () {
              cp.deleteChat(chatId);
              Navigator.pop(ctx);
            },
            child: Text(
              'Delete',
              style: GoogleFonts.inter(
                color: palette.danger,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _sendPrompt(
    String prompt, {
    String code = '',
    String error = '',
  }) async {
    final chatProvider = context.read<ChatProvider>();
    if (chatProvider.isMissionMode) {
      final auth = context.read<AuthProvider>();
      final pp = context.read<PlanningProvider>();
      final userId = auth.user?.userId ?? 'anonymous';
      final token = auth.user?.token;
      chatProvider.beginPlanDraftPlaceholder(prompt);
      _scrollToBottom(force: true);
      final questions = await pp.fetchQuestions(
        prompt,
        userId,
        token,
        chatId: chatProvider.currentChatId,
      );
      if (!mounted) return;
      Map<String, String>? answers;
      if (questions.isNotEmpty) {
        chatProvider.updatePlanDraftStages([
          {
            'role': 'questions',
            'state': 'done',
            'detail': 'Ready for ${questions.length} quick answer${questions.length == 1 ? '' : 's'}',
          },
          const {
            'role': 'plan',
            'state': 'waiting',
            'detail': 'Waiting for your answers before generating plan',
          },
        ]);
        answers = await showPlanQuestionsSheet(context, questions: questions);
        if (!mounted || answers == null) {
          pp.dismissQuestions();
          chatProvider.clearPlanDraftPlaceholder(removeUserMessage: true);
          return;
        }
      }
      final answeredCount = answers?.length ?? 0;
      chatProvider.updatePlanDraftStages([
        {
          'role': 'questions',
          'state': 'done',
          'detail': questions.isEmpty
              ? 'No clarifying questions needed'
              : answeredCount > 0
                  ? 'Answered $answeredCount question${answeredCount == 1 ? '' : 's'}'
                  : 'Skipped questions',
        },
        const {
          'role': 'plan',
          'state': 'working',
          'detail': 'Building structured steps and dependencies',
        },
      ]);
      _scrollToBottom(force: true);
      pp
          .generatePlan(
        prompt,
        userId,
        token,
        chatId: chatProvider.currentChatId,
        answers: answers,
      )
          .then((_) async {
        if (!mounted) return;
        chatProvider.clearPlanDraftPlaceholder(removeUserMessage: true);
        final createdChatId = pp.currentPlan?.chatId;
        if (createdChatId != null && createdChatId.isNotEmpty) {
          if (chatProvider.currentChatId != createdChatId) {
            await chatProvider.openChat(createdChatId);
          } else {
            await chatProvider.loadMessages(createdChatId);
          }
          await chatProvider.loadChats();
        }
      }).catchError((_) {
        if (!mounted) return;
        chatProvider.clearPlanDraftPlaceholder(removeUserMessage: true);
        chatProvider.sendMessage(
          prompt: prompt,
          code: code,
          error: error,
        );
      });
    } else {
      final sp = context.read<SettingsProvider>();
      final keys = {
        if (sp.geminiApiKey.isNotEmpty) 'gemini': sp.geminiApiKey,
        if (sp.groqApiKey.isNotEmpty) 'groq': sp.groqApiKey,
        if (sp.openrouterApiKey.isNotEmpty) 'openrouter': sp.openrouterApiKey,
        if (sp.githubApiKey.isNotEmpty) 'github': sp.githubApiKey,
        if (sp.mistralApiKey.isNotEmpty) 'mistral': sp.mistralApiKey,
      };

      chatProvider.sendMessage(
        prompt: prompt,
        code: code,
        error: error,
        temperature: sp.temperature,
        maxTokens: sp.maxTokens.toInt(),
        customApiKeys: keys.isNotEmpty ? keys : null,
      );
    }
    _scrollToBottom(force: true);
  }

  @override
  Widget build(BuildContext context) {
    final themeProvider = context.watch<ThemeProvider>();
    final chatProvider = context.read<ChatProvider>();
    final ap = context.read<AuthProvider>();
    final palette = AppPalette.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isWide = MediaQuery.sizeOf(context).width > 700;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () {
          setState(() {
            _showSearchPanel = !_showSearchPanel;
          });
        },
      },
      child: Scaffold(
      key: _scaffoldKey,
      resizeToAvoidBottomInset: false,
      backgroundColor: palette.background,
      drawer: isWide
          ? null
          : Drawer(
              backgroundColor: palette.surface,
              child: Selector<ChatProvider, ({List<dynamic> chats, String? currentChatId, String query})>(
                selector: (_, cp) => (
                  chats: cp.filteredChats.map((c) => (c.chatId, c.title, c.updatedAt, c.messageCount, c.lastMessageSnippet)).toList(),
                  currentChatId: cp.currentChatId,
                  query: cp.searchQuery,
                ),
                builder: (context, _, _) => _buildSidebar(context.read<ChatProvider>(), ap, isDark),
              ),
            ),
      body: Stack(
        children: [
          Row(
            children: [
              if (isWide)
                SizeTransition(
                  sizeFactor: _sidebarAnimation,
                  axis: Axis.horizontal,
                  alignment: Alignment.centerLeft,
                  child: RepaintBoundary(
                    child: SizedBox(
                      width: 280,
                      child: Selector<ChatProvider, ({List<dynamic> chats, String? currentChatId, String query})>(
                        selector: (_, cp) => (
                          chats: cp.filteredChats.map((c) => (c.chatId, c.title, c.updatedAt, c.messageCount, c.lastMessageSnippet)).toList(),
                          currentChatId: cp.currentChatId,
                          query: cp.searchQuery,
                        ),
                        builder: (context, _, _) => _buildSidebar(context.read<ChatProvider>(), ap, isDark),
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: Column(
                  children: [
                    Selector<ChatProvider, ({String? title, bool isStreaming, bool isOffline})>(
                      selector: (_, cp) => (
                        title: cp.currentChat?.title,
                        isStreaming: cp.isStreaming,
                        isOffline: cp.isOffline,
                      ),
                      builder: (context, headerState, _) => _buildHeader(
                        title: headerState.title ?? 'New Conversation',
                        isStreaming: headerState.isStreaming,
                        isOffline: headerState.isOffline,
                        ap: ap,
                        palette: palette,
                        themeProvider: themeProvider,
                        isDark: isDark,
                        isWide: isWide,
                      ),
                    ),
                    Expanded(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 720),
                          child: Column(
                            children: [
                              Selector<ChatProvider, bool>(
                                selector: (_, cp) => cp.isOffline,
                                builder: (context, isOffline, _) {
                                  if (!isOffline) return const SizedBox.shrink();
                                  return _buildOfflineBanner(
                                    palette: palette,
                                    onDismiss: () => chatProvider.setOffline(false),
                                  );
                                },
                              ),
                              Expanded(
                                child: Stack(
                                  children: [
                                    Selector<
                                      ChatProvider,
                                      ({
                                        int count,
                                        int version,
                                        bool isLoading,
                                        String? streamingId,
                                        bool isOrchestrating,
                                      })
                                    >(
                                      selector: (_, cp) => (
                                        count: cp.messages.length,
                                        version: cp.messagesVersion,
                                        isLoading: cp.isLoading,
                                        streamingId: cp.streamingMessageId,
                                        isOrchestrating: cp.isOrchestrating,
                                      ),
                                      builder: (context, state, _) {
                                        if (state.isLoading) {
                                          return _buildSkeletonLoader(isDark);
                                        }
                                        return state.count == 0
                                            ? _buildEmptyState(palette)
                                            : _buildMessageList(
                                                chatProvider,
                                                isDark,
                                                palette,
                                              );
                                      },
                                    ),
                                    ValueListenableBuilder<bool>(
                                      valueListenable: _showScrollButton,
                                      builder: (_, show, _) {
                                        if (!show) return const SizedBox.shrink();
                                        return Positioned(
                                          left: 0,
                                          right: 0,
                                          bottom: 12,
                                          child: Center(
                                            child: _buildScrollButton(palette),
                                          ),
                                        );
                                      },
                                    ),
                                  ],
                                ),
                              ),
                              _KeyboardInsetPadding(
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                                  child: Selector<ChatProvider, ({String mode, bool isStreaming, bool isUploading})>(
                                    selector: (_, cp) => (
                                      mode: cp.selectedMode,
                                      isStreaming: cp.isStreaming,
                                      isUploading: cp.isUploading,
                                    ),
                                    builder: (context, inputState, _) => ChatInput(
                                      mode: inputState.mode,
                                      isStreaming: inputState.isStreaming,
                                      onToggleTerminal: _togglePanel,
                                      onToggleWeb: _toggleWeb,
                                      isTerminalOpen: _showRightPanel,
                                      isWebOpen: chatProvider.isWebMode,
                                      isDark: isDark,
                                      onStop: chatProvider.stopStreaming,
                                      attachmentButton: AttachmentButton(
                                        isDark: isDark,
                                        isLoading: inputState.isUploading,
                                        onFilesSelected: chatProvider.uploadFiles,
                                        onScanWorkspace: chatProvider.analyzeProject,
                                      ),
                                      onSend: ({required prompt, code = '', error = ''}) {
                                        _sendPrompt(prompt, code: code, error: error);
                                      },
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (isWide)
                SizeTransition(
                  sizeFactor: _panelAnimation,
                  axis: Axis.horizontal,
                  alignment: Alignment.centerRight,
                  child: RepaintBoundary(
                    child: SizedBox(
                      width: MediaQuery.sizeOf(context).width * 0.30,
                      child: Selector<ChatProvider, String>(
                        selector: (_, cp) => cp.latestCode,
                        builder: (context, code, _) => RightCockpitPanel(
                          code: code,
                          language: chatProvider.latestLanguage,
                          isDark: isDark,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          Selector<ChatProvider, Map<String, dynamic>?>(
            selector: (_, cp) => cp.activeApproval,
            builder: (context, approval, _) {
              if (approval == null) return const SizedBox.shrink();
              final reqId = approval['request_id']?.toString() ?? '';
              return DiffApprovalModal(
                approval: approval,
                isDark: isDark,
                onApprove: () => chatProvider.resolveApproval(reqId, true),
                onReject: () => chatProvider.resolveApproval(reqId, false),
              );
            },
          ),
          Selector<ChatProvider, bool>(
            selector: (_, cp) => cp.isSessionExpired,
            builder: (context, isSessionExpired, _) {
              if (!isSessionExpired) return const SizedBox.shrink();
              return Positioned.fill(
                child: Container(
                  color: Colors.black.withValues(alpha: 0.5),
                  child: AppModalCard(
                    maxWidth: 340,
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: palette.chipSurface,
                            shape: BoxShape.circle,
                            border: Border.all(color: palette.border),
                          ),
                          child: Icon(
                            Icons.lock_outline_rounded,
                            color: palette.warning,
                            size: 22,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'Session expired',
                          style: GoogleFonts.inter(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                            color: palette.text,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Please sign in again to continue.',
                          textAlign: TextAlign.center,
                          style: GoogleFonts.inter(
                            fontSize: 13.5,
                            height: 1.45,
                            color: palette.muted,
                          ),
                        ),
                        const SizedBox(height: 20),
                        SizedBox(
                          width: 120,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: LinearProgressIndicator(
                              minHeight: 3,
                              backgroundColor: palette.border,
                              valueColor: AlwaysStoppedAnimation(palette.accent),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            onPressed: chatProvider.completeSessionExpiryNow,
                            style: FilledButton.styleFrom(
                              backgroundColor: palette.accent,
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            child: const Text('Sign in now'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
          if (_showSearchPanel)
            Positioned.fill(
              child: Container(
                color: Colors.black.withValues(alpha: 0.45),
                child: WorkspaceSearchPanel(
                  onClose: () {
                    setState(() {
                      _showSearchPanel = false;
                    });
                  },
                  onInsert: (code) {
                    Clipboard.setData(ClipboardData(text: code));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Code copied to clipboard.'),
                        duration: Duration(seconds: 2),
                      ),
                    );
                  },
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

  Widget _buildHeader({
    required String title,
    required bool isStreaming,
    required bool isOffline,
    required AuthProvider ap,
    required AppPalette palette,
    required ThemeProvider themeProvider,
    required bool isDark,
    required bool isWide,
  }) {
    final statusColor = isOffline
        ? palette.danger
        : (isStreaming ? palette.accent : palette.muted);
    final tooltipText = isOffline
        ? 'Offline'
        : (isStreaming ? 'Assistant is responding' : 'Ready');

    return Container(
      decoration: BoxDecoration(
        color: palette.background,
        border: Border(
          bottom: BorderSide(color: palette.border.withValues(alpha: 0.6)),
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: 56,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                IconButton(
                  onPressed: isWide
                      ? _toggleSidebar
                      : () => _scaffoldKey.currentState?.openDrawer(),
                  icon: Icon(
                    isWide && _isSidebarOpen
                        ? Icons.menu_open_rounded
                        : Icons.menu_rounded,
                    size: 20,
                    color: palette.text,
                  ),
                  tooltip: isWide
                      ? (_isSidebarOpen ? 'Collapse Sidebar' : 'Expand Sidebar')
                      : 'Menu',
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.inter(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: palette.text,
                    ),
                  ),
                ),
                Tooltip(
                  message: tooltipText,
                  triggerMode: TooltipTriggerMode.tap,
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: statusColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => themeProvider.toggleTheme(context),
                  icon: Icon(
                    isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
                    size: 19,
                    color: palette.muted,
                  ),
                  tooltip: isDark ? 'Switch to light theme' : 'Switch to dark theme',
                ),
                const SizedBox(width: 4),
                InkWell(
                  onTap: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const SettingsScreen()),
                    );
                  },
                  borderRadius: BorderRadius.circular(20),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (MediaQuery.sizeOf(context).width >= 420) ...[
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 140),
                            child: Text(
                              (ap.user?.fullName?.trim().isNotEmpty ?? false)
                                  ? ap.user!.fullName!.trim()
                                  : (ap.user?.email.split('@').first ?? 'Account'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.inter(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: palette.text,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        CircleAvatar(
                          radius: 15,
                          backgroundColor: palette.surface,
                          backgroundImage: ap.user?.pictureUrl != null
                              ? NetworkImage(ap.user!.pictureUrl!)
                              : null,
                          child: ap.user?.pictureUrl == null
                              ? ((ap.user?.fullName?.trim().isNotEmpty ?? false)
                                  ? Text(
                                      ap.user!.fullName!.trim()[0].toUpperCase(),
                                      style: GoogleFonts.inter(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: palette.accent,
                                      ),
                                    )
                                  : Icon(
                                      Icons.person_outline_rounded,
                                      size: 16,
                                      color: palette.muted,
                                    ))
                              : null,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOfflineBanner({
    required AppPalette palette,
    required VoidCallback onDismiss,
  }) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off_rounded, size: 16, color: palette.muted),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Offline: check your connection to continue streaming.',
              style: GoogleFonts.inter(fontSize: 12.5, color: palette.muted),
            ),
          ),
          TextButton(
            onPressed: onDismiss,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              'Dismiss',
              style: GoogleFonts.inter(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: palette.accent,
              ),
            ),
          ),
        ],
      ),
    );
  }



  Widget _buildSidebar(ChatProvider cp, AuthProvider ap, bool isDark) {
    final palette = AppPalette.of(context);
    return Container(
      width: 280,
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border(
          right: BorderSide(color: palette.border),
        ),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 16),
            child: Row(
              children: [
                Image.asset(
                  'assets/icon/jinnling_adaptive_foreground.png',
                  width: 32,
                  height: 32,
                  cacheWidth: 96,
                  cacheHeight: 96,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => Icon(
                    Icons.auto_awesome_rounded,
                    size: 20,
                    color: palette.accent,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  'Jinnling',
                  style: GoogleFonts.inter(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: palette.text,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: OutlinedButton(
              onPressed: cp.newChat,
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: palette.border),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                minimumSize: const Size(double.infinity, 44),
                backgroundColor: palette.chipSurface,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.add_rounded, size: 18, color: palette.accent),
                  const SizedBox(width: 8),
                  Text(
                    'New Chat',
                    style: GoogleFonts.inter(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: palette.text,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Container(
              height: 40,
              decoration: BoxDecoration(
                color: palette.background,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: palette.border),
              ),
              child: TextField(
                controller: _searchController,
                onChanged: cp.setSearchQuery,
                style: GoogleFonts.inter(fontSize: 13, color: palette.text),
                decoration: InputDecoration(
                  hintText: 'Search chats...',
                  hintStyle: GoogleFonts.inter(
                    color: palette.muted,
                    fontSize: 13,
                  ),
                  prefixIcon: Icon(
                    Icons.search_rounded,
                    size: 16,
                    color: palette.muted,
                  ),
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 10),
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => cp.loadChats(),
              child: cp.filteredChats.isEmpty
                  ? SingleChildScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 40),
                        child: Center(
                          child: Text(
                            cp.searchQuery.isEmpty
                                ? 'No chats yet'
                                : 'No results found',
                            style: GoogleFonts.inter(
                              fontSize: 13,
                              color: palette.muted,
                            ),
                          ),
                        ),
                      ),
                    )
                  : _buildGroupedChatList(cp, isDark),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMessageList(
    ChatProvider cp,
    bool isDark,
    AppPalette palette,
  ) {
    if (!cp.isLoading && cp.messages.isNotEmpty) {
      final hasNewMessage = cp.messages.length != _lastMessageCount;
      _lastMessageCount = cp.messages.length;
      if (hasNewMessage) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scrollToBottom();
        });
      }
    } else if (cp.messages.isEmpty) {
      _lastMessageCount = 0;
    }

    final showOrchestratingInline =
        cp.isOrchestrating && !cp.isStreaming;
    final totalItems =
        cp.messages.length + (showOrchestratingInline ? 1 : 0);

    return RefreshIndicator(
      onRefresh: () async {
        if (cp.currentChatId != null) {
          await cp.loadMessages(cp.currentChatId!);
        }
      },
      child: NotificationListener<UserScrollNotification>(
        onNotification: (notification) {
          // Immediately pause auto-scroll the moment the user scrolls upward.
          if (notification.direction == ScrollDirection.forward) {
            _isAtBottom = false;
            _isForceScrolling = false;
          }
          return false;
        },
        child: SelectionArea(
          child: ListView.separated(
            physics: const AlwaysScrollableScrollPhysics(),
            controller: _scrollController,
            scrollCacheExtent: const ScrollCacheExtent.pixels(600),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
            itemCount: totalItems,
            separatorBuilder: (_, _) => const SizedBox(height: 32),
            itemBuilder: (context, index) {
              if (showOrchestratingInline && index == cp.messages.length) {
                return const Align(
                  alignment: Alignment.centerLeft,
                  child: ThinkingIndicator(),
                );
              }

              final msg = cp.messages[index];
              final isActivelyStreaming =
                  cp.isStreaming && cp.streamingMessageId == msg.messageId;
              return MessageBubble(
                key: ValueKey(msg.messageId),
                message: msg,
                isDark: isDark,
                isStreaming: isActivelyStreaming,
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildSkeletonLoader(bool isDark) {
    return ListView.builder(
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
      itemCount: 4,
      itemBuilder: (context, index) {
        final palette = AppPalette.of(context);
        final lineColor = palette.border.withValues(alpha: 0.6);
        final isUser = index % 2 == 0;
        final disableAnimations = MediaQuery.disableAnimationsOf(context);
        final card = Container(
              width: isUser ? 180 : 320,
              height: isUser ? 60 : 110,
              decoration: BoxDecoration(
                color: palette.chipSurface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: palette.border),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: isUser ? 100 : 140,
                      height: 10,
                      decoration: BoxDecoration(
                        color: lineColor,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      width: isUser ? 140 : 260,
                      height: 10,
                      decoration: BoxDecoration(
                        color: lineColor,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    if (!isUser) ...[
                      const SizedBox(height: 8),
                      Container(
                        width: 200,
                        height: 10,
                        decoration: BoxDecoration(
                          color: lineColor,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
        return Align(
          alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8.0),
            child: RepaintBoundary(
              child: disableAnimations
                  ? card
                  : card
                      .animate(onPlay: (controller) => controller.repeat())
                      .fade(
                        duration: const Duration(milliseconds: 1500),
                        begin: 0.3,
                        end: 0.6,
                        curve: Curves.easeInOut,
                      ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildEmptyState(AppPalette palette) {
    const starterPrompts = <String>[
      'Help me debug an error',
      'Review this code for issues',
      'Plan a feature implementation',
    ];
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            const RepaintBoundary(child: FloatingMascot()),
            const SizedBox(height: 12),
            Text(
              'What are you building?',
              textAlign: TextAlign.center,
              style: GoogleFonts.sourceSerif4(
                fontSize: 25,
                fontWeight: FontWeight.w600,
                color: palette.text,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Ask a question or choose a starting point.',
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                fontSize: 14,
                height: 1.5,
                color: palette.muted,
              ),
            ),
            const SizedBox(height: 20),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: starterPrompts
                  .map(
                    (prompt) => ActionChip(
                      label: Text(prompt),
                      avatar: Icon(
                        prompt.startsWith('Help')
                            ? Icons.bug_report_outlined
                            : prompt.startsWith('Review')
                                ? Icons.fact_check_outlined
                                : Icons.account_tree_outlined,
                        size: 16,
                        color: palette.accent,
                      ),
                      backgroundColor: palette.surface,
                      side: BorderSide(color: palette.border),
                      labelStyle: GoogleFonts.inter(
                        fontSize: 12.5,
                        color: palette.text,
                      ),
                      onPressed: () => _sendPrompt(
                        prompt,
                        code: '',
                        error: '',
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildScrollButton(AppPalette palette) {
    return Material(
      color: palette.surface,
      elevation: 2,
      borderRadius: BorderRadius.circular(24),
      child: InkWell(
        onTap: () => _scrollToBottom(force: true),
        borderRadius: BorderRadius.circular(24),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: palette.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.arrow_downward_rounded,
                color: palette.accent,
                size: 16,
              ),
              const SizedBox(width: 6),
              Text(
                'Scroll to latest',
                style: GoogleFonts.inter(
                  color: palette.text,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================
// DYNAMIC TABBED RIGHT PANEL (Cockpit panel: Code + Telemetry)
// ============================================================

class RightCockpitPanel extends StatefulWidget {
  final String code;
  final String language;
  final bool isDark;

  const RightCockpitPanel({
    super.key,
    required this.code,
    required this.language,
    required this.isDark,
  });

  @override
  State<RightCockpitPanel> createState() => _RightCockpitPanelState();
}

class _RightCockpitPanelState extends State<RightCockpitPanel>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);

    return Container(
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border(
          left: BorderSide(color: palette.border),
        ),
      ),
      child: Column(
        children: [
          SafeArea(
            bottom: false,
            child: Container(
              height: 48,
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: palette.border),
                ),
              ),
              child: TabBar(
                controller: _tabController,
                indicatorColor: palette.accent,
                labelColor: palette.text,
                unselectedLabelColor: palette.muted,
                labelStyle: GoogleFonts.inter(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
                tabs: const [
                  Tab(text: 'Code', icon: Icon(Icons.code_rounded, size: 16)),
                  Tab(text: 'Telemetry', icon: Icon(Icons.hub_outlined, size: 16)),
                ],
              ),
            ),
          ),
          Expanded(
            child: TabBarView(
              controller: _tabController,
              children: [
                CodePanel(
                  code: widget.code,
                  language: widget.language,
                  isDark: widget.isDark,
                ),
                _OrchestrationTelemetryTab(isDark: widget.isDark),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OrchestrationTelemetryTab extends StatelessWidget {
  final bool isDark;
  const _OrchestrationTelemetryTab({required this.isDark});

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);

    return MultiProvider(
      providers: [
        ChangeNotifierProvider<OrchestrationProvider>(
          create: (_) => OrchestrationProvider()..startPolling(),
        ),
      ],
      child: Consumer<OrchestrationProvider>(
        builder: (context, orch, _) {
          return SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildHUDCard(
                  palette: palette,
                  title: 'Orchestration',
                  child: Row(
                    children: [
                      _buildHUDMetric(palette, 'Runs', '${orch.totalOrchestrations}'),
                      _buildHUDMetric(palette, 'Agent calls', '${orch.totalAgentCalls}'),
                      _buildHUDMetric(palette, 'Blocked', '${orch.blocked}', valueColor: orch.blocked > 0 ? palette.danger : palette.text),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                _buildHUDCard(
                  palette: palette,
                  title: 'Agents',
                  child: Selector<ChatProvider, ({bool plan, bool deep})>(
                    selector: (_, cp) => (
                      plan: cp.isMissionMode,
                      deep: cp.useParallelOrchestration,
                    ),
                    builder: (_, modes, _) {
                      final activePills = <Widget>[
                        if (modes.plan) const AppPill(label: 'Planner'),
                        if (modes.deep) ...const [
                          AppPill(label: 'Architect'),
                          AppPill(label: 'Coder'),
                          AppPill(label: 'Auditor'),
                        ],
                      ];
                      if (activePills.isEmpty) {
                        return Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: const [AppPill(label: 'Standard chat')],
                        );
                      }
                      return Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: activePills,
                      );
                    },
                  ),
                ),
                const SizedBox(height: 12),
                _buildHUDCard(
                  palette: palette,
                  title: 'File Security',
                  child: Column(
                    children: [
                      _socRow(palette, 'Clean files', '${orch.clean}', palette.accent),
                      _socRow(palette, 'Blocked threats', '${orch.blocked}', palette.danger),
                      _socRow(palette, 'Flagged keys', '${orch.flagged}', palette.warning),
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: orch.totalScanned > 0
                              ? (orch.clean / orch.totalScanned).clamp(0.0, 1.0)
                              : 1.0,
                          minHeight: 4,
                          backgroundColor: palette.border,
                          valueColor: AlwaysStoppedAnimation(palette.accent),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                if (orch.approvals.isNotEmpty) ...[
                  _buildHUDCard(
                    palette: palette,
                    title: 'Pending approvals',
                    child: Column(
                      children: orch.approvals.map((a) {
                        return Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: palette.chipSurface,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: palette.border),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.shield_outlined, size: 16, color: palette.warning),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '${a['agent']} · ${a['action']}',
                                  style: GoogleFonts.inter(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                    color: palette.text,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              IconButton(
                                icon: Icon(Icons.check_circle_outline, color: palette.accent, size: 18),
                                onPressed: () {
                                  HapticFeedback.selectionClick();
                                  orch.resolveApproval(a['request_id'], true);
                                },
                                constraints: const BoxConstraints(),
                                padding: const EdgeInsets.all(4),
                              ),
                              IconButton(
                                icon: Icon(Icons.cancel_outlined, color: palette.danger, size: 18),
                                onPressed: () {
                                  HapticFeedback.selectionClick();
                                  orch.resolveApproval(a['request_id'], false);
                                },
                                constraints: const BoxConstraints(),
                                padding: const EdgeInsets.all(4),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                _buildHUDCard(
                  palette: palette,
                  title: 'Recent events',
                  child: Container(
                    height: 180,
                    decoration: BoxDecoration(
                      color: palette.background,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: palette.border),
                    ),
                    padding: const EdgeInsets.all(10),
                    child: ListView.builder(
                      itemCount: (orch.auditData['recent_events'] as List?)?.length ?? 0,
                      itemBuilder: (context, index) {
                        final events = orch.auditData['recent_events'] as List;
                        final e = events[events.length - 1 - index];
                        final type = e['event_type'] ?? 'THINK';
                        final agent = e['agent_name'] ?? 'Planner';
                        final action = e['action'] ?? '';
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(
                            children: [
                              AppPill(label: type.toString()),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '$agent · $action',
                                  style: GoogleFonts.inter(
                                    fontSize: 11.5,
                                    color: palette.muted,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildHUDCard({
    required AppPalette palette,
    required String title,
    required Widget child,
  }) {
    return AppCard(
      radius: 16,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: GoogleFonts.inter(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: palette.muted,
            ),
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }

  Widget _buildHUDMetric(
    AppPalette palette,
    String label,
    String value, {
    Color? valueColor,
  }) {
    return Expanded(
      child: Column(
        children: [
          Text(
            value,
            style: GoogleFonts.jetBrainsMono(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: valueColor ?? palette.text,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: GoogleFonts.inter(fontSize: 11, color: palette.muted),
          ),
        ],
      ),
    );
  }

  Widget _socRow(AppPalette palette, String label, String value, Color color) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Text(label, style: GoogleFonts.inter(fontSize: 12, color: palette.muted)),
          const Spacer(),
          Text(
            value,
            style: GoogleFonts.jetBrainsMono(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

/// Isolates keyboard bottom-inset rebuilds strictly to the composer wrapper so
/// the message list, header, and sidebar never rebuild per keyboard frame.
class _KeyboardInsetPadding extends StatelessWidget {
  final Widget child;
  const _KeyboardInsetPadding({required this.child});

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: child,
    );
  }
}
