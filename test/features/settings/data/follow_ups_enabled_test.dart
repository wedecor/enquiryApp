import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/core/services/firestore_service.dart';
import 'package:we_decor_enquiries/features/settings/data/app_config_service.dart';

void main() {
  late FakeFirebaseFirestore db;
  late AppConfigService service;

  setUp(() {
    db = FakeFirebaseFirestore();
    service = AppConfigService(FirestoreService(firestore: db));
  });

  group('watchFollowUpsEnabled', () {
    test('absent → on', () async {
      await db.collection('app_config').doc('notifications').set({});
      expect(await service.watchFollowUpsEnabled().first, isTrue);
    });

    test('true → on', () async {
      await db.collection('app_config').doc('notifications').set({'followUpsEnabled': true});
      expect(await service.watchFollowUpsEnabled().first, isTrue);
    });

    test('false → off', () async {
      await db.collection('app_config').doc('notifications').set({'followUpsEnabled': false});
      expect(await service.watchFollowUpsEnabled().first, isFalse);
    });
  });
}
