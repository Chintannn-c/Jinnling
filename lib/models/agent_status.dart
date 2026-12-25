/// Jinnling Agent status, model options, subscription plans, and 5-hour token window models.
library;

class AgentModelOption {
  final String id;
  final String provider;
  final String model;
  final String displayName;
  final String tier;
  final double weight;
  final String requiredPlan;
  final bool available;
  final bool locked;

  const AgentModelOption({
    required this.id,
    required this.provider,
    required this.model,
    this.displayName = '',
    this.tier = 'free',
    this.weight = 1.0,
    this.requiredPlan = 'free',
    required this.available,
    this.locked = false,
  });

  String get readableName => displayName.isNotEmpty ? displayName : model;

  factory AgentModelOption.fromJson(Map<String, dynamic> json) {
    final rawModel = (json['model'] ?? '').toString();
    return AgentModelOption(
      id: (json['id'] ?? rawModel).toString(),
      provider: (json['provider'] ?? '').toString(),
      model: rawModel,
      displayName: (json['display_name'] ?? rawModel).toString(),
      tier: (json['tier'] ?? 'free').toString(),
      weight: (json['weight'] as num?)?.toDouble() ?? 1.0,
      requiredPlan: (json['required_plan'] ?? 'free').toString(),
      available: json['available'] == true,
      locked: json['locked'] == true,
    );
  }
}

class PlanInfo {
  final String id;
  final String name;
  final int monthlyPriceInr;
  final int annualPriceInr;
  final int limitMultiplier;
  final int monthlyWeightedLimit;
  final String limitLabel;
  final String modelsLabel;
  final List<String> allowedModelTiers;
  final List<String> models;
  final int tokenLimit;

  const PlanInfo({
    required this.id,
    required this.name,
    required this.monthlyPriceInr,
    required this.annualPriceInr,
    required this.limitMultiplier,
    this.monthlyWeightedLimit = 0,
    required this.limitLabel,
    required this.modelsLabel,
    required this.allowedModelTiers,
    this.models = const [],
    required this.tokenLimit,
  });

  factory PlanInfo.fromJson(Map<String, dynamic> json) => PlanInfo(
        id: (json['id'] ?? 'free').toString(),
        name: (json['name'] ?? 'Free').toString(),
        monthlyPriceInr: (json['monthly_price_inr'] as num?)?.toInt() ?? 0,
        annualPriceInr: (json['annual_price_inr'] as num?)?.toInt() ?? 0,
        limitMultiplier: (json['limit_multiplier'] as num?)?.toInt() ?? 1,
        monthlyWeightedLimit:
            (json['monthly_weighted_limit'] as num?)?.toInt() ?? 0,
        limitLabel: (json['limit_label'] ?? 'Same as free').toString(),
        modelsLabel: (json['models_label'] ?? '').toString(),
        allowedModelTiers: (json['allowed_model_tiers'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            const ['free'],
        models: (json['models'] as List?)?.map((e) => e.toString()).toList() ??
            const [],
        tokenLimit: (json['token_limit'] as num?)?.toInt() ?? 0,
      );
}

class PlansCatalog {
  final String currency;
  final int baseTokenLimit;
  final double windowHours;
  final List<PlanInfo> plans;
  final Map<String, String> modelTiers;
  final Map<String, double> modelWeights;
  final Map<String, String> modelDisplayNames;

  const PlansCatalog({
    this.currency = 'INR',
    this.baseTokenLimit = 100000,
    this.windowHours = 5.0,
    this.plans = const [],
    this.modelTiers = const {},
    this.modelWeights = const {},
    this.modelDisplayNames = const {},
  });

  factory PlansCatalog.fromJson(Map<String, dynamic> json) {
    final rawPlans = json['plans'];
    final parsed = <PlanInfo>[];
    if (rawPlans is List) {
      for (final p in rawPlans) {
        if (p is Map) {
          parsed.add(PlanInfo.fromJson(Map<String, dynamic>.from(p)));
        }
      }
    }
    final rawTiers = json['model_tiers'];
    final tiers = <String, String>{};
    if (rawTiers is Map) {
      rawTiers.forEach((k, v) => tiers[k.toString()] = v.toString());
    }
    final rawWeights = json['model_weights'];
    final weights = <String, double>{};
    if (rawWeights is Map) {
      rawWeights.forEach((k, v) {
        if (v is num) weights[k.toString()] = v.toDouble();
      });
    }
    final rawNames = json['model_display_names'];
    final names = <String, String>{};
    if (rawNames is Map) {
      rawNames.forEach((k, v) => names[k.toString()] = v.toString());
    }
    return PlansCatalog(
      currency: (json['currency'] ?? 'INR').toString(),
      baseTokenLimit: (json['base_token_limit'] as num?)?.toInt() ?? 100000,
      windowHours: (json['window_hours'] as num?)?.toDouble() ?? 5.0,
      plans: parsed,
      modelTiers: tiers,
      modelWeights: weights,
      modelDisplayNames: names,
    );
  }
}

class UserSubscription {
  final String plan;
  final String planName;
  final String? billingPeriod;
  final DateTime? startedAt;
  final DateTime? expiresAt;
  final String status;
  final int limitMultiplier;
  final int tokenLimit;

  const UserSubscription({
    this.plan = 'free',
    this.planName = 'Free',
    this.billingPeriod,
    this.startedAt,
    this.expiresAt,
    this.status = 'free',
    this.limitMultiplier = 1,
    this.tokenLimit = 100000,
  });

  factory UserSubscription.fromJson(Map<String, dynamic> json) =>
      UserSubscription(
        plan: (json['plan'] ?? 'free').toString(),
        planName: (json['plan_name'] ?? 'Free').toString(),
        billingPeriod: json['billing_period']?.toString(),
        startedAt: _parseIsoUtc(json['started_at']),
        expiresAt: _parseIsoUtc(json['expires_at']),
        status: (json['status'] ?? 'free').toString(),
        limitMultiplier: (json['limit_multiplier'] as num?)?.toInt() ?? 1,
        tokenLimit: (json['token_limit'] as num?)?.toInt() ?? 100000,
      );
}

class AgentWindowLimit {
  final int tokensUsed;
  final int tokensLimit;
  final int tokensRemaining;
  final double tokensRatio;
  final int tokensPercent;
  final int monthlyTokensUsed;
  final int? monthlyTokensLimit;
  final bool monthlyLimitReached;
  final bool limitReached;
  final DateTime? resetAt;
  final bool deepAvailable;

  const AgentWindowLimit({
    required this.tokensUsed,
    required this.tokensLimit,
    required this.tokensRemaining,
    required this.tokensRatio,
    required this.tokensPercent,
    this.monthlyTokensUsed = 0,
    this.monthlyTokensLimit,
    this.monthlyLimitReached = false,
    required this.limitReached,
    this.resetAt,
    required this.deepAvailable,
  });

  factory AgentWindowLimit.fromJson(Map<String, dynamic> json) {
    final used = (json['tokens_used'] as num?)?.toInt() ?? 0;
    final limit = (json['tokens_limit'] as num?)?.toInt() ?? 0;
    return AgentWindowLimit(
      tokensUsed: used,
      tokensLimit: limit,
      tokensRemaining: (json['tokens_remaining'] as num?)?.toInt() ??
          (limit - used).clamp(0, limit),
      tokensRatio: (json['tokens_ratio'] as num?)?.toDouble() ?? 0.0,
      tokensPercent: (json['tokens_percent'] as num?)?.toInt() ?? 0,
      monthlyTokensUsed: (json['monthly_tokens_used'] as num?)?.toInt() ?? 0,
      monthlyTokensLimit: (json['monthly_tokens_limit'] as num?)?.toInt(),
      monthlyLimitReached: json['monthly_limit_reached'] == true,
      limitReached: json['limit_reached'] == true,
      resetAt: _parseIsoUtc(json['reset_at']),
      deepAvailable: json['deep_available'] != false,
    );
  }
}

class AgentStatus {
  final String status;
  final String plan;
  final UserSubscription? subscription;
  final DateTime? nextRefreshAt;
  final DateTime? serverTime;
  final List<AgentModelOption> modelOptions;
  final bool deepAvailable;
  final AgentWindowLimit? windowLimit;

  const AgentStatus({
    required this.status,
    this.plan = 'free',
    this.subscription,
    this.nextRefreshAt,
    this.serverTime,
    this.modelOptions = const [],
    this.deepAvailable = true,
    this.windowLimit,
  });

  factory AgentStatus.fromJson(Map<String, dynamic> json) {
    final rawOptions = json['model_options'];
    final parsedOptions = <AgentModelOption>[];
    if (rawOptions is List) {
      for (final item in rawOptions) {
        if (item is Map) {
          parsedOptions.add(
            AgentModelOption.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    final rawWindow = json['window_limit'];
    final window = rawWindow is Map
        ? AgentWindowLimit.fromJson(Map<String, dynamic>.from(rawWindow))
        : null;
    final rawSub = json['subscription'];
    final sub = rawSub is Map
        ? UserSubscription.fromJson(Map<String, dynamic>.from(rawSub))
        : null;
    return AgentStatus(
      status: (json['status'] ?? 'available').toString(),
      plan: (json['plan'] ?? sub?.plan ?? 'free').toString(),
      subscription: sub,
      nextRefreshAt: _parseIsoUtc(json['next_refresh_at']),
      serverTime: _parseIsoUtc(json['server_time']),
      modelOptions: parsedOptions,
      deepAvailable: json['deep_available'] != false &&
          (window?.deepAvailable ?? true),
      windowLimit: window,
    );
  }

  bool get isLimitReached =>
      status == 'limit_reached' || (windowLimit?.limitReached ?? false);
}

DateTime? _parseIsoUtc(dynamic raw) {
  if (raw == null) return null;
  final s = raw.toString().trim();
  return s.isEmpty ? null : DateTime.tryParse(s)?.toUtc();
}

/// Formats a remaining duration concisely for 1-second live countdowns.
String formatAgentCountdown(Duration remaining) {
  if (remaining.isNegative || remaining.inSeconds <= 0) return '0s';
  final totalSeconds = remaining.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  if (hours > 0) {
    return '${hours}h ${minutes.toString().padLeft(2, '0')}m ${seconds.toString().padLeft(2, '0')}s';
  }
  if (minutes > 0) {
    return '${minutes}m ${seconds.toString().padLeft(2, '0')}s';
  }
  return '${seconds}s';
}
