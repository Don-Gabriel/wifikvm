import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:wifikvm/main.dart';

void main() {
  testWidgets('shows connection controls', (WidgetTester tester) async {
    await tester.pumpWidget(
      const MyApp(enableDiscovery: false, forceMobileHome: true),
    );
    await tester.pump();

    expect(find.text('WiFi KVM'), findsOneWidget);
    expect(find.text('Desktop IP'), findsOneWidget);
    expect(find.text('Port'), findsOneWidget);
    expect(find.byIcon(Icons.link), findsOneWidget);
  });
}
