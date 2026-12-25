import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/enquiries/presentation/widgets/event_details_section.dart';

void main() {
  Widget wrap(Widget child) {
    return MaterialApp(home: Scaffold(body: child));
  }

  EventDetailsSection section({String? attributionLabel}) {
    return EventDetailsSection(
      eventTypeLabel: 'Haldi',
      eventDate: DateTime(2026, 12, 26),
      guestCount: 80,
      budgetRange: '50k-1L',
      priorityLabel: 'Medium',
      sourceLabel: 'Facebook',
      attributionLabel: attributionLabel,
    );
  }

  testWidgets('shows the attribution line under Source when it is present', (tester) async {
    await tester.pumpWidget(
      wrap(section(attributionLabel: 'Paid click · facebook / paid · occasions_dec26 · haldi')),
    );

    expect(find.text('Facebook'), findsOneWidget);
    expect(find.text('Paid click · facebook / paid · occasions_dec26 · haldi'), findsOneWidget);
  });

  testWidgets('hides the attribution line when the field is absent', (tester) async {
    await tester.pumpWidget(wrap(section()));

    expect(find.text('Facebook'), findsOneWidget);
    expect(find.textContaining('Paid click'), findsNothing);
  });
}
