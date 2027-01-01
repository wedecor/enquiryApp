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

  group('ContactLogService.newToInTalksFields / statusPromotionFields', () {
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

    test('call on a New enquiry also promotes', () {
      final fields = ContactLogService.statusPromotionFields(
        const {'statusValue': 'enquired'},
        type: ContactType.call,
        uid: 'u1',
      );
      expect(fields['statusValue'], 'in_talks');
    });

    test('keeps an existing inTalksAt', () {
      final fields = ContactLogService.statusPromotionFields(
        {'statusValue': 'new', 'inTalksAt': DateTime(2026)},
        type: ContactType.whatsapp,
        uid: 'u1',
      );
      expect(fields.containsKey('inTalksAt'), isFalse);
    });

    test('Follow Up reminder WhatsApp also promotes New → In Talks', () {
      final fields = ContactLogService.statusPromotionFields(
        const {'statusValue': 'new'},
        type: ContactType.reminder,
        uid: 'u1',
      );
      expect(fields['statusValue'], 'in_talks');
    });

    test('no change for review / reengagement or non-New', () {
      expect(
        ContactLogService.statusPromotionFields(
          const {'statusValue': 'approved'},
          type: ContactType.whatsapp,
          uid: 'u1',
        ),
        isEmpty,
      );
      expect(
        ContactLogService.statusPromotionFields(
          const {'statusValue': 'new'},
          type: ContactType.reengagement,
          uid: 'u1',
        ),
        isEmpty,
      );
      expect(
        ContactLogService.statusPromotionFields(
          const {'statusValue': 'new'},
          type: ContactType.reviewRequest,
          uid: 'u1',
        ),
        isEmpty,
      );
    });

    test('promotion history keeps the real old raw status', () {
      expect(ContactLogService.promotionOldStatus(const {'statusValue': 'enquired'}), 'enquired');
      expect(ContactLogService.promotionOldStatus(const {'statusValue': 'New'}), 'New');
      expect(ContactLogService.promotionOldStatus(const {'statusValue': 'new'}), 'new');
    });

    test('newToInTalksFields matches promotion payload', () {
      const data = {'statusValue': 'enquired'};
      expect(
        ContactLogService.newToInTalksFields(data, 'u1'),
        ContactLogService.statusPromotionFields(data, type: ContactType.call, uid: 'u1'),
      );
    });
  });

  group('ContactLogService.shouldAutoAssign / autoAssignFields', () {
    test('claims unassigned open enquiries on call, WhatsApp, or Follow Up reminder', () {
      expect(
        ContactLogService.shouldAutoAssign(const {'statusValue': 'new'}, type: ContactType.call),
        isTrue,
      );
      expect(
        ContactLogService.shouldAutoAssign(const {
          'statusValue': 'in_talks',
        }, type: ContactType.whatsapp),
        isTrue,
      );
      expect(
        ContactLogService.shouldAutoAssign(const {
          'statusValue': 'new',
        }, type: ContactType.reminder),
        isTrue,
      );
      expect(
        ContactLogService.shouldAutoAssign(const {
          'statusValue': 'approved',
        }, type: ContactType.call),
        isTrue,
      );
      expect(
        ContactLogService.shouldAutoAssign(const {
          'statusValue': 'new',
          'assignedTo': 'other',
        }, type: ContactType.call),
        isFalse,
      );
      expect(
        ContactLogService.shouldAutoAssign(const {
          'statusValue': 'completed',
        }, type: ContactType.call),
        isFalse,
      );
      expect(
        ContactLogService.shouldAutoAssign(const {
          'statusValue': 'new',
        }, type: ContactType.reviewRequest),
        isFalse,
      );
      expect(
        ContactLogService.shouldAutoAssign(const {
          'statusValue': 'new',
        }, type: ContactType.reengagement),
        isFalse,
      );
      expect(
        ContactLogService.shouldAutoAssign(const {'statusValue': 'new'}, type: ContactType.manual),
        isTrue,
      );
      expect(
        ContactLogService.statusPromotionFields(
          const {'statusValue': 'new'},
          type: ContactType.manual,
          uid: 'u1',
        ).containsKey('statusValue'),
        isTrue,
      );
    });

    test('autoAssignFields sets assignee + updatedBy for self-notify skip', () {
      final fields = ContactLogService.autoAssignFields(uid: 'admin1', assigneeName: 'Ada');
      expect(fields['assignedTo'], 'admin1');
      expect(fields[EnquiryFields.assigneeName], 'Ada');
      expect(fields['updatedBy'], 'admin1');
      expect(fields.containsKey('updatedAt'), isTrue);
    });
  });

  group('unanswered call', () {
    test('does not count as contact and does not promote, but claims the lead', () {
      final fields = ContactLogService.contactUpdateFields(const {}, type: ContactType.noAnswer);
      expect(fields.keys, ['updatedAt']);
      expect(
        ContactLogService.statusPromotionFields(
          const {'statusValue': 'new'},
          type: ContactType.noAnswer,
          uid: 'u1',
        ),
        isEmpty,
      );
      expect(
        ContactLogService.shouldAutoAssign(const {
          'statusValue': 'new',
        }, type: ContactType.noAnswer),
        isTrue,
      );
    });

    test('speaking to them closes only the callback an unanswered call had set', () {
      final auto = {'followUpDueAt': 'set', 'followUpNote': kNoAnswerCallbackNote};
      Map<String, Object?> cleared(Map<String, dynamic> data, ContactType type) =>
          ContactLogService.clearNoAnswerCallbackFields(data, type: type, uid: 'u1');
      expect(cleared(auto, ContactType.call).containsKey('followUpDueAt'), isTrue);
      expect(cleared(auto, ContactType.call)['followUpDueAt'], isNull);
      expect(cleared(auto, ContactType.whatsapp), isEmpty);
      expect(
        cleared({'followUpDueAt': 'set', 'followUpNote': 'After Eid'}, ContactType.call),
        isEmpty,
      );
    });
  });
}
