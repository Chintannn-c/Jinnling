import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import '../../providers/settings_provider.dart';
import '../../theme/app_palette.dart';
import '../../widgets/design/app_primitives.dart';

class ApiIntegrationsPage extends StatelessWidget {
  const ApiIntegrationsPage({super.key});

  Future<void> _showKeyEditDialog(
    BuildContext context,
    String provider,
    String currentValue,
    ValueChanged<String> onSave,
  ) async {
    final palette = AppPalette.of(context);
    final controller = TextEditingController(text: currentValue);

    final saved = await showDialog<String>(
      context: context,
      builder: (ctx) => AppModalCard(
        maxWidth: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Configure $provider key',
              style: GoogleFonts.inter(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: palette.text,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Override the server default with your own key.',
              style: GoogleFonts.inter(fontSize: 13, color: palette.muted),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              obscureText: true,
              style: GoogleFonts.jetBrainsMono(
                fontSize: 13,
                color: palette.text,
              ),
              decoration: InputDecoration(
                hintText: 'Paste $provider key...',
                hintStyle: GoogleFonts.jetBrainsMono(
                  fontSize: 12,
                  color: palette.muted,
                ),
                filled: true,
                fillColor: palette.chipSurface,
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
                  onPressed: () => Navigator.of(ctx).pop(controller.text),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppPalette.ctaBg,
                    foregroundColor: AppPalette.ctaFg,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    'Save key',
                    style: GoogleFonts.inter(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );

    controller.dispose();
    if (saved != null && context.mounted) {
      onSave(saved);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '$provider key updated.',
            style: GoogleFonts.inter(fontSize: 13, color: palette.text),
          ),
          backgroundColor: palette.surface,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  String _maskValue(String key) {
    if (key.isEmpty) return 'Server default';
    if (key.length <= 8) return '••••••••';
    return '••••${key.substring(key.length - 4)}';
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final sp = context.watch<SettingsProvider>();

    return AppScaffold(
      title: 'API & Integrations',
      maxWidth: 760,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          const AppSectionLabel(
            'Model providers',
            padding: EdgeInsets.fromLTRB(4, 8, 4, 8),
          ),
          AppCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                _providerRow(
                  palette,
                  'Gemini AI',
                  'gemma-4-31b-it',
                  sp.geminiApiKey.isNotEmpty,
                  Icons.auto_awesome_outlined,
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                _providerRow(
                  palette,
                  'Groq',
                  'llama-3.3-70b',
                  sp.groqApiKey.isNotEmpty,
                  Icons.bolt_rounded,
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                _providerRow(
                  palette,
                  'OpenRouter',
                  'qwen-2.5-coder',
                  sp.openrouterApiKey.isNotEmpty,
                  Icons.hub_outlined,
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                _providerRow(
                  palette,
                  'Mistral AI',
                  'codestral-latest',
                  sp.mistralApiKey.isNotEmpty,
                  Icons.code_rounded,
                ),
              ],
            ),
          ),

          const AppSectionLabel('Integrations'),
          AppCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                _integrationRow(
                  palette,
                  'GitHub',
                  'Repositories and pull requests',
                  Icons.code_rounded,
                  sp.githubApiKey.isNotEmpty,
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                _integrationRow(
                  palette,
                  'Backend API',
                  'FastAPI runtime connection',
                  Icons.cloud_done_outlined,
                  true,
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                _integrationRow(
                  palette,
                  'Sandbox runner',
                  'Code execution environment',
                  Icons.view_in_ar_outlined,
                  true,
                ),
              ],
            ),
          ),

          const AppSectionLabel('API keys'),
          AppCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                _keyRow(
                  palette,
                  'GEMINI_API_KEY',
                  _maskValue(sp.geminiApiKey),
                  sp.geminiApiKey.isNotEmpty,
                  () => _showKeyEditDialog(
                    context,
                    'Gemini',
                    sp.geminiApiKey,
                    (v) => sp.updateApiKey('gemini', v),
                  ),
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                _keyRow(
                  palette,
                  'GROQ_API_KEY',
                  _maskValue(sp.groqApiKey),
                  sp.groqApiKey.isNotEmpty,
                  () => _showKeyEditDialog(
                    context,
                    'Groq',
                    sp.groqApiKey,
                    (v) => sp.updateApiKey('groq', v),
                  ),
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                _keyRow(
                  palette,
                  'OPENROUTER_KEY',
                  _maskValue(sp.openrouterApiKey),
                  sp.openrouterApiKey.isNotEmpty,
                  () => _showKeyEditDialog(
                    context,
                    'OpenRouter',
                    sp.openrouterApiKey,
                    (v) => sp.updateApiKey('openrouter', v),
                  ),
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                _keyRow(
                  palette,
                  'MISTRAL_API_KEY',
                  _maskValue(sp.mistralApiKey),
                  sp.mistralApiKey.isNotEmpty,
                  () => _showKeyEditDialog(
                    context,
                    'Mistral',
                    sp.mistralApiKey,
                    (v) => sp.updateApiKey('mistral', v),
                  ),
                ),
                Divider(height: 1, thickness: 1, color: palette.border),
                _keyRow(
                  palette,
                  'GITHUB_TOKEN',
                  _maskValue(sp.githubApiKey),
                  sp.githubApiKey.isNotEmpty,
                  () => _showKeyEditDialog(
                    context,
                    'GitHub Token',
                    sp.githubApiKey,
                    (v) => sp.updateApiKey('github', v),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              children: [
                Icon(Icons.lock_outline_rounded,
                    size: 14, color: palette.muted),
                const SizedBox(width: 6),
                Text(
                  'Custom keys are stored locally in encrypted storage.',
                  style: GoogleFonts.inter(fontSize: 12, color: palette.muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _providerRow(
    AppPalette palette,
    String name,
    String model,
    bool custom,
    IconData icon,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: palette.chipSurface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.border),
            ),
            child: Icon(icon, size: 17, color: palette.accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: palette.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  model,
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 11,
                    color: palette.muted,
                  ),
                ),
              ],
            ),
          ),
          AppPill(
            label: custom ? 'Custom' : 'Server',
            color: custom ? palette.success : palette.muted,
          ),
        ],
      ),
    );
  }

  Widget _integrationRow(
    AppPalette palette,
    String name,
    String desc,
    IconData icon,
    bool active,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Icon(icon, size: 18, color: palette.muted),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: palette.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  desc,
                  style: GoogleFonts.inter(fontSize: 12, color: palette.muted),
                ),
              ],
            ),
          ),
          AppPill(
            label: active ? 'Active' : 'Setup',
            color: active ? palette.success : palette.muted,
          ),
        ],
      ),
    );
  }

  Widget _keyRow(
    AppPalette palette,
    String label,
    String value,
    bool configured,
    VoidCallback onTap,
  ) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Row(
          children: [
            Icon(
              configured ? Icons.vpn_key_outlined : Icons.key_off_outlined,
              size: 16,
              color: configured ? palette.accent : palette.muted,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                style: GoogleFonts.jetBrainsMono(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: palette.text,
                ),
              ),
            ),
            Text(
              value,
              style: GoogleFonts.jetBrainsMono(
                fontSize: 11,
                color: palette.muted,
              ),
            ),
            const SizedBox(width: 8),
            Icon(Icons.edit_outlined, size: 15, color: palette.muted),
          ],
        ),
      ),
    );
  }
}
