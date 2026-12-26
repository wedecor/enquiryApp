import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/enquiries/presentation/widgets/follow_up_section.dart';

void main() {
  final eventSoon = Timestamp.fromDate(DateTime.now().add(const Duration(days: 12)));

  Future<void> pumpSection(WidgetTester tester, Map<String, dynamic> data) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: FollowUpSection(enquiryId: 'e1', enquiryData: data, canAct: true),
          ),
        ),
      ),
    );
  }

  test('button is hidden for approved and closed enquiries', () {
    expect(FollowUpSection.shouldShow({'statusValue': 'approved'}), isFalse);
    expect(FollowUpSection.shouldShow({'statusValue': 'closed_lost'}), isFalse);
    expect(FollowUpSection.shouldShow({'statusValue': 'completed'}), isFalse);
    expect(FollowUpSection.shouldShow({'statusValue': 'in_talks'}), isTrue);
  });

  testWidgets('a leftover auto date shows as no callback', (tester) async {
    await pumpSection(tester, {
      'statusValue': 'in_talks',
      'eventDate': eventSoon,
      'followUpDueAt': Timestamp.fromDate(DateTime.now().subtract(const Duration(days: 1))),
      'followUpReason': 'auto',
    });

    expect(find.text('Call back on…'), findsOneWidget);
    expect(find.text('Done'), findsNothing);
    expect(find.text('Change date'), findsNothing);
  });

  testWidgets('contacted after the callback date shows Call back on…', (tester) async {
    final due = DateTime.now().subtract(const Duration(days: 1));
    await pumpSection(tester, {
      'statusValue': 'in_talks',
      'eventDate': eventSoon,
      'followUpDueAt': Timestamp.fromDate(due),
      'followUpReason': 'callback',
      'lastContactAt': Timestamp.fromDate(DateTime.now()),
    });

    expect(find.text('Call back on…'), findsOneWidget);
    expect(find.text('Done'), findsNothing);
    expect(find.text('Change date'), findsNothing);
  });

  testWidgets('an event today with an open callback shows Done but not Change date', (
    tester,
  ) async {
    await pumpSection(tester, {
      'statusValue': 'in_talks',
      'eventDate': Timestamp.fromDate(DateTime.now()),
      'followUpDueAt': Timestamp.fromDate(DateTime.now().subtract(const Duration(hours: 1))),
      'followUpReason': 'callback',
    });

    expect(find.text('Done'), findsOneWidget);
    expect(find.text('Change date'), findsNothing);
    expect(find.text('Call back on…'), findsNothing);
  });
}
