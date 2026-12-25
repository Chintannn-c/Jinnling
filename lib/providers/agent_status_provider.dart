import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../config/api_config.dart';
import '../models/agent_status.dart';

/// Holds live Jinnling Agent status, shared 5-hour token window, and persisted model choice.
class AgentStatusProvider extends ChangeNotifier {
  static const _prefsKey = 'jinnling_agent_selected_model';

  final http.Client? _injectedClient;
  http.Client? _ownedClient;
  http.Client get _client => _injectedClient ?? (_ownedClient ??= http.Client());
  String? _token;
  AgentStatus? _status;
  PlansCatalog? _plansCatalog;
  UserSubscription? _subscription;
  Duration _serverClockOffset = Duration.zero;
  bool _isLoading = false;
  bool _plansLoading = false;
  String? _plansError;
  String? _error;
  String? _selectedModelId;
  String? _modelFallbackNotice;

  AgentStatusProvider({http.Client? client}) : _injectedClient = client {
    unawaited(_loadSavedSelection());
  }

  AgentStatus? get status => _status;
  PlansCatalog? get plansCatalog => _plansCatalog;
  UserSubscription? get subscription => _subscription ?? _status?.subscription;
  bool get isLoading => _isLoading;
  bool get plansLoading => _plansLoading;
  String? get plansError => _plansError;
  String? get error => _error;
  Duration get serverClockOffset => _serverClockOffset;
  String? get selectedModelId => _selectedModelId;
  String? get modelFallbackNotice => _modelFallbackNotice;
  DateTime get nowUtc => DateTime.now().toUtc().add(_serverClockOffset);

  String? consumeModelFallbackNotice() {
    final msg = _modelFallbackNotice;
    _modelFallbackNotice = null;
    return msg;
  }

  List<AgentModelOption> get allowedModelOptions =>
      (_status?.modelOptions ?? const []).where((o) => !o.locked).toList();

  AgentModelOption? get selectedModelOption {
    final opts = allowedModelOptions;
    if (opts.isEmpty) return null;
    for (final o in opts) {
      if (o.id == _selectedModelId && o.available) return o;
    }
    return opts.firstWhere((o) => o.available, orElse: () => opts.first);
  }

  Future<void> _loadSavedSelection() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_prefsKey);
      if (saved != null && saved.isNotEmpty && _selectedModelId == null) {
        _selectedModelId = saved;
        notifyListeners();
      }
    } catch (_) {}
  }

  void _persistModel(String id) {
    unawaited(
      SharedPreferences.getInstance()
          .then((p) => p.setString(_prefsKey, id))
          .catchError((_) => false),
    );
  }

  void selectModel(String id) {
    final st = _status;
    if (st != null && st.isLimitReached) return;
    if (st != null && !allowedModelOptions.any((o) => o.id == id && o.available)) {
      return;
    }
    if (_selectedModelId == id) return;
    _selectedModelId = id;
    notifyListeners();
    _persistModel(id);
  }

  void setToken(String? token) {
    if (_token == token) return;
    _token = token;
    if (_token == null) {
      _status = null;
      _subscription = null;
      _plansCatalog = null;
      _plansError = null;
      _selectedModelId = null;
      _modelFallbackNotice = null;
      _error = null;
      _isLoading = false;
      _serverClockOffset = Duration.zero;
      unawaited(
        SharedPreferences.getInstance()
            .then((p) => p.remove(_prefsKey))
            .catchError((_) => false),
      );
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _ownedClient?.close();
    _ownedClient = null;
    super.dispose();
  }

  void applySnapshot(Map<String, dynamic> json) {
    _ingestStatus(json);
    _isLoading = false;
    notifyListeners();
  }

  void _ingestStatus(Map<String, dynamic> json) {
    final prevStatus = _status;
    final prevSelected = _selectedModelId;
    final parsed = AgentStatus.fromJson(json);
    if (parsed.serverTime != null) {
      _serverClockOffset = parsed.serverTime!.difference(DateTime.now().toUtc());
    }
    _status = parsed;
    if (parsed.subscription != null) {
      _subscription = parsed.subscription;
    }
    _error = null;
    final opts = parsed.modelOptions.where((o) => !o.locked).toList();
    if (opts.isNotEmpty) {
      final stillAllowed = opts.any((o) => o.id == prevSelected);
      final stillAvailable = opts.any((o) => o.id == prevSelected && o.available);
      if (prevSelected == null || !stillAllowed || !stillAvailable) {
        final next = opts.firstWhere((o) => o.available, orElse: () => opts.first);
        final prevLabel = prevStatus?.modelOptions
                .cast<AgentModelOption?>()
                .firstWhere((o) => o?.id == prevSelected, orElse: () => null)
                ?.readableName ??
            _plansCatalog?.modelDisplayNames[prevSelected] ??
            prevSelected;
        final planExpiredOrDropped = prevSelected != null && !stillAllowed;
        _selectedModelId = next.id;
        _persistModel(next.id);
        if (planExpiredOrDropped && (prevStatus != null || parsed.subscription?.status == 'expired')) {
          final isExpired = parsed.subscription?.status == 'expired';
          _modelFallbackNotice = isExpired
              ? 'Your plan expired. Switched from $prevLabel to ${next.readableName}.'
              : '$prevLabel is not in your current plan. Switched to ${next.readableName}.';
        }
      }
    }
  }

  Future<void> fetchStatus({bool silent = false}) async {
    if (_token == null || _token!.isEmpty) return;
    if (!silent) {
      _isLoading = _status == null;
      _error = null;
      notifyListeners();
    }
    try {
      final response = await _client
          .get(
            Uri.parse('${ApiConfig.baseUrl}${ApiConfig.agentStatus}'),
            headers: ApiConfig.headers(token: _token),
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        _ingestStatus(jsonDecode(response.body) as Map<String, dynamic>);
      } else {
        _error = 'Could not load status (${response.statusCode}).';
      }
    } catch (_) {
      _error = 'Unable to reach server.';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> fetchPlans() async {
    _plansLoading = _plansCatalog == null;
    _plansError = null;
    notifyListeners();
    final client = _injectedClient ?? http.Client();
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Bypass-Tunnel-Reminder': 'true',
      'ngrok-skip-browser-warning': 'true',
      if (_token != null && _token!.isNotEmpty) 'Authorization': 'Bearer $_token',
    };
    try {
      final plansResp = await client
          .get(Uri.parse('${ApiConfig.baseUrl}${ApiConfig.plans}'), headers: headers)
          .timeout(const Duration(seconds: 8));
      if (plansResp.statusCode == 200) {
        _plansCatalog = PlansCatalog.fromJson(
          jsonDecode(plansResp.body) as Map<String, dynamic>,
        );
      } else {
        _plansError = 'Could not load plans (${plansResp.statusCode}).';
      }
      if (_token != null && _token!.isNotEmpty) {
        final subResp = await client
            .get(Uri.parse('${ApiConfig.baseUrl}${ApiConfig.subscription}'), headers: headers)
            .timeout(const Duration(seconds: 8));
        if (subResp.statusCode == 200) {
          _subscription = UserSubscription.fromJson(
            jsonDecode(subResp.body) as Map<String, dynamic>,
          );
        }
        // Keep picker models in sync with any plan activation or expiry without restarting.
        final statusResp = await client
            .get(Uri.parse('${ApiConfig.baseUrl}${ApiConfig.agentStatus}'), headers: headers)
            .timeout(const Duration(seconds: 8));
        if (statusResp.statusCode == 200) {
          _ingestStatus(jsonDecode(statusResp.body) as Map<String, dynamic>);
        }
      }
    } catch (_) {
      _plansError = 'Unable to reach server.';
    } finally {
      _plansLoading = false;
      if (_injectedClient == null) client.close();
      notifyListeners();
    }
  }
}
