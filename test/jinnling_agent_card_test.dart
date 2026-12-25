import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:jinnling/models/agent_status.dart';
import 'package:jinnling/providers/agent_status_provider.dart';
import 'package:jinnling/theme/app_palette.dart';
import 'package:jinnling/widgets/settings/jinnling_agent_card.dart';

Map<String, dynamic> _sampleStatus({
  bool exhausted = false,
  bool deepAvailable = true,
  bool started = true,
  String plan = 'free',
  String subStatus = 'free',
  bool includeLockedEntry = false,
}) {
  final now = DateTime.now().toUtc();
  final resetIso =
      started ? now.add(const Duration(hours: 4, minutes: 58)).toIso8601String() : null;
  final used = exhausted ? 100000 : (started ? 25000 : 0);
  return {
    'name': 'Jinnling Agent',
    'plan': plan,
    'subscription': {'plan': plan, 'plan_name': plan, 'status': subStatus},
    'status': exhausted ? 'limit_reached' : 'available',
    'status_label': exhausted ? 'Limit reached' : 'Available',
    'server_time': now.toIso8601String(),
    'models': ['gemini-2.5-flash', 'qwen/qwen3.8-27b'],
    'model_options': [
      {
        'id': 'gemini-2.5-flash',
        'provider': 'gemini',
        'model': 'gemini-2.5-flash',
        'display_name': 'Gemini 2.5 Flash',
        'available': true,
        'locked': false,
      },
      {
        'id': 'qwen/qwen3.8-27b',
        'provider': 'groq',
        'model': 'qwen/qwen3.8-27b',
        'display_name': 'Qwen 3.8 27B',
        'available': true,
        'locked': false,
      },
      if (includeLockedEntry)
        {
          'id': 'openai/gpt-6.3-astra',
          'provider': 'openrouter',
          'model': 'openai/gpt-6.3-astra',
          'display_name': 'ChatGPT 6.3 Astra',
          'available': true,
          'locked': true,
          'required_plan': 'ultra',
        },
    ],
    'window_limit': {
      'tokens_used': used,
      'tokens_limit': 100000,
      'tokens_remaining': 100000 - used,
      'tokens_ratio': used / 100000,
      'tokens_percent': exhausted ? 100 : (started ? 25 : 0),
      'limit_reached': exhausted,
      'window_hours': 5.0,
      'reset_at': resetIso,
      'retry_after_seconds': started ? 17880 : null,
      'deep_available': deepAvailable,
      'deep_min_tokens': 8000,
    },
  };
}

Widget _wrapCard(AgentStatusProvider provider) => ChangeNotifierProvider.value(
      value: provider,
      child: MaterialApp(
        theme: ThemeData.dark().copyWith(extensions: [AppPalette.dark]),
        home: const Scaffold(
          body: Padding(
            padding: EdgeInsets.all(16),
            child: SingleChildScrollView(child: JinnlingAgentCard()),
          ),
        ),
      ),
    );

void main() {
  test('formatAgentCountdown formats durations cleanly', () {
    expect(formatAgentCountdown(const Duration(seconds: 9)), '9s');
    expect(formatAgentCountdown(const Duration(minutes: 2, seconds: 5)), '2m 05s');
    expect(formatAgentCountdown(Duration.zero), '0s');
  });

  testWidgets('shows readable allowed models only and hides locked models',
      (tester) async {
    final client = MockClient(
      (_) async => http.Response(jsonEncode(_sampleStatus(includeLockedEntry: true)), 200),
    );
    final provider = AgentStatusProvider(client: client)..setToken('jwt');

    await tester.pumpWidget(_wrapCard(provider));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Jinnling Agent'), findsOneWidget);
    expect(find.text('25% used'), findsOneWidget);
    expect(find.textContaining('Resets '), findsOneWidget);
    expect(find.text('Gemini 2.5 Flash'), findsOneWidget);
    expect(find.text('Qwen 3.8 27B'), findsOneWidget);

    // Locked models, lock icons, Paid badges, Deep, Requests, and Tokens are hidden
    expect(find.text('ChatGPT 6.3 Astra'), findsNothing);
    expect(find.text('Ultra'), findsNothing);
    expect(find.byIcon(Icons.lock_outline_rounded), findsNothing);
    expect(find.text('Deep'), findsNothing);
    expect(find.text('Requests'), findsNothing);
    expect(find.text('Tokens'), findsNothing);

    // Switching models updates selection
    await tester.tap(find.text('Qwen 3.8 27B'));
    await tester.pump();
    expect(provider.selectedModelId, 'qwen/qwen3.8-27b');

    // Collapse/expand works
    await tester.tap(find.text('Jinnling Agent'));
    await tester.pump();
    expect(find.text('Qwen 3.8 27B'), findsNothing);
    await tester.tap(find.text('Jinnling Agent'));
    await tester.pump();
    expect(find.text('Qwen 3.8 27B'), findsOneWidget);
  });

  testWidgets('switches to free model and shows notice when plan expires',
      (tester) async {
    var call = 0;
    final client = MockClient((_) async {
      call++;
      if (call == 1) {
        return http.Response(
          jsonEncode(_sampleStatus(plan: 'ultra', subStatus: 'active')..['model_options'] = [
            {
              'id': 'gemini-2.5-flash',
              'provider': 'gemini',
              'model': 'gemini-2.5-flash',
              'display_name': 'Gemini 2.5 Flash',
              'available': true,
              'locked': false,
            },
            {
              'id': 'openai/gpt-6.3-astra',
              'provider': 'openrouter',
              'model': 'openai/gpt-6.3-astra',
              'display_name': 'ChatGPT 6.3 Astra',
              'available': true,
              'locked': false,
            },
          ]),
          200,
        );
      }
      return http.Response(
        jsonEncode(_sampleStatus(plan: 'free', subStatus: 'expired')),
        200,
      );
    });
    final provider = AgentStatusProvider(client: client)..setToken('jwt');
    await tester.pumpWidget(_wrapCard(provider));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    provider.selectModel('openai/gpt-6.3-astra');
    expect(provider.selectedModelId, 'openai/gpt-6.3-astra');

    await provider.fetchStatus();
    await tester.pump();
    await tester.pump();

    expect(provider.selectedModelId, 'gemini-2.5-flash');
    expect(find.text('ChatGPT 6.3 Astra'), findsNothing);
    expect(find.textContaining('Your plan expired. Switched from ChatGPT 6.3 Astra to Gemini 2.5 Flash.'), findsOneWidget);
  });

  testWidgets('shows Limit reached when exhausted', (tester) async {
    final exhaustedClient = MockClient(
      (_) async => http.Response(jsonEncode(_sampleStatus(exhausted: true)), 200),
    );
    final p2 = AgentStatusProvider(client: exhaustedClient)..setToken('jwt');
    await p2.fetchStatus();
    await tester.pumpWidget(_wrapCard(p2));
    await tester.pump();
    expect(find.text('Limit reached'), findsWidgets);
  });
}
