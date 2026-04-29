import 'package:flutter_test/flutter_test.dart';

import 'package:booking_agent/main.dart';

void main() {
  testWidgets('App boots and shows AppBar title', (tester) async {
    await tester.pumpWidget(const BookingAgentApp());
    expect(find.text('Booking Agent PoC'), findsOneWidget);
  });
}
