import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/reengagement/data/reengagement_repository.dart';
import 'package:we_decor_enquiries/features/reengagement/domain/occasion_kind.dart';
import 'package:we_decor_enquiries/features/reengagement/domain/past_customer_occasion.dart';

void main() {
  late FakeFirebaseFirestore db;
  late ReengagementRepository repo;

  PastCustomerRow row({required int daysUntil}) => PastCustomerRow(
    source: PastCustomerOccasion(
      enquiryId: 'e1',
      phoneNormalized: '9876543210',
      customerName: 'Priya',
      customerPhone: '98765 43210',
      kind: OccasionKind.values.first,
      monthDay: '12-10',
      occasionDate: DateTime.utc(2025, 12, 10),
      eventTypeLabel: 'Wedding',
      assignedTo: 'staff1',
    ),
    nextDate: DateTime.utc(2026, 12, 10),
    nth: 1,
    daysUntil: daysUntil,
  );

  setUp(() {
    db = FakeFirebaseFirestore();
    repo = ReengagementRepository(db, prefSetter: (_, _) async {});
  });

  test('a wish sent before the daily job queued it is stored as already sent', () async {
    final r = row(daysUntil: 12);
    expect(await repo.recordWishSent(r, 'staff1'), isTrue);
    final data = (await db.collection('reminders').doc(r.reminderDocId).get()).data()!;
    expect(data['status'], 'sent');
    expect(data['sentBy'], 'staff1');
    expect(data['enquiryId'], 'e1');
    expect(data['phoneNormalized'], '9876543210');
  });

  test('a queued reminder is marked sent, and only once', () async {
    final r = row(daysUntil: 5);
    await db.collection('reminders').doc(r.reminderDocId).set({'status': 'pending'});
    expect(await repo.recordWishSent(r, 'staff1'), isTrue);
    expect(await repo.recordWishSent(r, 'staff1'), isFalse);
  });

  test('a message months before the occasion does not use up the wish', () async {
    final r = row(daysUntil: 120);
    expect(await repo.recordWishSent(r, 'staff1'), isFalse);
    expect((await db.collection('reminders').doc(r.reminderDocId).get()).exists, isFalse);
  });
}
