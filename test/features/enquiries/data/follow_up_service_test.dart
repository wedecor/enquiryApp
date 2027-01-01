import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:we_decor_enquiries/core/services/audit_service.dart';
import 'package:we_decor_enquiries/core/services/firestore_service.dart';
import 'package:we_decor_enquiries/features/enquiries/data/follow_up_service.dart';

class _MockAuth extends Mock implements FirebaseAuth {}

/// History entries without FirebaseAuth.
class _FakeAudit extends AuditService {
  _FakeAudit(super.service) : super(auth: _MockAuth());

  @override
  Map<String, dynamic> buildHistoryEntry({
    required String fieldChanged,
    required dynamic oldValue,
    required dynamic newValue,
  }) => {'field_changed': fieldChanged, 'old_value': oldValue, 'new_value': newValue};
}

void main() {
  test('Done logs the contact and moves a New enquiry to In Talks', () async {
    final db = FakeFirebaseFirestore();
    final firestore = FirestoreService(firestore: db);
    final ref = db.collection('enquiries').doc('e1');
    final data = {'statusValue': 'new', 'followUpReason': 'callback', 'followUpSeq': 1};
    await ref.set(data);

    await FollowUpService(
      firestore,
      _FakeAudit(firestore),
    ).complete(enquiryId: 'e1', userId: 'u1', enquiryData: data);

    final after = (await ref.get()).data()!;
    expect(after['statusValue'], 'in_talks');
    expect(after['lastContactAt'], isNotNull);
    expect(after['followUpDueAt'], isNull);
    expect(after['followUpSeq'], 2);
    final contacts = await ref.collection('contacts').get();
    expect(contacts.docs.single.data()['type'], 'manual');
    final history = await ref.collection('history').get();
    expect(
      history.docs.map((d) => d.data()['field_changed']),
      containsAll(<String>['followUp', 'statusValue']),
    );
  });
}
