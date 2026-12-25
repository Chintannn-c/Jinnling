import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../config/api_config.dart';
import '../../theme/app_palette.dart';
import '../../widgets/design/app_primitives.dart';
import '../../widgets/floating_mascot.dart';

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);

    return AppScaffold(
      title: 'About Jinnling',
      maxWidth: 760,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          AppCard(
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                const FloatingMascot(size: 120),
                const SizedBox(height: 12),
                Text(
                  'Jinnling',
                  style: GoogleFonts.sourceSerif4(
                    fontSize: 26,
                    fontWeight: FontWeight.w600,
                    color: palette.text,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Calm, AI-assisted engineering workspace',
                  style: GoogleFonts.inter(
                    fontSize: 13,
                    color: palette.muted,
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    AppPill(label: 'v${ApiConfig.appVersion}', color: palette.accent),
                  ],
                ),
              ],
            ),
          ),

          const AppSectionLabel('System status'),
          AppCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                _statusRow(palette, 'Orchestration engine', 'v2.4.0'),
                Divider(height: 1, thickness: 1, color: palette.border),
                _statusRow(palette, 'Backend API', 'FastAPI 0.115'),
                Divider(height: 1, thickness: 1, color: palette.border),
                _statusRow(palette, 'Database', 'MongoDB'),
              ],
            ),
          ),

          const AppSectionLabel('Resources'),
          AppCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                _linkTile(
                  palette,
                  'Changelog',
                  Icons.history_rounded,
                  'https://github.com/Chintannn-c/code-genie-ai-ide/releases',
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                _linkTile(
                  palette,
                  'Terms of Service',
                  Icons.description_outlined,
                  ApiConfig.termsUrl,
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                _linkTile(
                  palette,
                  'Privacy Policy',
                  Icons.privacy_tip_outlined,
                  ApiConfig.privacyPolicyUrl,
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                _linkTile(
                  palette,
                  'Open Source Libraries',
                  Icons.library_books_outlined,
                  'https://pub.dev',
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                _linkTile(
                  palette,
                  'Support Center',
                  Icons.support_agent_outlined,
                  'https://github.com/Chintannn-c/code-genie-ai-ide/issues',
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                _linkTile(
                  palette,
                  'GitHub Repository',
                  Icons.code_rounded,
                  'https://github.com/Chintannn-c/code-genie-ai-ide',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusRow(AppPalette palette, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      child: Row(
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: palette.success,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              style: GoogleFonts.inter(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: palette.text,
              ),
            ),
          ),
          Text(
            value,
            style: GoogleFonts.jetBrainsMono(
              fontSize: 12,
              color: palette.muted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _linkTile(
    AppPalette palette,
    String title,
    IconData icon,
    String url,
  ) {
    final configured = url.trim().isNotEmpty;
    return InkWell(
      onTap: !configured
          ? null
          : () async {
              final uri = Uri.tryParse(url);
              if (uri == null) return;
              try {
                if (await canLaunchUrl(uri)) {
                  await launchUrl(uri, mode: LaunchMode.externalApplication);
                }
              } catch (_) {}
            },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            Icon(icon, size: 18, color: palette.muted),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                title,
                style: GoogleFonts.inter(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: configured ? palette.text : palette.muted,
                ),
              ),
            ),
            if (configured)
              Icon(Icons.open_in_new_rounded, size: 16, color: palette.muted)
            else
              Text(
                'Not configured',
                style: GoogleFonts.inter(fontSize: 12, color: palette.muted),
              ),
          ],
        ),
      ),
    );
  }
}
