import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import '../../config/api_config.dart';
import '../../providers/auth_provider.dart';
import '../../providers/settings_provider.dart';
import '../../theme/app_palette.dart';
import '../../widgets/design/app_primitives.dart';
import '../../widgets/settings/settings_toggle.dart';

class AccountPage extends StatefulWidget {
  const AccountPage({super.key});

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  bool _isLoading = true;
  bool _syncing = false;
  bool _syncFailed = false;

  String _fullName = 'Jinnling User';
  String _email = '';
  String? _pictureUrl;
  bool _twoFactor = false;
  bool _biometric = true;

  Map<String, dynamic> _connections = {
    'Google': true,
    'GitHub': false,
    'OpenRouter': true,
    'Groq': true,
  };
  Map<String, dynamic> _usage = {'used': 0, 'limit': 0};
  bool _showKeyPanel = false;

  @override
  void initState() {
    super.initState();
    _fetchProfile();
  }

  Future<void> _fetchProfile({bool background = false}) async {
    setState(() {
      if (!background) {
        _isLoading = true;
      } else {
        _syncing = true;
      }
      _syncFailed = false;
    });

    final token = context.read<AuthProvider>().user?.token;
    try {
      final response = await http
          .get(
            Uri.parse('${ApiConfig.baseUrl}/api/auth/profile'),
            headers: {
              'Content-Type': 'application/json',
              'Bypass-Tunnel-Reminder': 'true',
              'ngrok-skip-browser-warning': 'true',
              if (token != null) 'Authorization': 'Bearer $token',
            },
          )
          .timeout(const Duration(seconds: 8));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        if (!mounted) return;
        setState(() {
          _fullName = data['full_name'] ?? _fullName;
          _email = data['email'] ?? _email;
          _pictureUrl = data['picture_url'];
          _twoFactor = data['two_factor'] ?? false;
          _biometric = data['biometric'] ?? true;
          _connections =
              Map<String, dynamic>.from(data['connections'] ?? _connections);
          _usage = Map<String, dynamic>.from(data['usage'] ?? _usage);
          _isLoading = false;
          _syncing = false;
        });
      } else {
        throw Exception('Server error: ${response.statusCode}');
      }
    } catch (_) {
      if (!mounted) return;
      final fallbackUser = context.read<AuthProvider>().user;
      setState(() {
        if (fallbackUser != null) {
          _fullName = fallbackUser.fullName ?? _fullName;
          _email = fallbackUser.email;
          _pictureUrl ??= fallbackUser.pictureUrl;
        }
        _isLoading = false;
        _syncing = false;
        _syncFailed = true;
      });
    }
  }

  Future<void> _updateSecuritySettings(
    bool twoFactor,
    bool biometric, {
    String? code,
  }) async {
    setState(() {
      _syncing = true;
      _syncFailed = false;
    });

    final token = context.read<AuthProvider>().user?.token;
    try {
      final response = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/auth/security/update'),
        headers: {
          'Content-Type': 'application/json',
          if (token != null) 'Authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'two_factor': twoFactor,
          'biometric': biometric,
          'code': ?code,
        }),
      );

      if (response.statusCode == 200) {
        if (!mounted) return;
        setState(() {
          _twoFactor = twoFactor;
          _biometric = biometric;
          _syncing = false;
        });
        _fetchProfile(background: true);
      } else {
        throw Exception('Sync failed: ${response.statusCode}');
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _syncing = false;
        _syncFailed = true;
      });
      _showToast('Could not update security setting.', isError: true);
    }
  }

  Future<String?> _sendGmailVerificationCode() async {
    final ap = context.read<AuthProvider>();
    final token = ap.user?.token;
    final userEmail = ap.user?.email ?? _email;

    try {
      final response = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/auth/security/send-code'),
        headers: {
          'Content-Type': 'application/json',
          if (token != null) 'Authorization': 'Bearer $token',
        },
        body: jsonEncode({'email': userEmail}),
      );
      if (response.statusCode == 200) {
        _showToast('Verification code sent to $userEmail');
        return null;
      }
      throw Exception('Status ${response.statusCode}');
    } catch (_) {
      _showToast('Failed to send verification code.', isError: true);
      return null;
    }
  }

  Future<void> _toggleProviderOnBackend(String provider, bool connected) async {
    setState(() {
      _connections[provider] = connected;
      _syncing = true;
    });

    final token = context.read<AuthProvider>().user?.token;
    try {
      final response = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/auth/providers/toggle'),
        headers: {
          'Content-Type': 'application/json',
          if (token != null) 'Authorization': 'Bearer $token',
        },
        body: jsonEncode({'provider': provider, 'connected': connected}),
      );
      if (response.statusCode == 200) {
        if (mounted) setState(() => _syncing = false);
        _fetchProfile(background: true);
      } else {
        throw Exception('Status ${response.statusCode}');
      }
    } catch (_) {
      if (mounted) {
        setState(() => _syncing = false);
        _showToast('Could not update provider connection.', isError: true);
        _fetchProfile(background: true);
      }
    }
  }

  Future<void> _exportGdprData() async {
    _showToast('Preparing data export...');
    final token = context.read<AuthProvider>().user?.token;

    try {
      final response = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/auth/privacy/export'),
        headers: {
          'Content-Type': 'application/json',
          if (token != null) 'Authorization': 'Bearer $token',
        },
      );
      if (response.statusCode != 200) {
        throw Exception('Status ${response.statusCode}');
      }

      final prettyJson =
          const JsonEncoder.withIndent('  ').convert(jsonDecode(response.body));
      if (!mounted) return;

      final palette = AppPalette.of(context);
      await showDialog<void>(
        context: context,
        builder: (ctx) => AppModalCard(
          maxWidth: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Data export ready',
                style: GoogleFonts.inter(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Your profile, transcripts, and configuration export.',
                style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
              ),
              const SizedBox(height: 12),
              Container(
                height: 180,
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: palette.chipSurface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: palette.border),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    prettyJson,
                    style: GoogleFonts.jetBrainsMono(
                      fontSize: 11,
                      color: palette.text,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: prettyJson));
                      Navigator.of(ctx).pop();
                      _showToast('Export JSON copied to clipboard.');
                    },
                    child: Text(
                      'Copy JSON',
                      style: GoogleFonts.inter(
                        fontWeight: FontWeight.w600,
                        color: palette.accent,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppPalette.ctaBg,
                      foregroundColor: AppPalette.ctaFg,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: Text(
                      'Close',
                      style: GoogleFonts.inter(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    } catch (_) {
      _showToast('Failed to export data.', isError: true);
    }
  }

  Future<void> _clearAiMemoryTranscripts() async {
    _showToast('Clearing contextual memory...');
    final token = context.read<AuthProvider>().user?.token;
    try {
      final response = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/auth/privacy/clear-memory'),
        headers: {
          'Content-Type': 'application/json',
          if (token != null) 'Authorization': 'Bearer $token',
        },
      );
      if (response.statusCode == 200) {
        _showToast('Memory transcripts cleared.');
        _fetchProfile(background: true);
      } else {
        throw Exception('Status ${response.statusCode}');
      }
    } catch (_) {
      _showToast('Could not clear memory on server.', isError: true);
    }
  }

  void _showToast(String message, {bool isError = false}) {
    if (!mounted) return;
    final palette = AppPalette.of(context);
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(
              isError
                  ? Icons.error_outline_rounded
                  : Icons.check_circle_outline_rounded,
              size: 18,
              color: isError ? palette.danger : palette.success,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: GoogleFonts.inter(fontSize: 13, color: palette.text),
              ),
            ),
          ],
        ),
        backgroundColor: palette.surface,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _showAvatarSheet() {
    final palette = AppPalette.of(context);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: palette.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Profile photo',
              style: GoogleFonts.inter(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: palette.text,
              ),
            ),
            const SizedBox(height: 12),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.photo_library_outlined, color: palette.accent),
              title: Text(
                'Choose from library',
                style: GoogleFonts.inter(fontSize: 14, color: palette.text),
              ),
              onTap: () {
                Navigator.of(ctx).pop();
                _showToast('Profile photo syncing is handled via Google login.');
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.refresh_rounded, color: palette.muted),
              title: Text(
                'Sync from account',
                style: GoogleFonts.inter(fontSize: 14, color: palette.text),
              ),
              onTap: () {
                Navigator.of(ctx).pop();
                _fetchProfile(background: true);
              },
            ),
          ],
        ),
      ),
    );
  }

  void _toggleConnection(String provider) {
    final palette = AppPalette.of(context);
    final currentlyConnected = _connections[provider] ?? false;

    if (currentlyConnected) {
      showDialog<void>(
        context: context,
        builder: (ctx) => AppModalCard(
          maxWidth: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Disconnect $provider?',
                style: GoogleFonts.inter(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'You will no longer use $provider credentials with this account.',
                style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: Text(
                      'Cancel',
                      style: GoogleFonts.inter(color: palette.muted),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _toggleProviderOnBackend(provider, false);
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: palette.danger,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: Text(
                      'Disconnect',
                      style: GoogleFonts.inter(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    } else {
      _toggleProviderOnBackend(provider, true);
    }
  }

  Future<void> _setupTwoFactor(bool enable) async {
    final palette = AppPalette.of(context);
    if (!enable) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AppModalCard(
          maxWidth: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Disable two-factor auth?',
                style: GoogleFonts.inter(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Disabling 2FA reduces account protection.',
                style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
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
                      'Disable',
                      style: GoogleFonts.inter(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      if (confirmed == true) {
        await _updateSecuritySettings(false, _biometric);
      }
      return;
    }

    bool sending = false;
    final userEmail = context.read<AuthProvider>().user?.email ?? _email;

    final verifiedCode = await showDialog<String>(
      context: context,
      builder: (ctx) => _DialogTextControllerScope(
        builder: (ctx, controller) => StatefulBuilder(
          builder: (ctx, setDialogState) => AppModalCard(
          maxWidth: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Two-factor verification',
                style: GoogleFonts.inter(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Send a 6-digit code to $userEmail to enable 2FA.',
                style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed: sending
                      ? null
                      : () async {
                          setDialogState(() => sending = true);
                          await _sendGmailVerificationCode();
                          if (ctx.mounted) {
                            setDialogState(() => sending = false);
                          }
                        },
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(color: palette.border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  child: Text(
                    sending ? 'Sending...' : 'Send verification code',
                    style: GoogleFonts.inter(
                      fontWeight: FontWeight.w600,
                      color: palette.accent,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                keyboardType: TextInputType.number,
                maxLength: 6,
                textAlign: TextAlign.center,
                onChanged: (_) => setDialogState(() {}),
                style: GoogleFonts.jetBrainsMono(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 6,
                  color: palette.text,
                ),
                decoration: InputDecoration(
                  counterText: '',
                  hintText: '000000',
                  hintStyle: GoogleFonts.jetBrainsMono(color: palette.muted),
                  filled: true,
                  fillColor: palette.chipSurface,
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
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: Text(
                      'Cancel',
                      style: GoogleFonts.inter(color: palette.muted),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: controller.text.trim().length == 6
                        ? () => Navigator.of(ctx).pop(controller.text.trim())
                        : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppPalette.ctaBg,
                      foregroundColor: AppPalette.ctaFg,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: Text(
                      'Verify & enable',
                      style: GoogleFonts.inter(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        ),
      ),
    );

    if (verifiedCode != null) {
      await _updateSecuritySettings(true, _biometric, code: verifiedCode);
    }
  }

  Future<void> _confirmClearMemory() async {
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
              'Clear context memory?',
              style: GoogleFonts.inter(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: palette.text,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'This permanently removes saved conversation memory indices.',
              style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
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
                    'Clear memory',
                    style: GoogleFonts.inter(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (confirmed == true) {
      await _clearAiMemoryTranscripts();
    }
  }

  Future<void> _confirmDeleteAccount() async {
    final palette = AppPalette.of(context);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => _DialogTextControllerScope(
        builder: (ctx, controller) => StatefulBuilder(
          builder: (ctx, setDialogState) {
          final matches = controller.text.trim() == 'DELETE';
          return AppModalCard(
            maxWidth: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Delete account',
                  style: GoogleFonts.inter(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: palette.danger,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Type DELETE to confirm permanent removal of this account and its data.',
                  style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: controller,
                  onChanged: (_) => setDialogState(() {}),
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 14,
                    color: palette.text,
                  ),
                  decoration: InputDecoration(
                    hintText: 'DELETE',
                    hintStyle: GoogleFonts.jetBrainsMono(color: palette.muted),
                    filled: true,
                    fillColor: palette.chipSurface,
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: palette.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: palette.danger, width: 1.5),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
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
                      onPressed:
                          matches ? () => Navigator.of(ctx).pop(true) : null,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: palette.danger,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(
                        'Delete forever',
                        style: GoogleFonts.inter(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
        ),
      ),
    );

    if (confirmed == true && mounted) {
      final ap = context.read<AuthProvider>();
      final ok = await ap.deleteAccount();
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      } else {
        _showToast(ap.error ?? 'Failed to delete account.', isError: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final sp = context.watch<SettingsProvider>();
    final initial = _fullName.isNotEmpty ? _fullName[0].toUpperCase() : 'U';

    return AppScaffold(
      title: 'Account & Profile',
      maxWidth: 760,
      actions: [
        if (_syncing)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 10),
            child: AppPill(label: 'Syncing'),
          )
        else if (_syncFailed)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: AppPill(label: 'Offline', color: palette.warning),
          ),
        IconButton(
          tooltip: 'Refresh profile',
          onPressed: _fetchProfile,
          icon: Icon(Icons.refresh_rounded, size: 20, color: palette.text),
        ),
      ],
      body: _isLoading
          ? Center(
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: palette.accent,
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 36),
              children: [
                AppCard(
                  child: Row(
                    children: [
                      GestureDetector(
                        onTap: _showAvatarSheet,
                        child: CircleAvatar(
                          radius: 26,
                          backgroundColor: palette.accentSoft,
                          backgroundImage:
                              (_pictureUrl != null && _pictureUrl!.isNotEmpty)
                                  ? NetworkImage(_pictureUrl!)
                                  : null,
                          child: (_pictureUrl == null || _pictureUrl!.isEmpty)
                              ? Text(
                                  initial,
                                  style: GoogleFonts.inter(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w600,
                                    color: palette.accent,
                                  ),
                                )
                              : null,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _fullName,
                              style: GoogleFonts.inter(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: palette.text,
                              ),
                            ),
                            if (_email.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                _email,
                                style: GoogleFonts.inter(
                                  fontSize: 13,
                                  color: palette.muted,
                                ),
                              ),
                            ],
                            if ((_usage['limit'] ?? 0) > 0) ...[
                              const SizedBox(height: 8),
                              AppPill(
                                label:
                                    'Usage ${_usage['used'] ?? 0} / ${_usage['limit']}',
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                const AppSectionLabel('Connected accounts'),
                AppCard(
                  padding: EdgeInsets.zero,
                  child: Column(
                    children: [
                      for (int i = 0; i < _connections.length; i++) ...[
                        if (i > 0)
                          Divider(
                              height: 1, thickness: 1, color: palette.border),
                        _connectionRow(
                          palette,
                          _connections.keys.elementAt(i),
                          _connections.values.elementAt(i) == true,
                        ),
                      ],
                    ],
                  ),
                ),

                const AppSectionLabel('Security'),
                SettingsToggle(
                  label: 'Two-factor authentication',
                  subtitle: 'Require email OTP verification on sign in',
                  icon: Icons.mark_email_read_outlined,
                  value: _twoFactor,
                  onChanged: _setupTwoFactor,
                  accentColor: palette.accent,
                ),
                SettingsToggle(
                  label: 'Biometric lock',
                  subtitle: 'Preference saved (device prompt requires local_auth)',
                  icon: Icons.fingerprint_rounded,
                  value: _biometric,
                  onChanged: (v) => _updateSecuritySettings(_twoFactor, v),
                  accentColor: palette.accent,
                ),

                const AppSectionLabel('Custom API keys'),
                AppCard(
                  padding: EdgeInsets.zero,
                  child: Column(
                    children: [
                      InkWell(
                        onTap: () =>
                            setState(() => _showKeyPanel = !_showKeyPanel),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 14,
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.vpn_key_outlined,
                                  size: 18, color: palette.accent),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  'Provider API keys',
                                  style: GoogleFonts.inter(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w500,
                                    color: palette.text,
                                  ),
                                ),
                              ),
                              Icon(
                                _showKeyPanel
                                    ? Icons.expand_less_rounded
                                    : Icons.expand_more_rounded,
                                color: palette.muted,
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (_showKeyPanel) ...[
                        Divider(
                            height: 1, thickness: 1, color: palette.border),
                        _apiKeyStatusRow(
                          palette,
                          'Gemini',
                          sp.geminiApiKey.isNotEmpty,
                        ),
                        Divider(
                            height: 1, thickness: 1, color: palette.border),
                        _apiKeyStatusRow(
                          palette,
                          'Groq',
                          sp.groqApiKey.isNotEmpty,
                        ),
                        Divider(
                            height: 1, thickness: 1, color: palette.border),
                        _apiKeyStatusRow(
                          palette,
                          'OpenRouter',
                          sp.openrouterApiKey.isNotEmpty,
                        ),
                      ],
                    ],
                  ),
                ),

                const AppSectionLabel('Privacy & data'),
                AppCard(
                  padding: EdgeInsets.zero,
                  child: Column(
                    children: [
                      ListTile(
                        leading: Icon(Icons.download_outlined,
                            size: 20, color: palette.accent),
                        title: Text(
                          'Export personal data',
                          style: GoogleFonts.inter(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: palette.text,
                          ),
                        ),
                        subtitle: Text(
                          'Download conversations and profile archive',
                          style: GoogleFonts.inter(
                            fontSize: 12,
                            color: palette.muted,
                          ),
                        ),
                        trailing: Icon(Icons.chevron_right_rounded,
                            color: palette.muted),
                        onTap: _exportGdprData,
                      ),
                      Divider(height: 1, thickness: 1, color: palette.border),
                      ListTile(
                        leading: Icon(Icons.layers_clear_outlined,
                            size: 20, color: palette.warning),
                        title: Text(
                          'Clear AI memory',
                          style: GoogleFonts.inter(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: palette.text,
                          ),
                        ),
                        subtitle: Text(
                          'Erase workspace memory indices on server',
                          style: GoogleFonts.inter(
                            fontSize: 12,
                            color: palette.muted,
                          ),
                        ),
                        trailing: Icon(Icons.chevron_right_rounded,
                            color: palette.muted),
                        onTap: _confirmClearMemory,
                      ),
                    ],
                  ),
                ),

                const AppSectionLabel('Danger zone'),
                AppCard(
                  onTap: _confirmDeleteAccount,
                  borderColor: palette.danger.withValues(alpha: 0.35),
                  child: Row(
                    children: [
                      Icon(Icons.delete_forever_outlined,
                          size: 20, color: palette.danger),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Delete account',
                              style: GoogleFonts.inter(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: palette.danger,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Permanently remove this account and all saved data',
                              style: GoogleFonts.inter(
                                fontSize: 12,
                                color: palette.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded, color: palette.danger),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _connectionRow(AppPalette palette, String name, bool connected) {
    return InkWell(
      onTap: () => _toggleConnection(name),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            Icon(Icons.link_rounded, size: 18, color: palette.muted),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                name,
                style: GoogleFonts.inter(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: palette.text,
                ),
              ),
            ),
            AppPill(
              label: connected ? 'Connected' : 'Connect',
              color: connected ? palette.success : palette.muted,
            ),
          ],
        ),
      ),
    );
  }

  Widget _apiKeyStatusRow(
    AppPalette palette,
    String provider,
    bool configured,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      child: Row(
        children: [
          Expanded(
            child: Text(
              provider,
              style: GoogleFonts.inter(fontSize: 13, color: palette.text),
            ),
          ),
          AppPill(
            label: configured ? 'Custom' : 'Server default',
            color: configured ? palette.accent : palette.muted,
          ),
        ],
      ),
    );
  }
}

/// Owns a [TextEditingController] for the lifetime of a dialog route so it is
/// disposed only after the exit transition finishes (never while still mounted).
class _DialogTextControllerScope extends StatefulWidget {
  const _DialogTextControllerScope({required this.builder});

  final Widget Function(BuildContext context, TextEditingController controller)
      builder;

  @override
  State<_DialogTextControllerScope> createState() =>
      _DialogTextControllerScopeState();
}

class _DialogTextControllerScopeState
    extends State<_DialogTextControllerScope> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _controller);
}
