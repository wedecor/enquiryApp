import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:we_decor_enquiries/features/enquiries/data/enquiry_merge_service.dart';

class MockCallable extends Mock implements HttpsCallable {}

class MockCallableResult extends Mock implements HttpsCallableResult<dynamic> {}

void main() {
  group('EnquiryMergeService', () {
    late MockCallable callable;
    late EnquiryMergeService service;

    setUp(() {
      callable = MockCallable();
      service = EnquiryMergeService(callable: callable);
    });

    test('mergeNote formats with and without date', () {
      expect(
        EnquiryMergeService.mergeNote(
          customerName: 'Priya',
          sourceCreatedAt: DateTime(2026, 11, 4),
          notes: 'Extra flowers',
        ),
        'Merged from duplicate enquiry Priya 4 Nov 2026: Extra flowers',
      );
      expect(
        EnquiryMergeService.mergeNote(
          customerName: 'Priya',
          sourceCreatedAt: null,
          notes: 'Extra flowers',
        ),
        'Merged from duplicate enquiry Priya: Extra flowers',
      );
    });

    test('markAsDuplicate calls mergeDuplicateEnquiry with sourceId and targetId', () async {
      when(
        () => callable.call<dynamic>(any<dynamic>()),
      ).thenAnswer((_) async => MockCallableResult());

      await service.markAsDuplicate(sourceId: 'src', targetId: 'tgt');

      verify(
        () => callable.call<dynamic>(<String, dynamic>{'sourceId': 'src', 'targetId': 'tgt'}),
      ).called(1);
    });

    test('markAsDuplicate rejects self-merge without calling the server', () async {
      await expectLater(
        service.markAsDuplicate(sourceId: 'e1', targetId: 'e1'),
        throwsArgumentError,
      );
      verifyNever(() => callable.call<dynamic>(any<dynamic>()));
    });

    test('markAsDuplicate surfaces the server message (e.g. confirmed-booking guard)', () async {
      when(() => callable.call<dynamic>(any<dynamic>())).thenThrow(
        FirebaseFunctionsException(
          code: 'failed-precondition',
          message: 'This is a confirmed booking. Merge the other enquiry into this one instead.',
        ),
      );

      await expectLater(
        service.markAsDuplicate(sourceId: 'src', targetId: 'tgt'),
        throwsA(
          isA<EnquiryMergeException>()
              .having(
                (e) => e.message,
                'message',
                'This is a confirmed booking. Merge the other enquiry into this one instead.',
              )
              .having((e) => e.code, 'code', 'failed-precondition'),
        ),
      );
    });

    test('markAsDuplicate falls back to the error code when the server message is empty', () async {
      when(
        () => callable.call<dynamic>(any<dynamic>()),
      ).thenThrow(FirebaseFunctionsException(code: 'permission-denied', message: ''));

      await expectLater(
        service.markAsDuplicate(sourceId: 'src', targetId: 'tgt'),
        throwsA(
          isA<EnquiryMergeException>().having(
            (e) => e.toString(),
            'toString',
            'Request failed (permission-denied)',
          ),
        ),
      );
    });
  });
}
