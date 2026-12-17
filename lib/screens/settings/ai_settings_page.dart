import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import '../../config/api_config.dart';
import '../../providers/auth_provider.dart';
import '../../providers/settings_provider.dart';
import '../../theme/app_palette.dart';
import '../../widgets/design/app_primitives.dart';
import '../../widgets/settings/settings_slider.dart';
import '../../widgets/settings/settings_toggle.dart';

class AiSettingsPage extends StatefulWidget {
  const AiSettingsPage({super.key});

  @override
  State<AiSettingsPage> createState() => _AiSettingsPageState();
}

class _AiSettingsPageState extends State<AiSettingsPage> {
  int _selectedTab = 0;
  Timer? _telemetryTimer;
  final math.Random _random = math.Random();
  bool _isBackendSyncLoading = true;
  bool _isSyncing = false;
  String _syncStatusText = 'Saved & Applied';

  bool _geminiOutage = false;
  final Map<String, Map<String, dynamic>> _models = {
    'Gemini 1.5 Pro': {
      'latency': 45,
      'throughput': 2850,
      'status': 'Generating',
      'region': 'us-central1',
      'priority': 1,
    },
    'Groq Llama 3': {
      'latency': 12,
      'throughput': 6410,
      'status': 'Streaming',
      'region': 'us-east4',
      'priority': 2,
    },
    'OpenRouter Route': {
      'latency': 120,
      'throughput': 1420,
      'status': 'Idle',
      'region': 'eu-west1',
      'priority': 3,
    },
    'Mistral Large': {
      'latency': 85,
      'throughput': 1980,
      'status': 'Reasoning',
      'region': 'eu-central3',
      'priority': 4,
    },
    'Claude 3.5 Sonnet': {
      'latency': 92,
      'throughput': 2100,
      'status': 'Idle',
      'region': 'us-east1',
      'priority': 5,
    },
    'Local Llama 3.1': {
      'latency': 8,
      'throughput': 3120,
      'status': 'Offline',
      'region': 'Local',
      'priority': 6,
    },
  };

  double _responseSpeed = 45.0;
  double _chunkSize = 12.0;
  bool _streamRecovery = true;
  bool _lowBandwidthMode = false;

  bool _permRead = true;
  bool _permWrite = false;
  bool _permExecute = false;
  bool _permInstall = false;
  bool _permDeploy = false;

  final List<String> _sandboxLogs = [
    '[AUDIT] Sandbox container sandbox-7a912 active',
    '[SECURE] Blocked write attempt on .git/config',
    '[AUDIT] Verified workspace boundary for lib/main.dart',
  ];

  final double _consensusScore = 84.0;
  final List<Map<String, String>> _debateLogs = [
    {
      'agent': 'Security Auditor',
      'msg': 'Enforce strict token signature checks inside auth handlers.',
    },
    {
      'agent': 'Scale Planner',
      'msg': 'Cache read-heavy routes before database query paths.',
    },
    {
      'agent': 'Code Optimizer',
      'msg': 'AST verification confirms type safety across changed modules.',
    },
  ];

  bool _staleEmbeddingIndex = false;
  final TextEditingController _memoryInputController = TextEditingController();
  List<Map<String, dynamic>> _memories = [
    {
      'id': 1,
      'text': 'Monorepo with FastAPI backend and Flutter client',
      'pinned': true,
      'encrypted': true,
      'tier': 'Cloud Sync',
    },
    {
      'id': 2,
      'text': 'Prefer AppPalette tokens with Inter and Source Serif 4',
      'pinned': true,
      'encrypted': false,
      'tier': 'Shared',
    },
    {
      'id': 3,
      'text': 'Keep implementations minimal and well tested',
      'pinned': false,
      'encrypted': false,
      'tier': 'Local',
    },
  ];

  final List<String> _consoleLogs = [
    '[WS] Connected to orchestration stream',
    '[RAG] Vector index hydrated (4,812 chunks)',
    '[ROUTER] Primary route ready: Gemini / Groq failover',
  ];
  final ScrollController _consoleScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    if (kDebugMode) {
      _startSimulatedTelemetry();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fetchBackendAiSettings();
    });
  }

  @override
  void dispose() {
    _telemetryTimer?.cancel();
    _memoryInputController.dispose();
    _consoleScrollController.dispose();
    super.dispose();
  }

  void _startSimulatedTelemetry() {
    _telemetryTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted) return;
      setState(() {
        _models.forEach((key, value) {
          if (key == 'Gemini 1.5 Pro' && _geminiOutage) {
            value['latency'] = 9999;
            value['throughput'] = 0;
            value['status'] = 'Offline';
          } else {
            final base = key.contains('Groq')
                ? 12
                : (key.contains('Local')
                    ? 8
                    : (key.contains('OpenRouter') ? 120 : 70));
            value['latency'] = base + _random.nextInt(15) - 7;
            value['throughput'] =
                (value['throughput'] as int) + _random.nextInt(160) - 80;
            if (_random.nextDouble() > 0.8) {
              const statuses = ['Idle', 'Streaming', 'Generating', 'Reasoning'];
              value['status'] = statuses[_random.nextInt(statuses.length)];
            }
          }
        });

        const samples = [
          '[INFERENCE] Token budget check passed',
          '[MEM] Context memory snapshot verified',
          '[SANDBOX] Audited test command cleanly',
          '[RAG] Retrieved 3 workspace context chunks',
        ];
        _consoleLogs.add(samples[_random.nextInt(samples.length)]);
        if (_consoleLogs.length > 50) _consoleLogs.removeAt(0);
      });
    });
  }

  Future<void> _fetchBackendAiSettings() async {
    final ap = context.read<AuthProvider>();
    final sp = context.read<SettingsProvider>();
    final token = ap.user?.token;
    if (token == null) {
      if (mounted) setState(() => _isBackendSyncLoading = false);
      return;
    }

    try {
      final response = await http.get(
        Uri.parse('${ApiConfig.baseUrl}/api/auth/ai-settings'),
        headers: {
          'Content-Type': 'application/json',
          'Bypass-Tunnel-Reminder': 'true',
          'ngrok-skip-browser-warning': 'true',
          'Authorization': 'Bearer $token',
        },
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        if (data['status'] == 'success' && data['ai_settings'] != null) {
          final settings = data['ai_settings'] as Map<String, dynamic>;
          await sp.updateAiSettings(
            temperature: (settings['temperature'] as num?)?.toDouble(),
            maxTokens: (settings['max_tokens'] as num?)?.toDouble(),
            creativity: (settings['creativity'] as num?)?.toDouble(),
            streaming: settings['streaming'] as bool?,
            autonomousMode: settings['autonomous_mode'] as bool?,
            debateMode: settings['debate_mode'] as bool?,
            ragContext: settings['rag_context'] as bool?,
            memoryPersist: settings['memory_persist'] as bool?,
          );
          if (!mounted) return;
          setState(() {
            if (settings['memories'] is List) {
              _memories = List<Map<String, dynamic>>.from(
                (settings['memories'] as List)
                    .map((x) => Map<String, dynamic>.from(x as Map)),
              );
            }
            _consoleLogs.add('[SYNC] Hydrated AI settings from server.');
          });
        }
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _consoleLogs.add('[SYNC] Using local fallback AI preferences.');
        });
      }
    } finally {
      if (mounted) setState(() => _isBackendSyncLoading = false);
    }
  }

  Future<void> _syncAiSetting(String key, dynamic value) async {
    final token = context.read<AuthProvider>().user?.token;
    if (token == null) return;

    setState(() {
      _isSyncing = true;
      _syncStatusText = 'Syncing';
    });

    try {
      final response = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/auth/ai-settings/update'),
        headers: {
          'Content-Type': 'application/json',
          'Bypass-Tunnel-Reminder': 'true',
          'ngrok-skip-browser-warning': 'true',
          'Authorization': 'Bearer $token',
        },
        body: jsonEncode({key: value}),
      );
      if (response.statusCode == 200 && mounted) {
        setState(() {
          _isSyncing = false;
          _syncStatusText = 'Saved & Applied';
          _consoleLogs.add('[SYNC] Saved $key update.');
        });
      } else {
        throw Exception('Status ${response.statusCode}');
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isSyncing = false;
          _syncStatusText = 'Offline Cache';
          _consoleLogs.add('[SYNC] Cached $key locally.');
        });
      }
    }
  }

  void _triggerOutageSimulation() {
    setState(() {
      _geminiOutage = !_geminiOutage;
      if (_geminiOutage) {
        _consoleLogs
            .add('[FAILOVER] Gemini timeout simulated; routing to Groq.');
        _models['Gemini 1.5 Pro']!['status'] = 'Offline';
        _models['Groq Llama 3']!['status'] = 'Fallback Active';
        _showToast('Gemini outage simulated; rerouted to Groq.', isError: true);
      } else {
        _consoleLogs.add('[FAILOVER] Gemini restored to primary priority.');
        _models['Gemini 1.5 Pro']!['status'] = 'Idle';
        _models['Groq Llama 3']!['status'] = 'Streaming';
        _showToast('Primary routing restored.');
      }
    });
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

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final sp = context.watch<SettingsProvider>();
    const tabs = ['Routing', 'Agents', 'Memory', 'Tuning', 'Console'];

    return AppScaffold(
      title: 'AI & Models',
      maxWidth: 820,
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: AppPill(
            label: _isSyncing ? 'Syncing' : _syncStatusText,
            color: _syncStatusText == 'Saved & Applied'
                ? palette.success
                : palette.muted,
          ),
        ),
      ],
      body: Column(
        children: [
          if (_isBackendSyncLoading)
            LinearProgressIndicator(
              minHeight: 2,
              backgroundColor: palette.border,
              color: palette.accent,
            ),
          SizedBox(
            height: 46,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              itemCount: tabs.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final selected = _selectedTab == index;
                return InkWell(
                  onTap: () => setState(() => _selectedTab = index),
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: selected ? palette.accentSoft : palette.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: selected ? palette.accent : palette.border,
                      ),
                    ),
                    child: Text(
                      tabs[index],
                      style: GoogleFonts.inter(
                        fontSize: 13,
                        fontWeight:
                            selected ? FontWeight.w600 : FontWeight.w500,
                        color: selected ? palette.accent : palette.muted,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Expanded(
            child: IndexedStack(
              index: _selectedTab,
              children: [
                _buildRoutingTab(palette),
                _buildAgentsTab(palette, sp),
                _buildMemoryTab(palette, sp),
                _buildTuningTab(palette, sp),
                _buildConsoleTab(palette),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRoutingTab(AppPalette palette) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        SettingsToggle(
          label: 'Simulate primary outage',
          subtitle: 'Test automatic failover routing across backup models',
          icon: Icons.alt_route_rounded,
          value: _geminiOutage,
          onChanged: (_) => _triggerOutageSimulation(),
          accentColor: palette.accent,
        ),
        const AppSectionLabel('Configured model routes'),
        AppCard(
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              for (int i = 0; i < _models.length; i++) ...[
                if (i > 0)
                  Divider(height: 1, thickness: 1, color: palette.border),
                _modelRow(
                  palette,
                  _models.keys.elementAt(i),
                  _models.values.elementAt(i),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _modelRow(
    AppPalette palette,
    String name,
    Map<String, dynamic> meta,
  ) {
    final status = (meta['status'] ?? 'Idle').toString();
    final isOffline = status == 'Offline';
    final statusColor = isOffline
        ? palette.danger
        : status.contains('Fallback')
            ? palette.warning
            : palette.success;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: palette.chipSurface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: palette.border),
            ),
            alignment: Alignment.center,
            child: Text(
              '#${meta['priority']}',
              style: GoogleFonts.jetBrainsMono(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: palette.muted,
              ),
            ),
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
                  '${meta['region']} · ${meta['latency']}ms · ${meta['throughput']} tok/m',
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 11,
                    color: palette.muted,
                  ),
                ),
              ],
            ),
          ),
          AppPill(label: status, color: statusColor),
        ],
      ),
    );
  }

  Widget _buildAgentsTab(AppPalette palette, SettingsProvider sp) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        SettingsToggle(
          label: 'Autonomous sandbox mode',
          subtitle: 'Allow scoped file reads and sandboxed runs',
          icon: Icons.smart_toy_outlined,
          value: sp.autonomousMode,
          onChanged: (v) {
            sp.updateAiSettings(autonomousMode: v);
            setState(() => _consoleLogs.add('[SANDBOX] Autonomous mode: $v'));
            _syncAiSetting('autonomous_mode', v);
          },
          accentColor: palette.accent,
        ),
        if (sp.autonomousMode) ...[
          const AppSectionLabel('Sandbox permissions'),
          AppCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                _permRow(palette, 'Read workspace files', _permRead,
                    (v) => setState(() => _permRead = v)),
                Divider(height: 1, thickness: 1, color: palette.border),
                _permRow(palette, 'Modify source files', _permWrite,
                    (v) => setState(() => _permWrite = v)),
                Divider(height: 1, thickness: 1, color: palette.border),
                _permRow(palette, 'Execute terminal commands', _permExecute,
                    (v) => setState(() => _permExecute = v)),
                Divider(height: 1, thickness: 1, color: palette.border),
                _permRow(palette, 'Install dependencies', _permInstall,
                    (v) => setState(() => _permInstall = v)),
                Divider(height: 1, thickness: 1, color: palette.border),
                _permRow(palette, 'Deploy builds', _permDeploy,
                    (v) => setState(() => _permDeploy = v)),
              ],
            ),
          ),
          const AppSectionLabel('Sandbox audit'),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final log in _sandboxLogs)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Text(
                      log,
                      style: GoogleFonts.jetBrainsMono(
                        fontSize: 11,
                        color: palette.muted,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
        const AppSectionLabel('Multi-agent synthesis'),
        SettingsToggle(
          label: 'Multi-agent debate',
          subtitle: 'Cross-check critical changes across specialized agents',
          icon: Icons.forum_outlined,
          value: sp.debateMode,
          onChanged: (v) {
            sp.updateAiSettings(debateMode: v);
            setState(() => _consoleLogs.add('[DEBATE] Debate mode: $v'));
            _syncAiSetting('debate_mode', v);
          },
          accentColor: palette.accent,
        ),
        if (sp.debateMode)
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'Consensus score',
                      style: GoogleFonts.inter(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: palette.text,
                      ),
                    ),
                    const Spacer(),
                    AppPill(
                      label: '${_consensusScore.toInt()}%',
                      color: palette.success,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                for (final entry in _debateLogs) ...[
                  Text(
                    entry['agent'] ?? '',
                    style: GoogleFonts.inter(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: palette.accent,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    entry['msg'] ?? '',
                    style: GoogleFonts.inter(
                      fontSize: 12,
                      color: palette.muted,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _permRow(
    AppPalette palette,
    String label,
    bool value,
    ValueChanged<bool> onChanged,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: GoogleFonts.inter(fontSize: 13, color: palette.text),
            ),
          ),
          Switch.adaptive(
            value: value,
            activeTrackColor: palette.accent,
            activeThumbColor: palette.surface,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Widget _buildMemoryTab(AppPalette palette, SettingsProvider sp) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        SettingsToggle(
          label: 'Workspace RAG context',
          subtitle: 'Retrieve indexed project files automatically',
          icon: Icons.hub_outlined,
          value: sp.ragContext,
          onChanged: (v) {
            sp.updateAiSettings(ragContext: v);
            _syncAiSetting('rag_context', v);
          },
          accentColor: palette.accent,
        ),
        if (sp.ragContext)
          AppCard(
            margin: const EdgeInsets.only(bottom: 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Vector index status',
                        style: GoogleFonts.inter(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: palette.text,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _staleEmbeddingIndex
                            ? 'Rebuilding embeddings...'
                            : 'Synchronized · 4,812 chunks',
                        style: GoogleFonts.inter(
                          fontSize: 12,
                          color: palette.muted,
                        ),
                      ),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: () =>
                      setState(() => _staleEmbeddingIndex = !_staleEmbeddingIndex),
                  child: Text(
                    _staleEmbeddingIndex ? 'Mark ready' : 'Reindex',
                    style: GoogleFonts.inter(
                      fontWeight: FontWeight.w600,
                      color: palette.accent,
                    ),
                  ),
                ),
              ],
            ),
          ),

        SettingsToggle(
          label: 'Persistent developer memory',
          subtitle: 'Remember coding style and architecture preferences',
          icon: Icons.psychology_outlined,
          value: sp.memoryPersist,
          onChanged: (v) {
            sp.updateAiSettings(memoryPersist: v);
            _syncAiSetting('memory_persist', v);
          },
          accentColor: palette.accent,
        ),
        if (sp.memoryPersist)
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _memoryInputController,
                        style: GoogleFonts.inter(
                          fontSize: 13,
                          color: palette.text,
                        ),
                        decoration: InputDecoration(
                          hintText: 'Add a coding preference...',
                          hintStyle: GoogleFonts.inter(
                            fontSize: 13,
                            color: palette.muted,
                          ),
                          filled: true,
                          fillColor: palette.chipSurface,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide(color: palette.border),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide(color: palette.accent),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      tooltip: 'Add memory',
                      onPressed: () {
                        final text = _memoryInputController.text.trim();
                        if (text.isEmpty) return;
                        setState(() {
                          _memories.add({
                            'id': DateTime.now().millisecondsSinceEpoch,
                            'text': text,
                            'pinned': false,
                            'encrypted': false,
                            'tier': 'Cloud Sync',
                          });
                          _memoryInputController.clear();
                        });
                        _syncAiSetting('memories', _memories);
                        _showToast('Preference saved.');
                      },
                      style: IconButton.styleFrom(
                        backgroundColor: palette.accentSoft,
                        foregroundColor: palette.accent,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      icon: const Icon(Icons.add_rounded, size: 18),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                for (int i = 0; i < _memories.length; i++) ...[
                  if (i > 0)
                    Divider(height: 14, thickness: 1, color: palette.border),
                  _memoryItemRow(palette, i),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _memoryItemRow(AppPalette palette, int idx) {
    final item = _memories[idx];
    final isPinned = item['pinned'] == true;
    final isEncrypted = item['encrypted'] == true;

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                isEncrypted
                    ? 'Encrypted memory item'
                    : (item['text'] ?? '').toString(),
                style: GoogleFonts.inter(
                  fontSize: 13,
                  color: isEncrypted ? palette.muted : palette.text,
                  fontStyle: isEncrypted ? FontStyle.italic : FontStyle.normal,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                (item['tier'] ?? 'Cloud Sync').toString(),
                style: GoogleFonts.inter(fontSize: 11, color: palette.muted),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: isPinned ? 'Unpin' : 'Pin',
          onPressed: () {
            setState(() => item['pinned'] = !isPinned);
            _syncAiSetting('memories', _memories);
          },
          icon: Icon(
            isPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
            size: 16,
            color: isPinned ? palette.accent : palette.muted,
          ),
        ),
        IconButton(
          tooltip: isEncrypted ? 'Unlock' : 'Lock',
          onPressed: () {
            setState(() => item['encrypted'] = !isEncrypted);
            _syncAiSetting('memories', _memories);
          },
          icon: Icon(
            isEncrypted ? Icons.lock_rounded : Icons.lock_open_rounded,
            size: 16,
            color: isEncrypted ? palette.warning : palette.muted,
          ),
        ),
        IconButton(
          tooltip: 'Delete',
          onPressed: () {
            setState(() => _memories.removeAt(idx));
            _syncAiSetting('memories', _memories);
          },
          icon: Icon(Icons.delete_outline_rounded,
              size: 16, color: palette.danger),
        ),
      ],
    );
  }

  Widget _buildTuningTab(AppPalette palette, SettingsProvider sp) {
    final costPerRequest = sp.maxTokens * 0.0000015;
    final predictedLatencySec = (sp.maxTokens / 1500).ceil();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        SettingsToggle(
          label: 'Token streaming',
          subtitle: 'Stream model output incrementally',
          icon: Icons.stream_rounded,
          value: sp.streaming,
          onChanged: (v) {
            sp.updateAiSettings(streaming: v);
            _syncAiSetting('streaming', v);
          },
          accentColor: palette.accent,
        ),
        if (sp.streaming) ...[
          SettingsSlider(
            label: 'Reveal cadence',
            value: _responseSpeed,
            min: 10,
            max: 100,
            divisions: 9,
            valueLabel: (v) => '${v.toInt()} ch/s',
            onChanged: (v) => setState(() => _responseSpeed = v),
            accentColor: palette.accent,
          ),
          SettingsSlider(
            label: 'Chunk emission size',
            value: _chunkSize,
            min: 2,
            max: 32,
            divisions: 15,
            valueLabel: (v) => '${v.toInt()} tok',
            onChanged: (v) => setState(() => _chunkSize = v),
            accentColor: palette.accent,
          ),
          SettingsToggle(
            label: 'Low-bandwidth mode',
            subtitle: 'Batch chunks over slower links',
            value: _lowBandwidthMode,
            onChanged: (v) => setState(() => _lowBandwidthMode = v),
            accentColor: palette.accent,
          ),
          SettingsToggle(
            label: 'Auto stream recovery',
            subtitle: 'Reconnect dropped streams quietly',
            value: _streamRecovery,
            onChanged: (v) => setState(() => _streamRecovery = v),
            accentColor: palette.accent,
          ),
        ],

        const AppSectionLabel('Hyperparameters'),
        SettingsSlider(
          label: 'Temperature',
          subtitle: 'Controls randomness vs determinism',
          icon: Icons.thermostat_rounded,
          value: sp.temperature,
          min: 0,
          max: 2,
          divisions: 20,
          onChanged: (v) {
            sp.updateAiSettings(temperature: v);
            _syncAiSetting('temperature', v);
          },
          accentColor: palette.accent,
        ),
        SettingsSlider(
          label: 'Max output tokens',
          subtitle:
              'Est. ~\$${costPerRequest.toStringAsFixed(5)} / turn · < ${predictedLatencySec}s',
          icon: Icons.token_outlined,
          value: sp.maxTokens,
          min: 256,
          max: 8192,
          divisions: 31,
          valueLabel: (v) => v.toInt().toString(),
          onChanged: (v) {
            sp.updateAiSettings(maxTokens: v);
            _syncAiSetting('max_tokens', v);
          },
          accentColor: palette.accent,
        ),
        SettingsSlider(
          label: 'Creativity balance',
          subtitle: 'Guide reasoning vs exploratory outputs',
          icon: Icons.balance_rounded,
          value: sp.creativity,
          min: 0,
          max: 1,
          divisions: 10,
          valueLabel: (v) =>
              v <= 0.3 ? 'Precise' : (v >= 0.7 ? 'Creative' : 'Balanced'),
          onChanged: (v) {
            sp.updateAiSettings(creativity: v);
            _syncAiSetting('creativity', v);
          },
          accentColor: palette.accent,
        ),
      ],
    );
  }

  Widget _buildConsoleTab(AppPalette palette) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      child: AppCard(
        padding: const EdgeInsets.all(14),
        radius: 12,
        child: Column(
          children: [
            Row(
              children: [
                Text(
                  'Telemetry log',
                  style: GoogleFonts.inter(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: palette.text,
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => setState(() => _consoleLogs.clear()),
                  child: Text(
                    'Clear',
                    style: GoogleFonts.inter(
                      fontSize: 12,
                      color: palette.muted,
                    ),
                  ),
                ),
              ],
            ),
            Divider(height: 12, thickness: 1, color: palette.border),
            Expanded(
              child: _consoleLogs.isEmpty
                  ? Center(
                      child: Text(
                        'No telemetry entries.',
                        style: GoogleFonts.inter(
                          fontSize: 13,
                          color: palette.muted,
                        ),
                      ),
                    )
                  : ListView.builder(
                      controller: _consoleScrollController,
                      itemCount: _consoleLogs.length,
                      itemBuilder: (context, index) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Text(
                          _consoleLogs[index],
                          style: GoogleFonts.jetBrainsMono(
                            fontSize: 11,
                            height: 1.45,
                            color: palette.text,
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
