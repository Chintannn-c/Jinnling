import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import '../../config/api_config.dart';
import '../../models/notification_model.dart';
import '../../models/plan_model.dart';
import '../../providers/auth_provider.dart';
import '../../theme/app_palette.dart';
import '../../widgets/design/app_primitives.dart';

class StoragePage extends StatefulWidget {
  const StoragePage({super.key});

  @override
  State<StoragePage> createState() => _StoragePageState();
}

class _StoragePageState extends State<StoragePage> {
  int _uploadsBytes = 0;
  int _uploadsCount = 0;
  int _conversationsBytes = 0;
  int _chatsCount = 0;
  int _messagesCount = 0;
  int _totalBytes = 0;
  int _quotaBytes = 5 * 1024 * 1024 * 1024;
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadUsage());
  }

  Future<void> _loadUsage() async {
    final token = context.read<AuthProvider>().user?.token;
    if (token == null || token.isEmpty) {
      setState(() {
        _isLoading = false;
        _error = 'Sign in to view server storage usage.';
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _error = null;
    });

    try {
      final response = await http.get(
        Uri.parse('${ApiConfig.baseUrl}/api/auth/storage/usage'),
        headers: {'Authorization': 'Bearer $token'},
      );
      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode}');
      }
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _uploadsBytes = (data['uploads_bytes'] as num?)?.toInt() ?? 0;
        _uploadsCount = (data['uploads_count'] as num?)?.toInt() ?? 0;
        _conversationsBytes = (data['conversations_bytes'] as num?)?.toInt() ?? 0;
        _chatsCount = (data['chats_count'] as num?)?.toInt() ?? 0;
        _messagesCount = (data['messages_count'] as num?)?.toInt() ?? 0;
        _totalBytes = (data['total_bytes'] as num?)?.toInt() ?? 0;
        _quotaBytes = (data['quota_bytes'] as num?)?.toInt() ?? (5 * 1024 * 1024 * 1024);
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _error = 'Could not load storage usage: $e';
      });
    }
  }

  Future<void> _optimizeDatabase() async {
    try {
      if (Hive.isBoxOpen('plans_box')) {
        await Hive.box<PlanModel>('plans_box').compact();
      }
      if (Hive.isBoxOpen('notifications_box')) {
        await Hive.box<NotificationModel>('notifications_box').compact();
      }
      if (mounted) _showStatus('Local cache compacted.');
    } catch (e) {
      if (mounted) _showStatus('Could not compact cache: $e', isError: true);
    }
  }

  Future<void> _deleteUploads() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove uploaded files?'),
        content: Text('This permanently deletes $_uploadsCount uploaded file(s) from the server. Your chats remain intact.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final token = context.read<AuthProvider>().user?.token;
    if (token == null) return;
    try {
      final response = await http.delete(
        Uri.parse('${ApiConfig.baseUrl}/api/auth/storage/uploads'),
        headers: {'Authorization': 'Bearer $token'},
      );
      if (response.statusCode != 200) throw Exception('HTTP ${response.statusCode}');
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      await _loadUsage();
      if (mounted) _showStatus('Removed ${data['deleted_count'] ?? 0} uploaded file(s).');
    } catch (e) {
      if (mounted) _showStatus('Failed to remove uploads: $e', isError: true);
    }
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  double get _progress =>
      _quotaBytes > 0 ? (_totalBytes / _quotaBytes).clamp(0.0, 1.0) : 0.0;

  void _showStatus(String msg, {bool isError = false}) {
    final palette = AppPalette.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg, style: GoogleFonts.inter(fontSize: 13)),
        backgroundColor: isError ? palette.danger : palette.surface,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);

    return AppScaffold(
      title: 'Storage & Cache',
      maxWidth: 760,
      actions: [
        IconButton(
          onPressed: _isLoading ? null : _loadUsage,
          icon: Icon(Icons.refresh_rounded, color: palette.muted),
          tooltip: 'Refresh usage',
        ),
      ],
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          AppCard(
            child: _isLoading
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2, color: palette.accent),
                      ),
                    ),
                  )
                : _error != null
                    ? Column(
                        children: [
                          Text(_error!, style: GoogleFonts.inter(fontSize: 13, color: palette.danger)),
                          const SizedBox(height: 8),
                          TextButton(onPressed: _loadUsage, child: const Text('Retry')),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                '${_formatBytes(_totalBytes)} used',
                                style: GoogleFonts.inter(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w600,
                                  color: palette.text,
                                ),
                              ),
                              const Spacer(),
                              Text(
                                '${(_progress * 100).toStringAsFixed(2)}% of ${_formatBytes(_quotaBytes)}',
                                style: GoogleFonts.jetBrainsMono(
                                  fontSize: 12,
                                  color: palette.muted,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: _progress,
                              minHeight: 6,
                              backgroundColor: palette.border,
                              color: palette.accent,
                            ),
                          ),
                          const SizedBox(height: 16),
                          _storageRow(palette, 'Uploaded files ($_uploadsCount)', _formatBytes(_uploadsBytes)),
                          _storageRow(palette, 'Conversations ($_chatsCount chats, $_messagesCount msgs)', _formatBytes(_conversationsBytes)),
                        ],
                      ),
          ),

          const AppSectionLabel('Cleanup'),
          AppCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                _cleanupRow(
                  palette,
                  'Compact local cache',
                  'Reclaim unused Hive database space on this device',
                  Icons.memory_rounded,
                  _optimizeDatabase,
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                _cleanupRow(
                  palette,
                  'Remove uploaded files',
                  'Permanently delete your uploaded files on the server',
                  Icons.delete_sweep_outlined,
                  _deleteUploads,
                  isDanger: true,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _storageRow(AppPalette palette, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(
            child: Text(label, style: GoogleFonts.inter(fontSize: 13, color: palette.muted)),
          ),
          Text(
            value,
            style: GoogleFonts.jetBrainsMono(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: palette.text,
            ),
          ),
        ],
      ),
    );
  }

  Widget _cleanupRow(
    AppPalette palette,
    String title,
    String desc,
    IconData icon,
    VoidCallback onClean, {
    bool isDanger = false,
  }) {
    final tint = isDanger ? palette.danger : palette.accent;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Icon(icon, size: 18, color: tint),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: palette.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(desc, style: GoogleFonts.inter(fontSize: 12, color: palette.muted)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: onClean,
            style: TextButton.styleFrom(
              foregroundColor: tint,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: BorderSide(color: palette.border),
              ),
            ),
            child: Text(
              'Clean',
              style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}
