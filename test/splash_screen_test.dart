import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jinnling/screens/splash_screen.dart';
import 'package:jinnling/theme/app_palette.dart';
import 'package:jinnling/widgets/jinnling_mascot.dart';

Widget _wrap({required bool disableAnimations, bool dark = false}) {
  return MediaQuery(
    data: MediaQueryData(disableAnimations: disableAnimations),
    child: MaterialApp(
      theme: (dark ? ThemeData.dark() : ThemeData.light()).copyWith(
        extensions: [dark ? AppPalette.dark : AppPalette.light],
      ),
      home: const SplashScreen(),
    ),
  );
}

void main() {
  testWidgets('SplashScreen normal sequence animates mascot, ripples, blink, letters, subtitle, and floats', (tester) async {
    await tester.pumpWidget(_wrap(disableAnimations: false));

    // t = 0ms: letters and subtitle start hidden, mascot is above and tilted.
    final subtitleFinder = find.text('Your calm AI coding workspace');
    final firstLetter = find.text('J');
    final lastLetter = find.text('g');
    Opacity opacityOf(Finder f) =>
        tester.widget<Opacity>(find.ancestor(of: f, matching: find.byType(Opacity)).first);

    expect(find.bySemanticsLabel('Jinnling'), findsOneWidget);
    expect(opacityOf(firstLetter).opacity, 0.0);
    expect(opacityOf(subtitleFinder).opacity, 0.0);
    expect(tester.widget<JinnlingMascot>(find.byType(JinnlingMascot)).blinkOverride, 0.0);

    // Mid-blink window (~0.525 of 1300ms = 683ms): mascot blinks once after landing.
    await tester.pump(const Duration(milliseconds: 683));
    final blinkVal = tester.widget<JinnlingMascot>(find.byType(JinnlingMascot)).blinkOverride ?? 0.0;
    expect(blinkVal, greaterThan(0.5));
    // First letter is further along than the last letter (staggered letter-by-letter rise).
    expect(opacityOf(firstLetter).opacity, greaterThan(opacityOf(lastLetter).opacity));
    // Subtitle has not started yet (< 0.68 * 1300 = 884ms).
    expect(opacityOf(subtitleFinder).opacity, 0.0);

    // End of entrance sequence (1300ms): everything visible, blink back to open.
    await tester.pump(const Duration(milliseconds: 650));
    expect(opacityOf(firstLetter).opacity, 1.0);
    expect(opacityOf(lastLetter).opacity, 1.0);
    expect(opacityOf(subtitleFinder).opacity, 1.0);
    expect(tester.widget<JinnlingMascot>(find.byType(JinnlingMascot)).blinkOverride, 0.0);

    // While loading continues, the mascot floats gently up and down.
    double mascotY() => tester.getTopLeft(find.byType(JinnlingMascot)).dy;
    final yStart = mascotY();
    await tester.pump(const Duration(milliseconds: 700));
    final yMid = mascotY();
    expect((yMid - yStart).abs(), greaterThan(1.0));

    // AnnotatedRegion preserves light-theme status bar style.
    final region = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
      find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first,
    );
    expect(region.value.statusBarIconBrightness, Brightness.dark);
  });

  testWidgets('SplashScreen reduced motion renders final still frame with no float loop', (tester) async {
    await tester.pumpWidget(_wrap(disableAnimations: true, dark: true));
    await tester.pump();

    final subtitleFinder = find.text('Your calm AI coding workspace');
    Opacity opacityOf(Finder f) =>
        tester.widget<Opacity>(find.ancestor(of: f, matching: find.byType(Opacity)).first);

    expect(find.bySemanticsLabel('Jinnling'), findsOneWidget);
    expect(opacityOf(find.text('J')).opacity, 1.0);
    expect(opacityOf(find.text('g')).opacity, 1.0);
    expect(opacityOf(subtitleFinder).opacity, 1.0);
    expect(tester.widget<JinnlingMascot>(find.byType(JinnlingMascot)).blinkOverride, 0.0);

    final y0 = tester.getTopLeft(find.byType(JinnlingMascot)).dy;
    await tester.pump(const Duration(milliseconds: 700));
    expect(tester.getTopLeft(find.byType(JinnlingMascot)).dy, y0);
    await tester.pump(const Duration(milliseconds: 1400));
    expect(tester.getTopLeft(find.byType(JinnlingMascot)).dy, y0);

    // Dark-theme status bar icon brightness preserved.
    final region = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
      find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first,
    );
    expect(region.value.statusBarIconBrightness, Brightness.light);
  });
}
