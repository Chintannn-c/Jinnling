import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'support_tickets_page.dart';
import '../../theme/app_palette.dart';
import '../../widgets/design/app_primitives.dart';

class HelpFaqPage extends StatelessWidget {
  const HelpFaqPage({super.key});

  static const _faqs = [
    (
      q: 'What file types can I upload for Jinnling to read?',
      a: 'Source code, Markdown, plain text, CSV, PDF, DOCX, XLSX spreadsheets, and images (PNG/JPG). Large documents use scoped vector search automatically.',
    ),
    (
      q: 'How do Edit and Unsend work?',
      a: 'Editing a user message saves the new text, cancels any active stream, truncates later replies, and regenerates from that point. Unsending asks for confirmation and soft-deletes later messages without regenerating.',
    ),
    (
      q: 'What are Plan and Deep modes?',
      a: 'Plan mode builds an ordered multi-step workflow requiring your approval before risky steps. Deep mode runs parallel specialist roles to synthesize complex answers.',
    ),
    (
      q: 'How is my data isolated and deleted?',
      a: 'Every chat, message, file, and vector index query is scoped to your user account. Deleting a chat, clearing AI memory, or deleting your account removes records and associated ChromaDB vectors.',
    ),
    (
      q: 'Where do I run or edit code?',
      a: 'Chat code blocks stay lightweight for smooth scrolling. Open the Code Panel or Settings → Code Editor for full Monaco editing, linting, formatting, Vim mode, and auto-save.',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return AppScaffold(
      title: 'Help & FAQ',
      maxWidth: 760,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          const AppSectionLabel(
            'Quick start',
            padding: EdgeInsets.fromLTRB(4, 4, 4, 8),
          ),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '1. Ask a coding question or attach a PDF, DOCX, XLSX, or code file.',
                  style: GoogleFonts.inter(fontSize: 13.5, color: palette.text, height: 1.5),
                ),
                Text(
                  '2. Use Plan mode for multi-step workflows or Deep mode for complex reviews.',
                  style: GoogleFonts.inter(fontSize: 13.5, color: palette.text, height: 1.5),
                ),
                Text(
                  '3. Rate replies with thumbs up/down or copy/share them from the action bar.',
                  style: GoogleFonts.inter(fontSize: 13.5, color: palette.text, height: 1.5),
                ),
              ],
            ),
          ),
          const AppSectionLabel('Need human help?'),
          AppCard(
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.support_agent_rounded, color: palette.accent),
              title: Text(
                'Contact human support',
                style: GoogleFonts.inter(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: palette.text,
                ),
              ),
              subtitle: Text(
                'Open a ticket or check replies from the support queue.',
                style: GoogleFonts.inter(fontSize: 12.5, color: palette.muted),
              ),
              trailing: Icon(Icons.chevron_right_rounded, color: palette.muted),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const SupportTicketsPage(),
                ),
              ),
            ),
          ),
          const AppSectionLabel('Frequently asked questions'),
          for (final item in _faqs)
            AppCard(
              margin: const EdgeInsets.only(bottom: 10),
              padding: EdgeInsets.zero,
              child: ExpansionTile(
                iconColor: palette.accent,
                collapsedIconColor: palette.muted,
                shape: const Border(),
                collapsedShape: const Border(),
                title: Text(
                  item.q,
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: palette.text,
                  ),
                ),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      item.a,
                      style: GoogleFonts.inter(
                        fontSize: 13,
                        height: 1.5,
                        color: palette.muted,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
