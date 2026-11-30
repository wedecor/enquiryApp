import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/core/constants/firestore_schema.dart';
import 'package:we_decor_enquiries/core/services/contact_log_service.dart';

void main() {
  group('ContactLogService.contactUpdateFields', () {
    test('first contact stamps firstContactAt and bumps count', () {
      final fields = ContactLogService.contactUpdateFields(const {}, type: ContactType.whatsapp);
      expect(fields.containsKey('firstContactAt'), isTrue);
      expect(fields['firstContactEstimated'], isFalse);
      expect(fields.containsKey('lastContactAt'), isTrue);
      expect(fields.containsKey('contactCount'), isTrue);
      expect(fields.containsKey(EnquiryFields.reviewAskedAt), isFalse);
      expect(fields.containsKey(EnquiryFields.lastReviewRequestedAt), isFalse);
    });

    test('review request sets asked once and always refreshes lastReviewRequestedAt', () {
      final first = ContactLogService.contactUpdateFields(
        const {},
        type: ContactType.reviewRequest,
      );
      expect(first.containsKey(EnquiryFields.reviewAskedAt), isTrue);
      expect(first.containsKey(EnquiryFields.lastReviewRequestedAt), isTrue);

      final again = ContactLogService.contactUpdateFields({
        'reviewAskedAt': DateTime(2026, 1, 1),
        'firstContactAt': DateTime(2026, 1, 1),
      }, type: ContactType.reviewRequest);
      expect(again.containsKey(EnquiryFields.reviewAskedAt), isFalse);
      expect(again.containsKey(EnquiryFields.lastReviewRequestedAt), isTrue);
      expect(again.containsKey('firstContactAt'), isFalse);
    });
  });

  group('ContactLogService.statusPromotionFields', () {
    test('WhatsApp on a New enquiry moves it to In Talks', () {
      final fields = ContactLogService.statusPromotionFields(
        const {'statusValue': 'new'},
        type: ContactType.whatsapp,
        uid: 'u1',
      );
      expect(fields['statusValue'], 'in_talks');
      expect(fields['statusUpdatedBy'], 'u1');
      expect(fields.containsKey('inTalksAt'), isTrue);
    });

    test('keeps an existing inTalksAt', () {
      final fields = ContactLogService.statusPromotionFields(
        {'statusValue': 'new', 'inTalksAt': DateTime(2026)},
        type: ContactType.whatsapp,
        uid: 'u1',
      );
      expect(fields.containsKey('inTalksAt'), isFalse);
    });

    test('no change for calls or other statuses', () {
      expect(
        ContactLogService.statusPromotionFields(
          const {'statusValue': 'new'},
          type: ContactType.call,
          uid: 'u1',
        ),
        isEmpty,
      );
      expect(
        ContactLogService.statusPromotionFields(
          const {'statusValue': 'approved'},
          type: ContactType.whatsapp,
          uid: 'u1',
        ),
        isEmpty,
      );
    });
  });
}
