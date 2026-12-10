import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:we_decor_enquiries/features/dashboard/presentation/screens/past_dated_enquiries_screen.dart';
import 'package:we_decor_enquiries/features/dashboard/presentation/widgets/dashboard_enquiry_utils.dart';
import 'package:we_decor_enquiries/features/enquiries/data/enquiry_repository.dart';
import 'package:we_decor_enquiries/features/enquiries/domain/enquiry_lifecycle.dart';

class _MockEnquiryRepository extends Mock implements EnquiryRepository {}

/// 11 Dec 2026, 11:30 IST.
final _now = DateTime.utc(2026, 12, 11, 6);
final _past = Timestamp.fromDate(DateTime.utc(2026, 12, 1, 6));
final _future = Timestamp.fromDate(DateTime.utc(2026, 12, 20, 6));
final _today = Timestamp.fromDate(DateTime.utc(2026, 12, 11, 6));

Map<String, dynamic> _enquiry(String status, Object? eventDate, {Map<String, dynamic>? extra}) => {
  'customerName': 'Customer',
  'statusValue': status,
  'eventDate': ?eventDate,
  ...?extra,
};

void main() {
  group('isPastDatedOpenEnquiry', () {
    test('open enquiries whose date has passed', () {
      expect(isPastDatedOpenEnquiry(_enquiry('new', _past), _now), isTrue);
      expect(isPastDatedOpenEnquiry(_enquiry('in_talks', _past), _now), isTrue);
      expect(isPastDatedOpenEnquiry(_enquiry('enquired', _past), _now), isTrue);
    });

    test('today, future, undated and placeholder dates are not past-dated', () {
      expect(isPastDatedOpenEnquiry(_enquiry('new', _today), _now), isFalse);
      expect(isPastDatedOpenEnquiry(_enquiry('new', _future), _now), isFalse);
      expect(isPastDatedOpenEnquiry(_enquiry('new', null), _now), isFalse);
      expect(
        isPastDatedOpenEnquiry(_enquiry('new', Timestamp.fromDate(DateTime.utc(1970))), _now),
        isFalse,
      );
    });

    test('approved, closed, merged and deleted enquiries are excluded', () {
      expect(isPastDatedOpenEnquiry(_enquiry('approved', _past), _now), isFalse);
      expect(isPastDatedOpenEnquiry(_enquiry('completed', _past), _now), isFalse);
      expect(isPastDatedOpenEnquiry(_enquiry('closed_lost', _past), _now), isFalse);
      expect(
        isPastDatedOpenEnquiry(_enquiry('new', _past, extra: {'mergedInto': 'x'}), _now),
        isFalse,
      );
      expect(
        isPastDatedOpenEnquiry(_enquiry('new', _past, extra: {'deletedAt': _past}), _now),
        isFalse,
      );
    });

    test('multi-function booking with one function still ahead is not past-dated', () {
      final data = _enquiry(
        'in_talks',
        _past,
        extra: {
          'functions': [
            {'id': 'f1', 'eventType': 'mehendi', 'date': _past},
            {'id': 'f2', 'eventType': 'wedding', 'date': _future},
          ],
        },
      );
      expect(isPastDatedOpenEnquiry(data, _now), isFalse);
    });
  });

  test('pastDatedOpenEnquiries filters by assignee and sorts oldest first', () async {
    final db = FakeFirebaseFirestore();
    final col = db.collection('enquiries');
    await col
        .doc('older')
        .set(
          _enquiry(
            'new',
            Timestamp.fromDate(DateTime.utc(2026, 11, 1, 6)),
            extra: {'assignedTo': 'a'},
          ),
        );
    await col.doc('newer').set(_enquiry('in_talks', _past, extra: {'assignedTo': 'a'}));
    await col.doc('other').set(_enquiry('new', _past, extra: {'assignedTo': 'b'}));
    await col.doc('upcoming').set(_enquiry('new', _future, extra: {'assignedTo': 'a'}));
    final docs = (await col.get()).docs;

    expect(pastDatedOpenEnquiries(docs, now: _now).map((r) => r.id), ['older', 'newer', 'other']);
    expect(pastDatedOpenEnquiries(docs, now: _now, assigneeId: 'a').map((r) => r.id), [
      'older',
      'newer',
    ]);
  });

  group('runInChunks', () {
    test('runs every id, at most chunkSize at a time, and returns failures', () async {
      var running = 0;
      var peak = 0;
      final seen = <String>[];
      final ids = [for (var i = 0; i < 25; i++) 'e$i'];
      final failed = await runInChunks(ids, chunkSize: 10, (id) async {
        running++;
        peak = running > peak ? running : peak;
        await Future<void>.delayed(Duration.zero);
        seen.add(id);
        running--;
        if (id == 'e3' || id == 'e21') throw StateError('denied');
      });
      expect(seen.toSet(), ids.toSet());
      expect(peak, 10);
      expect(failed..sort(), ['e21', 'e3']);
    });
  });

  group('PastDatedEnquiriesScreen', () {
    setUpAll(() => registerFallbackValue(const LostReasonChoice(LostReason.noResponse)));

    final rows = <PastDatedEnquiry>[
      (id: 'e1', data: _enquiry('new', _past, extra: {'customerName': 'Asha'})),
      (id: 'e2', data: _enquiry('in_talks', _past, extra: {'customerName': 'Bilal'})),
      (id: 'e3', data: _enquiry('new', _past, extra: {'customerName': 'Chitra'})),
    ];

    Future<_MockEnquiryRepository> pump(
      WidgetTester tester, {
      List<String> failed = const [],
    }) async {
      final repo = _MockEnquiryRepository();
      when(
        () => repo.updateStatusForMany(
          ids: any(named: 'ids'),
          nextStatus: any(named: 'nextStatus'),
          userId: any(named: 'userId'),
          lostReason: any(named: 'lostReason'),
        ),
      ).thenAnswer((_) async => failed);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            enquiryRepositoryProvider.overrideWithValue(repo),
            pastDatedOpenEnquiriesProvider.overrideWith((ref, key) => AsyncValue.data(rows)),
          ],
          child: const MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: MaterialApp(home: PastDatedEnquiriesScreen(viewerUid: 'admin1')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return repo;
    }

    Future<void> pickReasonAndSave(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('past-dated-close')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('lost-reason-no_response')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
    }

    testWidgets('select all → one lost reason → closes every selected enquiry', (tester) async {
      final repo = await pump(tester);
      expect(find.text('3 open enquiries with past dates'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byKey(const ValueKey('past-dated-close'))).onPressed,
        isNull,
      );

      await tester.tap(find.text('Select all'));
      await tester.pumpAndSettle();
      expect(find.text('Close 3 as lost'), findsOneWidget);
      await pickReasonAndSave(tester);

      final call = verify(
        () => repo.updateStatusForMany(
          ids: captureAny(named: 'ids'),
          nextStatus: 'closed_lost',
          userId: 'admin1',
          lostReason: captureAny(named: 'lostReason'),
        ),
      )..called(1);
      expect(call.captured[0], ['e1', 'e2', 'e3']);
      expect((call.captured[1] as LostReasonChoice).reason, LostReason.noResponse);
      expect(find.text('Closed 3 enquiries as lost'), findsOneWidget);
    });

    testWidgets('closes only the picked ones; failures stay selected', (tester) async {
      final repo = await pump(tester, failed: ['e3']);
      await tester.tap(find.text('Asha'));
      await tester.tap(find.text('Chitra'));
      await tester.pumpAndSettle();
      expect(find.text('Close 2 as lost'), findsOneWidget);
      await pickReasonAndSave(tester);

      final call = verify(
        () => repo.updateStatusForMany(
          ids: captureAny(named: 'ids'),
          nextStatus: 'closed_lost',
          userId: 'admin1',
          lostReason: any(named: 'lostReason'),
        ),
      );
      expect(call.captured.single, ['e1', 'e3']);
      expect(find.textContaining('Closed 1 of 2'), findsOneWidget);
      expect(find.text('Close 1 as lost'), findsOneWidget);
    });

    testWidgets('cancelling the reason sheet closes nothing', (tester) async {
      final repo = await pump(tester);
      await tester.tap(find.text('Bilal'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('past-dated-close')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      verifyNever(
        () => repo.updateStatusForMany(
          ids: any(named: 'ids'),
          nextStatus: any(named: 'nextStatus'),
          userId: any(named: 'userId'),
          lostReason: any(named: 'lostReason'),
        ),
      );
    });
  });
}
