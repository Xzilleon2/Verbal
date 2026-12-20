import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:verbal/Screens/Authentication/onbording.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Onboarding shows first slide and advances', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Onbording()));

    // Don't use pumpAndSettle: the onboarding has a looping animation
    // that never settles.
    await tester.pump(const Duration(seconds: 2));

    expect(find.text('Capture every word.'), findsOneWidget);
    expect(find.text('Next'), findsOneWidget);

    await tester.tap(find.text('Next'));
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('Read, search, replay.'), findsOneWidget);
  });
}