import 'package:hive/hive.dart';

part 'plan_model.g.dart';

@HiveType(typeId: 1)
enum PlanStepStatus {
  @HiveField(0)
  pending,
  @HiveField(1)
  running,
  @HiveField(2)
  completed,
  @HiveField(3)
  failed,
  @HiveField(4)
  retrying,
  @HiveField(5)
  skipped,
}

extension PlanStepStatusX on PlanStepStatus {
  bool get isDone => this == PlanStepStatus.completed;
  String get wireValue => this == PlanStepStatus.completed ? 'done' : name;
  String get label => switch (this) {
        PlanStepStatus.pending => 'pending',
        PlanStepStatus.running => 'running',
        PlanStepStatus.retrying => 'retrying',
        PlanStepStatus.completed => 'done',
        PlanStepStatus.failed => 'failed',
        PlanStepStatus.skipped => 'skipped',
      };
}

enum PlanRunState {
  draft,
  running,
  paused,
  stopped,
  completed,
  completedWithIssues,
  failed,
}

extension PlanRunStateX on PlanRunState {
  String get wireValue => switch (this) {
        PlanRunState.completedWithIssues => 'completed_with_issues',
        _ => name,
      };

  String get label => switch (this) {
        PlanRunState.draft => 'Draft',
        PlanRunState.running => 'Running',
        PlanRunState.paused => 'Paused',
        PlanRunState.stopped => 'Stopped',
        PlanRunState.completed => 'Completed',
        PlanRunState.completedWithIssues => 'Completed with issues',
        PlanRunState.failed => 'Failed',
      };

  bool get isActive => this == PlanRunState.running;
  bool get isFinished =>
      this == PlanRunState.completed ||
      this == PlanRunState.completedWithIssues ||
      this == PlanRunState.failed ||
      this == PlanRunState.stopped;

  static PlanRunState fromString(String? raw) {
    return switch ((raw ?? 'draft').trim().toLowerCase()) {
      'running' => PlanRunState.running,
      'paused' => PlanRunState.paused,
      'stopped' => PlanRunState.stopped,
      'completed' => PlanRunState.completed,
      'completed_with_issues' => PlanRunState.completedWithIssues,
      'failed' => PlanRunState.failed,
      _ => PlanRunState.draft,
    };
  }
}

class PlanAttemptRecord {
  final int attempt;
  final String approach;
  final String status;
  final String? cause;
  final String? error;
  final String? timestamp;

  const PlanAttemptRecord({
    required this.attempt,
    required this.approach,
    required this.status,
    this.cause,
    this.error,
    this.timestamp,
  });

  factory PlanAttemptRecord.fromJson(Map<String, dynamic> json) {
    return PlanAttemptRecord(
      attempt: (json['attempt'] as num?)?.toInt() ?? 1,
      approach: (json['approach'] ?? '').toString(),
      status: (json['status'] ?? 'failed').toString(),
      cause: json['cause']?.toString(),
      error: json['error']?.toString(),
      timestamp: json['timestamp']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'attempt': attempt,
        'approach': approach,
        'status': status,
        if (cause != null) 'cause': cause,
        if (error != null) 'error': error,
        if (timestamp != null) 'timestamp': timestamp,
      };
}

class PlanFileEntry {
  final String path;
  final String badge; // 'new' or 'modified'
  final int size;
  final String content;
  final String diff;

  const PlanFileEntry({
    required this.path,
    this.badge = 'new',
    this.size = 0,
    this.content = '',
    this.diff = '',
  });

  factory PlanFileEntry.fromJson(Map<String, dynamic> json) {
    return PlanFileEntry(
      path: (json['path'] ?? '').toString(),
      badge: (json['badge'] ?? 'new').toString(),
      size: (json['size'] as num?)?.toInt() ?? 0,
      content: (json['content'] ?? '').toString(),
      diff: (json['diff'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'path': path,
        'badge': badge,
        'size': size,
        if (content.isNotEmpty) 'content': content,
        if (diff.isNotEmpty) 'diff': diff,
      };
}

class PlanCheckResult {
  final String type;
  final String path;
  final String status;
  final String detail;

  const PlanCheckResult({
    required this.type,
    required this.path,
    required this.status,
    required this.detail,
  });

  factory PlanCheckResult.fromJson(Map<String, dynamic> json) {
    return PlanCheckResult(
      type: (json['type'] ?? 'syntax').toString(),
      path: (json['path'] ?? '').toString(),
      status: (json['status'] ?? 'passed').toString(),
      detail: (json['detail'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'type': type,
        'path': path,
        'status': status,
        'detail': detail,
      };
}

@HiveType(typeId: 2)
class PlanStep extends HiveObject {
  @HiveField(0)
  final String id;

  @HiveField(1)
  final String title;

  @HiveField(2)
  final String description;

  @HiveField(3)
  PlanStepStatus status;

  @HiveField(4)
  String? output;

  @HiveField(5)
  List<String>? logs;

  @HiveField(6)
  Map<String, dynamic>? toolCall;

  @HiveField(7)
  String? diff;

  final String role;
  final List<String> dependsOn;
  final List<String> expectedFiles;
  final List<PlanAttemptRecord> attempts;
  String? approach;
  String? error;

  PlanStep({
    required this.id,
    required this.title,
    required this.description,
    this.status = PlanStepStatus.pending,
    this.output,
    this.logs,
    this.toolCall,
    this.diff,
    this.role = 'coder',
    this.dependsOn = const [],
    this.expectedFiles = const [],
    List<PlanAttemptRecord>? attempts,
    this.approach,
    this.error,
  }) : attempts = attempts ?? [];

  factory PlanStep.fromJson(Map<String, dynamic> json) {
    return PlanStep(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      status: statusFromString(json['status']?.toString()),
      output: json['output']?.toString(),
      logs: (json['logs'] as List?)?.map((e) => e.toString()).toList(),
      toolCall: json['tool_call'] is Map<String, dynamic>
          ? json['tool_call'] as Map<String, dynamic>
          : null,
      diff: json['diff']?.toString(),
      role: (json['role'] ?? 'coder').toString(),
      dependsOn: (json['depends_on'] as List?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      expectedFiles: (json['expected_files'] as List?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      attempts: (json['attempts'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(PlanAttemptRecord.fromJson)
              .toList() ??
          [],
      approach: json['approach']?.toString(),
      error: json['error']?.toString(),
    );
  }

  static PlanStepStatus statusFromString(String? status) {
    switch ((status ?? '').trim().toLowerCase()) {
      case 'running':
        return PlanStepStatus.running;
      case 'retrying':
        return PlanStepStatus.retrying;
      case 'done':
      case 'completed':
        return PlanStepStatus.completed;
      case 'failed':
        return PlanStepStatus.failed;
      case 'skipped':
        return PlanStepStatus.skipped;
      default:
        return PlanStepStatus.pending;
    }
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'title': title,
      'description': description,
      'status': status.wireValue,
      'output': output,
      'logs': logs,
      'tool_call': toolCall,
      'diff': diff,
      'role': role,
      'depends_on': dependsOn,
      'expected_files': expectedFiles,
      'attempts': attempts.map((a) => a.toJson()).toList(),
      'approach': approach,
      'error': error,
    };
  }
}

@HiveType(typeId: 3)
class PlanModel extends HiveObject {
  @HiveField(0)
  final String id;

  @HiveField(1)
  final String goal;

  @HiveField(2)
  final List<PlanStep> steps;

  @HiveField(3)
  final DateTime createdAt;

  @HiveField(4)
  bool isApproved;

  @HiveField(5)
  final String? chatId;

  String title;
  String? runId;
  List<String> successCriteria;
  PlanRunState runState;
  List<PlanFileEntry> files;
  List<PlanCheckResult> checks;
  String summary;
  String runInstructions;
  double elapsedS;
  int retryCount;
  int seq;
  Map<String, dynamic>? pausedInfo;

  PlanModel({
    required this.id,
    required this.goal,
    required this.steps,
    required this.createdAt,
    this.isApproved = false,
    this.chatId,
    String? title,
    this.runId,
    List<String>? successCriteria,
    this.runState = PlanRunState.draft,
    List<PlanFileEntry>? files,
    List<PlanCheckResult>? checks,
    this.summary = '',
    this.runInstructions = '',
    this.elapsedS = 0,
    this.retryCount = 0,
    this.seq = 0,
    this.pausedInfo,
  })  : title = (title != null && title.isNotEmpty) ? title : goal,
        successCriteria = successCriteria ?? [],
        files = files ?? [],
        checks = checks ?? [];

  factory PlanModel.fromJson(Map<String, dynamic> json) {
    final createdRaw = json['created_at']?.toString();
    return PlanModel(
      id: (json['id'] ?? '').toString(),
      goal: (json['goal'] ?? '').toString(),
      title: json['title']?.toString(),
      runId: json['run_id']?.toString(),
      steps: (json['steps'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(PlanStep.fromJson)
              .toList() ??
          [],
      createdAt: createdRaw != null
          ? (DateTime.tryParse(createdRaw) ?? DateTime.now())
          : DateTime.now(),
      isApproved: json['is_approved'] == true,
      chatId: json['chat_id'] as String?,
      successCriteria: (json['success_criteria'] as List?)
              ?.map((e) => e.toString())
              .toList() ??
          [],
      runState: PlanRunStateX.fromString(
        (json['run_state'] ?? json['status'])?.toString(),
      ),
      files: (json['files'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(PlanFileEntry.fromJson)
              .toList() ??
          [],
      checks: (json['checks'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(PlanCheckResult.fromJson)
              .toList() ??
          [],
      summary: (json['summary'] ?? '').toString(),
      runInstructions: (json['run_instructions'] ?? '').toString(),
      elapsedS: (json['elapsed_s'] as num?)?.toDouble() ?? 0,
      retryCount: (json['retry_count'] as num?)?.toInt() ?? 0,
      seq: (json['seq'] as num?)?.toInt() ?? 0,
      pausedInfo: json['paused_info'] is Map<String, dynamic>
          ? json['paused_info'] as Map<String, dynamic>
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'run_id': runId,
      'title': title,
      'goal': goal,
      'success_criteria': successCriteria,
      'steps': steps.map((s) => s.toJson()).toList(),
      'created_at': createdAt.toIso8601String(),
      'is_approved': isApproved,
      'chat_id': chatId,
      'run_state': runState.wireValue,
      'files': files.map((f) => f.toJson()).toList(),
      'checks': checks.map((c) => c.toJson()).toList(),
      'summary': summary,
      'run_instructions': runInstructions,
      'elapsed_s': elapsedS,
      'retry_count': retryCount,
      'seq': seq,
      'paused_info': pausedInfo,
    };
  }
}
