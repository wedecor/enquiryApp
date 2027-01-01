import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:we_decor_enquiries/core/constants/firestore_schema.dart';
import 'package:we_decor_enquiries/core/services/audit_service.dart';
import 'package:we_decor_enquiries/core/services/enquiry_financials.dart';
import 'package:we_decor_enquiries/features/enquiries/data/quotations_repository.dart';
import 'package:we_decor_enquiries/features/enquiries/domain/quotation.dart';

class MockAuditService extends Mock implements AuditService {}

void main() {
  late FakeFirebaseFirestore fakeDb;
  late MockAuditService mockAudit;
  late QuotationsRepository repo;

  setUp(() {
    fakeDb = FakeFirebaseFirestore();
    mockAudit = MockAuditService();
    when(() => mockAudit.newHistoryRef(any())).thenAnswer(
      (inv) => fakeDb
          .collection(FirestoreCollections.enquiries)
          .doc(inv.positionalArguments.first as String)
          .collection('history')
          .doc(),
    );
    when(
      () => mockAudit.buildHistoryEntry(
        fieldChanged: any<String>(named: 'fieldChanged'),
        oldValue: any<Object?>(named: 'oldValue'),
        newValue: any<Object?>(named: 'newValue'),
      ),
    ).thenAnswer(
      (inv) => {
        'field_changed': inv.namedArguments[#fieldChanged],
        'old_value': inv.namedArguments[#oldValue],
        'new_value': inv.namedArguments[#newValue],
      },
    );
    repo = QuotationsRepository(fakeDb, mockAudit);
  });

  group('QuotationsRepository', () {
    test(
      'createDraft creates draft quote, writes history without amount, and getQuotation reads it',
      () async {
        final id = await repo.createDraft(
          enquiryId: 'enq-1',
          actorUid: 'admin-1',
          items: const [
            QuotationLineItem(
              description: 'Stage Decor',
              quantity: 1,
              unitPrice: 50000,
              gstPercent: 18,
            ),
          ],
          reference: 'Q-2026-001',
          notes: 'Includes setup',
        );

        final quote = await repo.getQuotation('enq-1', id);
        expect(quote, isNotNull);
        expect(quote!.status, Quotation.statusDraft);
        expect(quote.reference, 'Q-2026-001');
        expect(quote.items, hasLength(1));

        expect(await repo.getQuotation('enq-1', 'missing'), isNull);

        final historySnap = await fakeDb
            .collection(FirestoreCollections.enquiries)
            .doc('enq-1')
            .collection('history')
            .get();
        expect(historySnap.docs, hasLength(1));
        expect(historySnap.docs.first.data()['new_value'], 'draft Q-2026-001');
      },
    );

    test('updateDraft updates draft and rejects non-draft status', () async {
      final id = await repo.createDraft(
        enquiryId: 'enq-1',
        actorUid: 'admin-1',
        items: const [QuotationLineItem(description: 'Lights', unitPrice: 10000)],
      );

      await repo.updateDraft(
        enquiryId: 'enq-1',
        quoteId: id,
        actorUid: 'admin-1',
        items: const [QuotationLineItem(description: 'Lights + Sound', unitPrice: 15000)],
        status: Quotation.statusDraft,
      );

      final updated = await repo.getQuotation('enq-1', id);
      expect(updated!.items.first.description, 'Lights + Sound');

      await expectLater(
        repo.updateDraft(
          enquiryId: 'enq-1',
          quoteId: id,
          actorUid: 'admin-1',
          items: const [],
          status: Quotation.statusSent,
        ),
        throwsStateError,
      );
    });

    test('markSent computes totals, updates financial summary, and writes history', () async {
      final id = await repo.createDraft(
        enquiryId: 'enq-1',
        actorUid: 'admin-1',
        items: const [
          QuotationLineItem(description: 'Floral', quantity: 2, unitPrice: 10000, gstPercent: 18),
        ],
        reference: 'Q-100',
      );

      await repo.markSent(enquiryId: 'enq-1', quoteId: id, actorUid: 'admin-1');

      final sent = await repo.getQuotation('enq-1', id);
      expect(sent!.status, Quotation.statusSent);
      expect(sent.subtotal, 20000);
      expect(sent.gstTotal, 3600);
      expect(sent.total, 23600);

      final fin = await EnquiryFinancials.ref(fakeDb, 'enq-1').get();
      expect(fin.exists, isTrue);
      expect(fin.data()!['quotedAmount'], 23600);

      await expectLater(
        repo.markSent(enquiryId: 'enq-1', quoteId: 'missing', actorUid: 'admin-1'),
        throwsStateError,
      );
    });

    test('markSent promotes New (legacy enquired) → In Talks and auto-assigns', () async {
      await fakeDb.collection('users').doc('admin-1').set({'name': 'Admin One'});
      await fakeDb.collection(FirestoreCollections.enquiries).doc('enq-new').set({
        'statusValue': 'enquired',
        'customerName': 'Asha',
      });
      final id = await repo.createDraft(
        enquiryId: 'enq-new',
        actorUid: 'admin-1',
        items: const [QuotationLineItem(description: 'Stage', unitPrice: 1000)],
      );

      await repo.markSent(enquiryId: 'enq-new', quoteId: id, actorUid: 'admin-1');

      final enquiry = await fakeDb.collection(FirestoreCollections.enquiries).doc('enq-new').get();
      expect(enquiry.data()!['statusValue'], 'in_talks');
      expect(enquiry.data()!['statusLabel'], 'In Talks');
      expect(enquiry.data()!['assignedTo'], 'admin-1');
      expect(enquiry.data()!['assigneeName'], 'Admin One');
      // A sent quote is a contact: it keeps the enquiry out of Follow Up today.
      expect(enquiry.data()!['lastContactAt'], isNotNull);
      expect(enquiry.data()!['contactCount'], 1);
      final contacts = await enquiry.reference.collection('contacts').get();
      expect(contacts.docs.single.data()['type'], 'whatsapp');

      final history = await fakeDb
          .collection(FirestoreCollections.enquiries)
          .doc('enq-new')
          .collection('history')
          .get();
      final statusEntry = history.docs
          .map((d) => d.data())
          .firstWhere((h) => h['field_changed'] == 'statusValue');
      expect(statusEntry['old_value'], 'enquired');
      expect(statusEntry['new_value'], 'in_talks');
      expect(
        history.docs.map((d) => d.data()).where((h) => h['field_changed'] == 'assignedTo'),
        isNotEmpty,
      );
    });

    test('markSent does not change In Talks status; still claims unassigned', () async {
      await fakeDb.collection('users').doc('admin-1').set({'name': 'Admin One'});
      await fakeDb.collection(FirestoreCollections.enquiries).doc('enq-talk').set({
        'statusValue': 'in_talks',
      });
      final id = await repo.createDraft(
        enquiryId: 'enq-talk',
        actorUid: 'admin-1',
        items: const [QuotationLineItem(description: 'Stage', unitPrice: 1000)],
      );
      await repo.markSent(enquiryId: 'enq-talk', quoteId: id, actorUid: 'admin-1');
      final enquiry = await fakeDb.collection(FirestoreCollections.enquiries).doc('enq-talk').get();
      expect(enquiry.data()!['statusValue'], 'in_talks');
      expect(enquiry.data()!['assignedTo'], 'admin-1');
      final history = await fakeDb
          .collection(FirestoreCollections.enquiries)
          .doc('enq-talk')
          .collection('history')
          .get();
      expect(history.docs.where((d) => d.data()['field_changed'] == 'statusValue'), isEmpty);
    });

    test('markSent never overwrites an existing assignee', () async {
      await fakeDb.collection(FirestoreCollections.enquiries).doc('enq-owned').set({
        'statusValue': 'new',
        'assignedTo': 'staff-9',
        'assigneeName': 'Staff Nine',
      });
      final id = await repo.createDraft(
        enquiryId: 'enq-owned',
        actorUid: 'admin-1',
        items: const [QuotationLineItem(description: 'Stage', unitPrice: 1000)],
      );
      await repo.markSent(enquiryId: 'enq-owned', quoteId: id, actorUid: 'admin-1');
      final enquiry = await fakeDb
          .collection(FirestoreCollections.enquiries)
          .doc('enq-owned')
          .get();
      expect(enquiry.data()!['assignedTo'], 'staff-9');
      expect(enquiry.data()!['statusValue'], 'in_talks');
    });

    test('deleteDraft deletes drafts, ignores missing, and rejects sent quotes', () async {
      final id = await repo.createDraft(
        enquiryId: 'enq-1',
        actorUid: 'admin-1',
        items: const [QuotationLineItem(description: 'Item', unitPrice: 1000)],
      );
      await repo.deleteDraft(enquiryId: 'enq-1', quoteId: id);
      expect(await repo.getQuotation('enq-1', id), isNull);

      await repo.deleteDraft(enquiryId: 'enq-1', quoteId: 'does-not-exist');

      final sentId = await repo.createDraft(
        enquiryId: 'enq-1',
        actorUid: 'admin-1',
        items: const [QuotationLineItem(description: 'Item', unitPrice: 1000)],
      );
      await repo.markSent(enquiryId: 'enq-1', quoteId: sentId, actorUid: 'admin-1');
      await expectLater(repo.deleteDraft(enquiryId: 'enq-1', quoteId: sentId), throwsStateError);
    });

    test('watchQuotations, upsertCatalogItem, and watchCatalog stream data', () async {
      await repo.createDraft(
        enquiryId: 'enq-1',
        actorUid: 'admin-1',
        items: const [QuotationLineItem(description: 'A', unitPrice: 500)],
      );
      final quotes = await repo.watchQuotations('enq-1').first;
      expect(quotes, hasLength(1));

      final catId = await repo.upsertCatalogItem(
        const CatalogItem(id: '', name: 'Arch', unitPrice: 12000, gstPercent: 18),
      );
      await repo.upsertCatalogItem(
        CatalogItem(id: catId, name: 'Arch Deluxe', unitPrice: 15000, gstPercent: 18),
      );
      final catalog = await repo.watchCatalog().first;
      expect(catalog, hasLength(1));
      expect(catalog.first.name, 'Arch Deluxe');
    });
  });
}
