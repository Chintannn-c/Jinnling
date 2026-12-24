import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:jinnling/widgets/diff_approval_modal.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  testWidgets('DiffApprovalModal renders diff and fires approve/reject callbacks', (tester) async {
    var approved = false;
    var rejected = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              DiffApprovalModal(
                approval: const {
                  'request_id': 'apr_test_1',
                  'agent': 'coder',
                  'risk_level': 'low',
                  'description': 'Apply proposed changes to main.py',
                  'affected_files': ['main.py'],
                  'metadata': {
                    'diff': '@@ -1,1 +1,1 @@\n-old_val = 1\n+new_val = 2',
                  },
                },
                isDark: false,
                onApprove: () => approved = true,
                onReject: () => rejected = true,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Approve proposed change'), findsOneWidget);
    expect(find.text('main.py'), findsOneWidget);
    expect(find.text('LOW'), findsOneWidget);

    await tester.tap(find.text('Reject'));
    expect(rejected, isTrue);

    await tester.tap(find.text('Accept changes'));
    expect(approved, isTrue);
  });
}
