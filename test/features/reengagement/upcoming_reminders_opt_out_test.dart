import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/reengagement/data/reengagement_repository.dart';
import 'package:we_decor_enquiries/features/reengagement/domain/occasion_reminder.dart';

void main() {
  late FakeFirebaseFirestore db;
  late ReengagementRepository repo;

  setUp(() {
    db = FakeFirebaseFirestore();
    repo = ReengagementRepository(db);
  });

  test('fetchOptedOutPhonesFor returns only noReminders phones', () async {
    await db.collection('customer_prefs').doc('111').set({'noReminders': true});
    await db.collection('customer_prefs').doc('222').set({'noReminders': false});
    final opted = await repo.fetchOptedOutPhonesFor(['111', '222', '333']);
    expect(opted, {'111'});
  });

  test('pending list can be filtered by opted-out phones', () async {
    await db.collection('customer_prefs').doc('9000000001').set({'noReminders': true});
    final from = DateTime.utc(2026, 11, 7);
    final to = from.add(const Duration(days: 8));
    await db.collection('reminders').doc('a').set({
      'status': OccasionReminder.statusPending,
      'phoneNormalized': '9000000001',
      'enquiryId': 'e1',
      'customerName': 'Opted',
      'occasionKind': 'birthday',
      'occasionDate': from.add(const Duration(days: 2)),
      'nth': 1,
      'eventTypeLabel': 'Birthday',
    });
    await db.collection('reminders').doc('b').set({
      'status': OccasionReminder.statusPending,
      'phoneNormalized': '9000000002',
      'enquiryId': 'e2',
      'customerName': 'Keep',
      'occasionKind': 'birthday',
      'occasionDate': from.add(const Duration(days: 3)),
      'nth': 1,
      'eventTypeLabel': 'Birthday',
    });

    final list = await repo.watchPending(isAdmin: true, uid: 'admin', from: from, to: to).first;
    final optedOut = await repo.fetchOptedOutPhonesFor(list.map((r) => r.phoneNormalized));
    final filtered = list.where((r) => !optedOut.contains(r.phoneNormalized)).toList();
    expect(filtered.map((r) => r.id), ['b']);
  });
}
