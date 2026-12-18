import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../theme/app_palette.dart';
import '../../widgets/design/app_primitives.dart';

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
                Container(
                  width: 64,
                  height: 64,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: palette.chipSurface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: palette.border),
                  ),
                  child: Image.asset(
                    'assets/icon/jinnling_icon.png',
                    fit: BoxFit.contain,
                  ),
                ),
                const SizedBox(height: 16),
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
                    AppPill(label: 'v3.1.0', color: palette.accent),
                    const AppPill(label: 'Build 2026.05.16'),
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
                Divider(height: 1, thickness: 1, color: palette.border),
                _statusRow(palette, 'Uptime', '99.7% (30d)'),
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
                  'https://github.com/Chintannn-c/code-genie-ai-ide/blob/main/README.md',
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                _linkTile(
                  palette,
                  'Privacy Policy',
                  Icons.privacy_tip_outlined,
                  'https://github.com/Chintannn-c/code-genie-ai-ide/blob/main/README.md',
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
    return InkWell(
      onTap: () async {
        final uri = Uri.parse(url);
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
                  color: palette.text,
                ),
              ),
            ),
            Icon(Icons.open_in_new_rounded, size: 16, color: palette.muted),
          ],
        ),
      ),
    );
  }
}
