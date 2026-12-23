import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import '../config/api_config.dart';
import '../models/plan_model.dart';
import '../services/api_service.dart';
import '../services/notification_service.dart';
import '../services/stream_service.dart';
import '../utils/file_download_helper.dart';

class PlanningProvider extends ChangeNotifier {
  static const String boxName = 'plans_box';

  PlanModel? _currentPlan;
  List<PlanModel> _history = [];
  bool _isLoading = false;
  List<String> _clarifyingQuestions = [];
  String? _pendingGoal;
  String? _pendingChatId;
  List<PlanFileEntry> _projectFiles = [];
  String? _selectedFilePath;
  int _lastSeq = 0;
  int _elapsedSeconds = 0;
  String? _lastError;

  StreamSubscription? _rawMessageSub;
  StreamSubscription<String>? _sseSub;
  http.Client? _sseClient;
  Timer? _pollTimer;
  Timer? _elapsedTimer;
  bool _sseReconnectAllowed = false;

  PlanModel? get currentPlan => _currentPlan;
  List<PlanModel> get history => _history;
  bool get isLoading => _isLoading;
  bool get hasActivePlan => _currentPlan != null;
  bool get isRunning => _currentPlan?.runState == PlanRunState.running;
  List<String> get clarifyingQuestions => _clarifyingQuestions;
  String? get pendingGoal => _pendingGoal;
  String? get pendingChatId => _pendingChatId;
  List<PlanFileEntry> get projectFiles => _projectFiles;
  String? get selectedFilePath => _selectedFilePath;
  int get lastSeq => _lastSeq;
  int get elapsedSeconds => _elapsedSeconds;
  String? get lastError => _lastError;

  PlanFileEntry? get selectedFile {
    if (_projectFiles.isEmpty) return null;
    if (_selectedFilePath == null) return _projectFiles.first;
    return _projectFiles.firstWhere(
      (f) => f.path == _selectedFilePath,
      orElse: () => _projectFiles.first,
    );
  }

  late final Future<void> ready;

  PlanningProvider() {
    ready = _init();
  }

  Future<void> _init() async {
    _isLoading = true;
    notifyListeners();

    if (!Hive.isAdapterRegistered(1)) Hive.registerAdapter(PlanStepStatusAdapter());
    if (!Hive.isAdapterRegistered(2)) Hive.registerAdapter(PlanStepAdapter());
    if (!Hive.isAdapterRegistered(3)) Hive.registerAdapter(PlanModelAdapter());

    await Hive.openBox<PlanModel>(boxName);
    await _loadHistory();

    _rawMessageSub = NotificationService().rawMessageStream.listen((message) {
      if (message['type'] == 'plan_created' && message['plan'] is Map<String, dynamic>) {
        final plan = PlanModel.fromJson(message['plan'] as Map<String, dynamic>);
        setCurrentPlan(plan);
      } else if (message['type'] == 'plan_step_update') {
        final stepId = message['step_id']?.toString() ?? '';
        final status = PlanStep.statusFromString(message['status']?.toString());
        updateStepStatus(
          stepId,
          status,
          output: message['output']?.toString(),
          diff: message['diff']?.toString(),
        );
      } else if (message['type'] == 'execution_log') {
        updateStepLog(
          message['step_id']?.toString() ?? '',
          message['output']?.toString() ?? '',
        );
      }
    });

    if (_history.isNotEmpty) {
      final latest = _history.first;
      final hasRunning =
          latest.steps.any((s) => s.status == PlanStepStatus.running);
      if (latest.isApproved && hasRunning) {
        _currentPlan = latest;
        _startPollingFallback(_currentPlan!.id, null);
      }
    }

    _isLoading = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _rawMessageSub?.cancel();
    _stopSse();
    _pollTimer?.cancel();
    _elapsedTimer?.cancel();
    super.dispose();
  }

  void _stopSse() {
    _sseReconnectAllowed = false;
    _sseSub?.cancel();
    _sseSub = null;
    _sseClient?.close();
    _sseClient = null;
  }

  void _syncElapsedTimer() {
    final plan = _currentPlan;
    if (plan != null && plan.runState == PlanRunState.running) {
      if (_elapsedTimer == null) {
        _elapsedSeconds = plan.elapsedS.round();
        _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          _elapsedSeconds += 1;
          notifyListeners();
        });
      }
    } else {
      _elapsedTimer?.cancel();
      _elapsedTimer = null;
      if (plan != null) {
        _elapsedSeconds = plan.elapsedS.round();
      }
    }
  }

  Future<void> clearSessionData() async {
    _stopSse();
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    _currentPlan = null;
    _history = [];
    _clarifyingQuestions = [];
    _pendingGoal = null;
    _pendingChatId = null;
    _projectFiles = [];
    _selectedFilePath = null;
    _lastSeq = 0;
    _lastError = null;
    if (Hive.isBoxOpen(boxName)) {
      await Hive.box<PlanModel>(boxName).clear();
    }
    notifyListeners();
  }

  Future<void> _loadHistory() async {
    try {
      final box = Hive.box<PlanModel>(boxName);
      _history = box.values.toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      notifyListeners();
    } catch (e) {
      debugPrint('Error loading planning history: $e');
    }
  }

  Future<void> _persistLocal(PlanModel plan) async {
    if (!Hive.isBoxOpen(boxName)) return;
    await Hive.box<PlanModel>(boxName).put(plan.id, plan);
    final idx = _history.indexWhere((p) => p.id == plan.id);
    if (idx == -1) {
      _history.insert(0, plan);
    } else {
      _history[idx] = plan;
    }
  }

  void setCurrentPlan(PlanModel plan) {
    _currentPlan = plan;
    _lastSeq = plan.seq;
    _projectFiles = List<PlanFileEntry>.from(plan.files);
    if (_projectFiles.isNotEmpty && _selectedFilePath == null) {
      _selectedFilePath = _projectFiles.first.path;
    }
    _syncElapsedTimer();
    notifyListeners();
  }

  void dismissQuestions() {
    _clarifyingQuestions = [];
    _pendingGoal = null;
    _pendingChatId = null;
    notifyListeners();
  }

  void selectFile(String path) {
    _selectedFilePath = path;
    notifyListeners();
  }

  Future<void> loadUserPlans(String userId, String? token) async {
    if (userId.isEmpty || token == null || token.isEmpty) return;
    try {
      final uri = Uri.parse('${ApiConfig.baseUrl}/api/plan/user/$userId');
      final response = await http.get(uri, headers: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $token',
      }).timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        final raw = jsonDecode(response.body) as List;
        final plans = raw
            .whereType<Map<String, dynamic>>()
            .map(PlanModel.fromJson)
            .toList();
        _history = plans;
        if (Hive.isBoxOpen(boxName)) {
          final box = Hive.box<PlanModel>(boxName);
          for (final p in plans) {
            await box.put(p.id, p);
          }
        }
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Failed loading user plans: $e');
    }
  }

  Future<void> openPlan(PlanModel plan, {String? token}) async {
    _stopSse();
    _clarifyingQuestions = [];
    _pendingGoal = null;
    _lastError = null;
    setCurrentPlan(plan);
    if (token != null && token.isNotEmpty) {
      await fetchPlanStatus(plan.id, token: token);
      await fetchProjectFiles(plan.id, token: token);
      if (_currentPlan?.runState == PlanRunState.running) {
        _connectEventStream(plan.id, token: token);
      }
    }
  }

  Future<List<String>> fetchQuestions(
    String prompt,
    String userId,
    String? token, {
    String? chatId,
  }) async {
    _lastError = null;
    try {
      final url = Uri.parse('${ApiConfig.baseUrl}/api/plan/questions');
      final response = await http
          .post(
            url,
            headers: {
              'Content-Type': 'application/json',
              if (token != null) 'Authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'user_id': userId,
              'prompt': prompt,
              'chat_id': ?chatId,
            }),
          )
          .timeout(const Duration(seconds: 18));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final qs = (data['questions'] as List?)
                ?.map((e) => e.toString().trim())
                .where((q) => q.isNotEmpty)
                .take(3)
                .toList() ??
            [];
        if (qs.isNotEmpty) {
          _clarifyingQuestions = qs;
          _pendingGoal = prompt;
          _pendingChatId = chatId;
          notifyListeners();
        }
        return qs;
      }
    } catch (e) {
      debugPrint('Clarifying questions skipped: $e');
    }
    return const [];
  }

  Future<void> generatePlan(
    String prompt,
    String userId,
    String? token, {
    String? chatId,
    Map<String, String>? answers,
  }) async {
    if (!AiStreamService.isEndpointConfigured(ApiConfig.baseUrl)) {
      throw AiUnavailableException();
    }
    _isLoading = true;
    _lastError = null;
    _clarifyingQuestions = [];
    _pendingGoal = null;
    _pendingChatId = null;
    notifyListeners();

    try {
      final url = Uri.parse('${ApiConfig.baseUrl}/api/plan');
      final response = await http
          .post(
            url,
            headers: {
              'Content-Type': 'application/json',
              if (token != null) 'Authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'user_id': userId,
              'prompt': prompt,
              'chat_id': ?chatId,
              if (answers != null && answers.isNotEmpty) 'answers': answers,
            }),
          )
          .timeout(AiStreamService.defaultInitialTimeout);

      if (response.statusCode == 200) {
        final rawData = jsonDecode(response.body) as Map<String, dynamic>;
        rawData['chat_id'] ??= chatId;
        final plan = PlanModel.fromJson(rawData);
        await _persistLocal(plan);
        setCurrentPlan(plan);
      } else {
        throw AiUnavailableException();
      }
    } catch (_) {
      throw AiUnavailableException();
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> fetchPlanStatus(String planId, {String? token}) async {
    try {
      final url = Uri.parse('${ApiConfig.baseUrl}/api/plan/$planId');
      final response = await http.get(
        url,
        headers: {
          'Content-Type': 'application/json',
          if (token != null) 'Authorization': 'Bearer $token',
        },
      );

      if (response.statusCode == 200) {
        final planData = jsonDecode(response.body) as Map<String, dynamic>;
        final plan = PlanModel.fromJson(planData);
        // Preserve already-loaded file contents if backend summary omits them
        final prevByPath = {for (final f in _projectFiles) f.path: f};
        if (plan.files.isNotEmpty) {
          _projectFiles = plan.files
              .map((f) => f.content.isEmpty && prevByPath.containsKey(f.path)
                  ? PlanFileEntry(
                      path: f.path,
                      badge: f.badge,
                      size: f.size,
                      content: prevByPath[f.path]!.content,
                      diff: f.diff.isNotEmpty ? f.diff : prevByPath[f.path]!.diff,
                    )
                  : f)
              .toList();
        }
        _currentPlan = plan;
        if (plan.seq > _lastSeq) _lastSeq = plan.seq;
        await _persistLocal(plan);
        _syncElapsedTimer();
        notifyListeners();

        if (plan.runState.isFinished || plan.runState == PlanRunState.paused) {
          _pollTimer?.cancel();
        }
      }
    } catch (e) {
      debugPrint('Error fetching plan status: $e');
    }
  }

  Future<void> fetchProjectFiles(String planId, {String? token}) async {
    try {
      final uri = Uri.parse('${ApiConfig.baseUrl}/api/plan/$planId/files');
      final response = await http.get(uri, headers: {
        'Content-Type': 'application/json',
        if (token != null) 'Authorization': 'Bearer $token',
      }).timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final files = (data['files'] as List?)
                ?.whereType<Map<String, dynamic>>()
                .map(PlanFileEntry.fromJson)
                .toList() ??
            [];
        _projectFiles = files;
        if (_projectFiles.isNotEmpty &&
            (_selectedFilePath == null ||
                !_projectFiles.any((f) => f.path == _selectedFilePath))) {
          _selectedFilePath = _projectFiles.first.path;
        }
        if (_currentPlan?.id == planId) {
          _currentPlan!.files = files;
        }
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error fetching project files: $e');
    }
  }

  Future<bool> downloadProjectZip(String planId, {String? token}) async {
    try {
      final uri = Uri.parse('${ApiConfig.baseUrl}/api/plan/$planId/files/zip');
      final response = await http.get(uri, headers: {
        if (token != null) 'Authorization': 'Bearer $token',
      });
      if (response.statusCode == 200) {
        return await triggerBrowserDownload(
          response.bodyBytes,
          '${_currentPlan?.title.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_') ?? planId}.zip',
          'application/zip',
        );
      }
    } catch (e) {
      _lastError = 'ZIP download failed: $e';
      notifyListeners();
    }
    return false;
  }

  Future<bool> downloadProjectFile(String planId, String path, {String? token}) async {
    try {
      final uri = Uri.parse('${ApiConfig.baseUrl}/api/plan/$planId/files/download')
          .replace(queryParameters: {'path': path});
      final response = await http.get(uri, headers: {
        if (token != null) 'Authorization': 'Bearer $token',
      });
      if (response.statusCode == 200) {
        final name = path.split('/').last;
        return await triggerBrowserDownload(
          response.bodyBytes,
          name,
          'text/plain; charset=utf-8',
        );
      }
    } catch (e) {
      _lastError = 'Download failed: $e';
      notifyListeners();
    }
    return false;
  }

  void _connectEventStream(String planId, {String? token}) {
    _stopSse();
    _sseReconnectAllowed = true;
    final client = http.Client();
    _sseClient = client;

    final uri = Uri.parse('${ApiConfig.baseUrl}/api/plan/$planId/events')
        .replace(queryParameters: {'since_seq': '$_lastSeq'});
    final request = http.Request('GET', uri)
      ..headers['Accept'] = 'text/event-stream'
      ..headers['Cache-Control'] = 'no-cache'
      ..headers['ngrok-skip-browser-warning'] = 'true';
    if (token != null && token.isNotEmpty) {
      request.headers['Authorization'] = 'Bearer $token';
    }

    client.send(request).then((streamed) {
      if (streamed.statusCode != 200) {
        _startPollingFallback(planId, token);
        return;
      }
      final buffer = StringBuffer();
      _sseSub = streamed.stream
          .transform(utf8.decoder)
          .listen((chunk) {
            buffer.write(chunk);
            final text = buffer.toString();
            // sse_starlette uses CRLF (\r\n\r\n); handle both LF and CRLF delimiters.
            final blocks = text.split(RegExp(r'\r?\n\r?\n'));
            buffer.clear();
            buffer.write(blocks.removeLast());
            for (final block in blocks) {
              _handleSseBlock(planId, block, token: token);
            }
          }, onError: (_) {
            if (_sseReconnectAllowed && _currentPlan?.runState == PlanRunState.running) {
              Future.delayed(const Duration(seconds: 2), () {
                if (_sseReconnectAllowed &&
                    _currentPlan?.id == planId &&
                    _currentPlan?.runState == PlanRunState.running) {
                  _connectEventStream(planId, token: token);
                }
              });
            }
          }, onDone: () {
            final trailing = buffer.toString().trim();
            if (trailing.isNotEmpty) {
              _handleSseBlock(planId, trailing, token: token);
              buffer.clear();
            }
            if (_sseReconnectAllowed && _currentPlan?.runState == PlanRunState.running) {
              Future.delayed(const Duration(seconds: 2), () {
                if (_sseReconnectAllowed &&
                    _currentPlan?.id == planId &&
                    _currentPlan?.runState == PlanRunState.running) {
                  _connectEventStream(planId, token: token);
                }
              });
            }
          });
    }).catchError((_) {
      _startPollingFallback(planId, token);
    });
  }

  void _handleSseBlock(String planId, String block, {String? token}) {
    String? eventName;
    String? dataLine;
    for (final raw in block.split('\n')) {
      final line = raw.trim();
      if (line.startsWith('event:')) {
        eventName = line.substring(6).trim();
      } else if (line.startsWith('data:')) {
        dataLine = line.substring(5).trim();
      }
    }
    if (dataLine == null || dataLine.isEmpty || eventName == 'ping') return;
    Map<String, dynamic> payload;
    try {
      payload = jsonDecode(dataLine) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final seq = (payload['seq'] as num?)?.toInt() ?? 0;
    // Strict deduplication on reconnect replay
    if (seq > 0 && seq <= _lastSeq) return;
    if (seq > _lastSeq) _lastSeq = seq;

    final plan = _currentPlan;
    if (plan == null || plan.id != planId) return;
    final ev = (payload['event'] ?? eventName ?? '').toString();
    final stepId = payload['step_id']?.toString();
    final step = stepId != null
        ? plan.steps.where((s) => s.id == stepId).firstOrNull
        : null;

    switch (ev) {
      case 'plan_ready':
        if (payload['run_state'] != null) {
          plan.runState = PlanRunStateX.fromString(payload['run_state']?.toString());
        }
        break;
      case 'step_started':
        if (step != null) {
          step.status = PlanStepStatus.running;
          step.error = null;
        }
        plan.runState = PlanRunState.running;
        break;
      case 'log':
        if (step != null && payload['message'] != null) {
          final msg = payload['message'].toString();
          step.logs ??= [];
          step.logs!.add(msg);
          if (msg.startsWith('Attempt ')) {
            step.approach = msg;
          }
        }
        break;
      case 'file_changed':
        final path = payload['path']?.toString() ?? '';
        if (path.isNotEmpty) {
          final entry = PlanFileEntry(
            path: path,
            badge: payload['badge']?.toString() ?? 'new',
            size: (payload['size'] as num?)?.toInt() ?? 0,
            diff: payload['diff']?.toString() ?? '',
          );
          final idx = _projectFiles.indexWhere((f) => f.path == path);
          if (idx == -1) {
            _projectFiles.add(entry);
          } else {
            _projectFiles[idx] = PlanFileEntry(
              path: path,
              badge: entry.badge,
              size: entry.size,
              content: _projectFiles[idx].content,
              diff: entry.diff,
            );
          }
          _selectedFilePath ??= path;
        }
        break;
      case 'attempt_failed':
        if (step != null) {
          step.status = PlanStep.statusFromString(payload['status']?.toString() ?? 'retrying');
          step.error = payload['error']?.toString();
          step.attempts.add(PlanAttemptRecord(
            attempt: (payload['attempt'] as num?)?.toInt() ?? (step.attempts.length + 1),
            approach: step.approach ?? 'Attempt',
            status: 'failed',
            cause: payload['cause']?.toString(),
            error: payload['error']?.toString(),
          ));
          step.logs ??= [];
          step.logs!.add('Attempt ${payload['attempt']} failed: ${payload['error']}');
        }
        break;
      case 'step_done':
        if (step != null) {
          step.status = PlanStep.statusFromString(payload['status']?.toString() ?? 'done');
          if (payload['summary'] != null) step.output = payload['summary'].toString();
          if (payload['approach'] != null) step.approach = payload['approach'].toString();
          step.error = null;
        }
        break;
      case 'step_failed':
        if (step != null) {
          step.status = PlanStep.statusFromString(payload['status']?.toString() ?? 'failed');
          step.error = payload['error']?.toString();
        }
        if (payload['paused_info'] is Map<String, dynamic>) {
          plan.pausedInfo = payload['paused_info'] as Map<String, dynamic>;
        }
        break;
      case 'run_done':
        plan.runState = PlanRunStateX.fromString(payload['run_state']?.toString());
        if (payload['summary'] != null) plan.summary = payload['summary'].toString();
        if (payload['elapsed_s'] != null) {
          plan.elapsedS = (payload['elapsed_s'] as num).toDouble();
          _elapsedSeconds = plan.elapsedS.round();
        }
        if (payload['retry_count'] != null) {
          plan.retryCount = (payload['retry_count'] as num).toInt();
        }
        if (payload['run_instructions'] != null) {
          plan.runInstructions = payload['run_instructions'].toString();
        }
        if (payload['paused_info'] is Map<String, dynamic>) {
          plan.pausedInfo = payload['paused_info'] as Map<String, dynamic>;
        }
        if (payload['checks'] is List) {
          plan.checks = (payload['checks'] as List)
              .whereType<Map<String, dynamic>>()
              .map(PlanCheckResult.fromJson)
              .toList();
        }
        _stopSse();
        _pollTimer?.cancel();
        fetchProjectFiles(planId, token: token);
        break;
    }

    plan.seq = _lastSeq;
    _syncElapsedTimer();
    _persistLocal(plan);
    notifyListeners();
  }

  void _startPollingFallback(String planId, String? token) {
    _pollTimer?.cancel();
    var inFlight = false;
    _pollTimer = Timer.periodic(const Duration(seconds: 3), (timer) async {
      if (_currentPlan == null || !_currentPlan!.isApproved) {
        timer.cancel();
        return;
      }
      if (_currentPlan!.runState.isFinished ||
          _currentPlan!.runState == PlanRunState.paused) {
        timer.cancel();
        return;
      }
      if (inFlight) return;
      inFlight = true;
      try {
        await fetchPlanStatus(planId, token: token);
      } finally {
        inFlight = false;
      }
    });
  }

  Future<void> approvePlan(String userId, String? token) async {
    final plan = _currentPlan;
    if (plan == null) return;
    final validationErr = validateStepOrder(plan.steps);
    if (validationErr != null) {
      _lastError = validationErr;
      notifyListeners();
      return;
    }

    plan.isApproved = true;
    plan.runState = PlanRunState.running;
    plan.pausedInfo = null;
    _lastError = null;
    _lastSeq = 0;
    await _persistLocal(plan);
    _syncElapsedTimer();
    notifyListeners();

    try {
      final url = Uri.parse('${ApiConfig.baseUrl}/api/plan/${plan.id}/execute');
      final response = await http.post(
        url,
        headers: {
          'Content-Type': 'application/json',
          if (token != null) 'Authorization': 'Bearer $token',
        },
        body: jsonEncode(plan.toJson()),
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        plan.runId = data['run_id']?.toString() ?? plan.runId;
        _connectEventStream(plan.id, token: token);
      } else {
        plan.runState = PlanRunState.failed;
        _lastError = 'Failed to start execution (${response.statusCode}).';
        _syncElapsedTimer();
        notifyListeners();
      }
    } catch (e) {
      plan.runState = PlanRunState.failed;
      _lastError = 'Error starting execution: $e';
      _syncElapsedTimer();
      notifyListeners();
    }
  }

  Future<void> pausePlan(String? token) async {
    final plan = _currentPlan;
    if (plan == null) return;
    try {
      await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/plan/${plan.id}/pause'),
        headers: {if (token != null) 'Authorization': 'Bearer $token'},
      );
      plan.runState = PlanRunState.paused;
      _syncElapsedTimer();
      notifyListeners();
    } catch (e) {
      _lastError = 'Pause failed: $e';
      notifyListeners();
    }
  }

  Future<void> resumePlan(String? token) async {
    final plan = _currentPlan;
    if (plan == null) return;
    try {
      await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/plan/${plan.id}/resume'),
        headers: {if (token != null) 'Authorization': 'Bearer $token'},
      );
      plan.runState = PlanRunState.running;
      plan.pausedInfo = null;
      _syncElapsedTimer();
      _connectEventStream(plan.id, token: token);
      notifyListeners();
    } catch (e) {
      _lastError = 'Resume failed: $e';
      notifyListeners();
    }
  }

  Future<void> stopPlan(String? token) async {
    final plan = _currentPlan;
    if (plan == null) return;
    try {
      await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/plan/${plan.id}/stop'),
        headers: {if (token != null) 'Authorization': 'Bearer $token'},
      );
      plan.runState = PlanRunState.stopped;
      _stopSse();
      _syncElapsedTimer();
      notifyListeners();
    } catch (e) {
      _lastError = 'Stop failed: $e';
      notifyListeners();
    }
  }

  Future<void> retryStep(String stepId, String? token) async {
    final plan = _currentPlan;
    if (plan == null) return;
    try {
      await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/plan/${plan.id}/steps/$stepId/retry'),
        headers: {if (token != null) 'Authorization': 'Bearer $token'},
      );
      final step = plan.steps.where((s) => s.id == stepId).firstOrNull;
      if (step != null) {
        step.status = PlanStepStatus.pending;
        step.error = null;
      }
      plan.runState = PlanRunState.running;
      plan.pausedInfo = null;
      _syncElapsedTimer();
      _connectEventStream(plan.id, token: token);
      notifyListeners();
    } catch (e) {
      _lastError = 'Retry failed: $e';
      notifyListeners();
    }
  }

  Future<void> skipStep(String stepId, String? token) async {
    final plan = _currentPlan;
    if (plan == null) return;
    try {
      await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/plan/${plan.id}/steps/$stepId/skip'),
        headers: {if (token != null) 'Authorization': 'Bearer $token'},
      );
      final step = plan.steps.where((s) => s.id == stepId).firstOrNull;
      if (step != null) {
        step.status = PlanStepStatus.skipped;
      }
      await _persistLocal(plan);
      notifyListeners();
    } catch (e) {
      _lastError = 'Skip failed: $e';
      notifyListeners();
    }
  }

  Future<void> addFollowUp(String prompt, String? token) async {
    final plan = _currentPlan;
    if (plan == null || prompt.trim().isEmpty) return;
    _isLoading = true;
    notifyListeners();
    try {
      final response = await http.post(
        Uri.parse('${ApiConfig.baseUrl}/api/plan/${plan.id}/followup'),
        headers: {
          'Content-Type': 'application/json',
          if (token != null) 'Authorization': 'Bearer $token',
        },
        body: jsonEncode({'prompt': prompt.trim()}),
      );
      if (response.statusCode == 200) {
        final updated = PlanModel.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
        await _persistLocal(updated);
        setCurrentPlan(updated);
      } else {
        _lastError = 'Follow-up failed (${response.statusCode}).';
      }
    } catch (e) {
      _lastError = 'Follow-up failed: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> updateStepStatus(
    String stepId,
    PlanStepStatus status, {
    String? output,
    String? diff,
  }) async {
    if (_currentPlan != null) {
      final index = _currentPlan!.steps.indexWhere((s) => s.id == stepId);
      if (index != -1) {
        final step = _currentPlan!.steps[index];
        step.status = status;
        if (output != null) step.output = output;
        if (diff != null) step.diff = diff;
        await _persistLocal(_currentPlan!);
        notifyListeners();
      }
    }
  }

  void updateStepLog(String stepId, String log) {
    if (_currentPlan != null) {
      final stepIndex = _currentPlan!.steps.indexWhere((s) => s.id == stepId);
      if (stepIndex != -1) {
        final step = _currentPlan!.steps[stepIndex];
        step.logs ??= [];
        step.logs!.add(log);
        notifyListeners();
        _persistLocal(_currentPlan!);
      }
    }
  }

  /// Validates both dependency order AND cycle freedom (Kahn's topological sort).
  String? validateStepOrder(List<PlanStep> candidateOrder) {
    final ids = candidateOrder.map((s) => s.id).toList();
    final idSet = ids.toSet();
    if (idSet.length != ids.length) {
      return 'Plan contains duplicate step IDs.';
    }

    final indexById = <String, int>{};
    for (var i = 0; i < candidateOrder.length; i++) {
      indexById[candidateOrder[i].id] = i;
    }

    // Cycle check via Kahn's algorithm
    final inDegree = <String, int>{};
    final children = <String, List<String>>{};
    for (final s in candidateOrder) {
      inDegree[s.id] = 0;
      children[s.id] = [];
    }
    for (final s in candidateOrder) {
      for (final dep in s.dependsOn) {
        if (dep == s.id) {
          return '"${s.title}" cannot depend on itself.';
        }
        if (!idSet.contains(dep)) {
          return '"${s.title}" depends on unknown step "$dep".';
        }
        inDegree[s.id] = (inDegree[s.id] ?? 0) + 1;
        children[dep]!.add(s.id);
      }
    }
    final queue = inDegree.entries
        .where((e) => e.value == 0)
        .map((e) => e.key)
        .toList();
    var visited = 0;
    while (queue.isNotEmpty) {
      final cur = queue.removeAt(0);
      visited += 1;
      for (final nxt in children[cur] ?? const <String>[]) {
        inDegree[nxt] = (inDegree[nxt] ?? 0) - 1;
        if (inDegree[nxt] == 0) queue.add(nxt);
      }
    }
    if (visited != candidateOrder.length) {
      return 'Plan contains a dependency cycle.';
    }

    // Order check
    for (var i = 0; i < candidateOrder.length; i++) {
      final step = candidateOrder[i];
      for (final dep in step.dependsOn) {
        final depIdx = indexById[dep];
        if (depIdx != null && depIdx > i) {
          return '"${step.title}" depends on "$dep" and must stay after it.';
        }
      }
    }
    return null;
  }

  /// Reorder steps; rejects moves that violate dependencies and returns an error string.
  String? reorderSteps(int oldIndex, int newIndex) {
    if (_currentPlan == null) return null;
    final steps = _currentPlan!.steps;
    if (oldIndex < 0 || oldIndex >= steps.length) return null;
    final adjustedNew = newIndex > oldIndex ? newIndex - 1 : newIndex;
    final clampedNew = adjustedNew.clamp(0, steps.length - 1);
    final candidate = List<PlanStep>.from(steps);
    final moved = candidate.removeAt(oldIndex);
    candidate.insert(clampedNew, moved);

    final violation = validateStepOrder(candidate);
    if (violation != null) return violation;

    _currentPlan!.steps
      ..clear()
      ..addAll(candidate);
    notifyListeners();
    _persistLocal(_currentPlan!);
    return null;
  }

  void addStep(PlanStep step) {
    if (_currentPlan != null) {
      _currentPlan!.steps.add(step);
      notifyListeners();
      _persistLocal(_currentPlan!);
    }
  }

  /// Delete a step; rejects deletion if another remaining step depends on it.
  String? removeStep(String stepId) {
    if (_currentPlan == null) return null;
    final dependent = _currentPlan!.steps
        .where((s) => s.dependsOn.contains(stepId))
        .toList();
    if (dependent.isNotEmpty) {
      return 'Cannot delete "$stepId": "${dependent.first.title}" depends on it.';
    }
    _currentPlan!.steps.removeWhere((s) => s.id == stepId);
    notifyListeners();
    _persistLocal(_currentPlan!);
    return null;
  }

  void updateStep(
    String stepId, {
    String? title,
    String? description,
    String? role,
    List<String>? expectedFiles,
  }) {
    if (_currentPlan != null) {
      final index = _currentPlan!.steps.indexWhere((s) => s.id == stepId);
      if (index != -1) {
        final step = _currentPlan!.steps[index];
        final newStep = PlanStep(
          id: step.id,
          title: title ?? step.title,
          description: description ?? step.description,
          status: step.status,
          output: step.output,
          logs: step.logs,
          toolCall: step.toolCall,
          diff: step.diff,
          role: role ?? step.role,
          dependsOn: step.dependsOn,
          expectedFiles: expectedFiles ?? step.expectedFiles,
          attempts: step.attempts,
          approach: step.approach,
          error: step.error,
        );
        _currentPlan!.steps[index] = newStep;
        notifyListeners();
        _persistLocal(_currentPlan!);
      }
    }
  }

  Future<void> clearActivePlan() async {
    final removed = _currentPlan;
    _stopSse();
    _pollTimer?.cancel();
    _pollTimer = null;
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _currentPlan = null;
    _projectFiles = [];
    _selectedFilePath = null;
    _clarifyingQuestions = [];
    _pendingGoal = null;
    _lastSeq = 0;
    if (removed != null && !removed.isApproved) {
      _history.removeWhere((p) => p.id == removed.id);
      if (Hive.isBoxOpen(boxName)) {
        await Hive.box<PlanModel>(boxName).delete(removed.id);
      }
    }
    notifyListeners();
  }
}
