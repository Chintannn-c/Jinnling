import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

import '../../providers/chat_provider.dart';
import '../../theme/app_palette.dart';
import '../../widgets/design/app_primitives.dart';

class SupportTicketsPage extends StatefulWidget {
  const SupportTicketsPage({super.key});

  @override
  State<SupportTicketsPage> createState() => _SupportTicketsPageState();
}

class _SupportTicketsPageState extends State<SupportTicketsPage> {
  final _subjectCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  String _category = 'general';
  String _priority = 'normal';
  String _scope = 'mine';
  bool _isStaff = false;
  bool _loading = true;
  bool _submitting = false;
  String? _error;
  List<Map<String, dynamic>> _tickets = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadTickets());
  }

  @override
  void dispose() {
    _subjectCtrl.dispose();
    _descCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadTickets() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = context.read<ChatProvider>().apiService;
      final data = await api.fetchSupportTickets(scope: _scope, limit: 30);
      if (!mounted) return;
      setState(() {
        _tickets = List<Map<String, dynamic>>.from(data['tickets'] ?? []);
        _isStaff = data['is_staff'] == true;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  Future<void> _createTicket() async {
    final subject = _subjectCtrl.text.trim();
    final desc = _descCtrl.text.trim();
    if (subject.length < 3 || desc.length < 5) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please enter a subject (3+ chars) and description (5+ chars).'),
        ),
      );
      return;
    }

    setState(() => _submitting = true);
    try {
      final cp = context.read<ChatProvider>();
      await cp.apiService.createSupportTicket(
        subject: subject,
        description: desc,
        category: _category,
        priority: _priority,
        chatId: cp.currentChatId,
      );
      _subjectCtrl.clear();
      _descCtrl.clear();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Support ticket submitted.')),
      );
      await _loadTickets();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _openTicketDetail(Map<String, dynamic> ticket) async {
    final replyCtrl = TextEditingController();
    final api = context.read<ChatProvider>().apiService;
    String currentStatus = (ticket['status'] ?? 'open').toString();
    final messages = List<Map<String, dynamic>>.from(ticket['messages'] ?? []);
    final ticketId = (ticket['ticket_id'] ?? '').toString();

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppPalette.of(context).surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) {
        final palette = AppPalette.of(sheetCtx);
        bool sending = false;
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final allowedStatuses = _isStaff
                ? const ['open', 'in_progress', 'resolved', 'closed']
                : const ['open', 'closed'];
            return Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                16,
                16,
                MediaQuery.of(ctx).viewInsets.bottom + 16,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          (ticket['subject'] ?? '').toString(),
                          style: GoogleFonts.inter(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: palette.text,
                          ),
                        ),
                      ),
                      DropdownButton<String>(
                        value: allowedStatuses.contains(currentStatus)
                            ? currentStatus
                            : allowedStatuses.first,
                        underline: const SizedBox.shrink(),
                        dropdownColor: palette.surface,
                        style: GoogleFonts.inter(fontSize: 12.5, color: palette.accent),
                        items: allowedStatuses
                            .map((s) => DropdownMenuItem(value: s, child: Text(s.replaceAll('_', ' '))))
                            .toList(),
                        onChanged: (next) async {
                          if (next == null || next == currentStatus) return;
                          try {
                            await api.updateSupportTicketStatus(ticketId, next);
                            setSheetState(() => currentStatus = next);
                            _loadTickets();
                          } catch (e) {
                            if (!ctx.mounted) return;
                            ScaffoldMessenger.of(ctx).showSnackBar(
                              SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
                            );
                          }
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 280),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: messages.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (_, idx) {
                        final m = messages[idx];
                        final isStaffMsg = m['sender_role'] == 'staff';
                        return Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: isStaffMsg
                                ? palette.accent.withValues(alpha: 0.12)
                                : palette.bg,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: palette.border),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                isStaffMsg ? 'Support Staff' : 'You',
                                style: GoogleFonts.inter(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: isStaffMsg ? palette.accent : palette.muted,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                (m['body'] ?? '').toString(),
                                style: GoogleFonts.inter(fontSize: 13, color: palette.text),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: replyCtrl,
                          minLines: 1,
                          maxLines: 3,
                          style: GoogleFonts.inter(fontSize: 13.5, color: palette.text),
                          decoration: InputDecoration(
                            hintText: 'Write a reply...',
                            hintStyle: GoogleFonts.inter(color: palette.muted),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        onPressed: sending
                            ? null
                            : () async {
                                final text = replyCtrl.text.trim();
                                if (text.isEmpty) return;
                                setSheetState(() => sending = true);
                                try {
                                  final updated = await api.replySupportTicket(ticketId, text);
                                  replyCtrl.clear();
                                  setSheetState(() {
                                    messages
                                      ..clear()
                                      ..addAll(List<Map<String, dynamic>>.from(
                                          updated['messages'] ?? []));
                                    currentStatus = (updated['status'] ?? currentStatus).toString();
                                  });
                                  _loadTickets();
                                } catch (e) {
                                  if (!ctx.mounted) return;
                                  ScaffoldMessenger.of(ctx).showSnackBar(
                                    SnackBar(
                                      content: Text(e.toString().replaceFirst('Exception: ', '')),
                                    ),
                                  );
                                } finally {
                                  if (ctx.mounted) setSheetState(() => sending = false);
                                }
                              },
                        icon: const Icon(Icons.send_rounded, size: 18),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );
    replyCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    return AppScaffold(
      title: 'Support Queue',
      maxWidth: 760,
      body: RefreshIndicator(
        onRefresh: _loadTickets,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            const AppSectionLabel(
              'New support request',
              padding: EdgeInsets.fromLTRB(4, 4, 4, 8),
            ),
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _subjectCtrl,
                    style: GoogleFonts.inter(fontSize: 14, color: palette.text),
                    decoration: InputDecoration(
                      labelText: 'Subject',
                      hintText: 'Short summary of your issue',
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: _category,
                          decoration: InputDecoration(
                            labelText: 'Category',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          items: const ['general', 'bug', 'account', 'billing', 'ai_quality']
                              .map((c) => DropdownMenuItem(value: c, child: Text(c.replaceAll('_', ' '))))
                              .toList(),
                          onChanged: (v) {
                            if (v != null) setState(() => _category = v);
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: _priority,
                          decoration: InputDecoration(
                            labelText: 'Priority',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          items: const ['low', 'normal', 'high']
                              .map((p) => DropdownMenuItem(value: p, child: Text(p)))
                              .toList(),
                          onChanged: (v) {
                            if (v != null) setState(() => _priority = v);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _descCtrl,
                    minLines: 3,
                    maxLines: 5,
                    style: GoogleFonts.inter(fontSize: 14, color: palette.text),
                    decoration: InputDecoration(
                      labelText: 'Describe the issue',
                      alignLabelWithHint: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.icon(
                      onPressed: _submitting ? null : _createTicket,
                      icon: _submitting
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.send_rounded, size: 16),
                      label: const Text('Submit ticket'),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                const Expanded(
                  child: AppSectionLabel(
                    'Tickets',
                    padding: EdgeInsets.fromLTRB(4, 8, 4, 8),
                  ),
                ),
                if (_isStaff)
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'mine', label: Text('Mine')),
                      ButtonSegment(value: 'queue', label: Text('Staff queue')),
                    ],
                    selected: {_scope},
                    onSelectionChanged: (sel) {
                      setState(() => _scope = sel.first);
                      _loadTickets();
                    },
                  ),
              ],
            ),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              AppCard(
                child: Column(
                  children: [
                    Text(_error!, style: GoogleFonts.inter(color: palette.muted)),
                    const SizedBox(height: 8),
                    TextButton(onPressed: _loadTickets, child: const Text('Retry')),
                  ],
                ),
              )
            else if (_tickets.isEmpty)
              AppCard(
                child: Text(
                  'No tickets yet. Submit one above to reach human support.',
                  style: GoogleFonts.inter(color: palette.muted, fontSize: 13.5),
                ),
              )
            else
              for (final t in _tickets)
                AppCard(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: EdgeInsets.zero,
                  child: ListTile(
                    onTap: () => _openTicketDetail(t),
                    title: Text(
                      (t['subject'] ?? '').toString(),
                      style: GoogleFonts.inter(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: palette.text,
                      ),
                    ),
                    subtitle: Text(
                      '${(t['category'] ?? 'general').toString().replaceAll('_', ' ')} • ${(t['priority'] ?? 'normal')}',
                      style: GoogleFonts.inter(fontSize: 12, color: palette.muted),
                    ),
                    trailing: Chip(
                      label: Text(
                        (t['status'] ?? 'open').toString().replaceAll('_', ' '),
                        style: GoogleFonts.inter(fontSize: 11.5, color: palette.accent),
                      ),
                      backgroundColor: palette.accent.withValues(alpha: 0.12),
                      side: BorderSide.none,
                    ),
                  ),
                ),
          ],
        ),
      ),
    );
  }
}
