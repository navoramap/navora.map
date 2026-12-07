import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navora_map/views/onboarding/onboarding_page.dart';

void main() {
  testWidgets('skip completes onboarding', (tester) async {
    var completed = false;

    await tester.pumpWidget(
      MaterialApp(
        home: OnboardingPage(
          onComplete: () async {
            completed = true;
          },
        ),
      ),
    );

    await tester.tap(find.text('Atla'));
    await tester.pump();

    expect(completed, isTrue);
  });

  testWidgets('next advances through feature previews', (tester) async {
    var completed = false;

    await tester.pumpWidget(
      MaterialApp(
        home: OnboardingPage(
          onComplete: () async {
            completed = true;
          },
        ),
      ),
    );

    for (var index = 0; index < 3; index++) {
      await tester.tap(find.text('Devam et'));
      await tester.pumpAndSettle();
    }

    expect(find.text('Paylaş ve haberdar ol'), findsOneWidget);
    await tester.tap(find.text('Navora’ya başla'));
    await tester.pump();

    expect(completed, isTrue);
  });
}
