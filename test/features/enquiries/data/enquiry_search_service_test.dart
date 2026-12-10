import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/core/providers/role_provider.dart';
import 'package:we_decor_enquiries/features/enquiries/data/enquiry_search_service.dart';
import 'package:we_decor_enquiries/features/enquiries/presentation/widgets/list/older_search_results.dart';

EnquirySearchHit _hit(String id, {String? assignedTo}) => EnquirySearchHit(
  id: id,
  data: {
    'customerName': 'Customer $id',
    'statusValue': 'completed',
    'eventTypeLabel': 'Birthday',
    'eventDate': DateTime(2024, 3, 10),
    'createdAt': DateTime(2024, 1, 1),
    'assignedTo': ?assignedTo,
  },
);

void main() {
  group('EnquirySearchHit.listFromResponse', () {
    test('parses Android-style maps and ISO dates; skips rows without id', () {
      final Map<Object?, Object?> response = {
        'mode': 'name',
        'results': <Object?>[
          <Object?, Object?>{
            'id': 'e1',
            'customerName': 'Priya',
            'statusValue': 'completed',
            'eventDate': '2024-03-09T18:30:00.000Z',
            'createdAt': null,
          },
          <Object?, Object?>{'customerName': 'No id'},
        ],
      };
      final hits = EnquirySearchHit.listFromResponse(response);
      expect(hits, hasLength(1));
      expect(hits.single.id, 'e1');
      expect(hits.single.data['customerName'], 'Priya');
      expect(hits.single.data['eventDate'], DateTime.utc(2024, 3, 9, 18, 30).toLocal());
      expect(hits.single.data.containsKey('createdAt'), isFalse);
      expect(hits.single.data.containsKey('id'), isFalse);
    });

    test('malformed responses give no hits', () {
      expect(EnquirySearchHit.listFromResponse(null), isEmpty);
      expect(EnquirySearchHit.listFromResponse({'results': 'x'}), isEmpty);
    });
  });

  test('server search only from 3 characters', () {
    expect(shouldSearchServer('pr'), isFalse);
    expect(shouldSearchServer(' pr '), isFalse);
    expect(shouldSearchServer('pri'), isTrue);
    expect(shouldSearchServer(null), isFalse);
  });

  test('olderSearchResults drops rows already shown and applies the scope', () {
    final hits = [_hit('a'), _hit('b', assignedTo: 'u1'), _hit('c', assignedTo: 'u2')];
    expect(olderSearchResults(hits, shownIds: {'a'}).map((h) => h.id), ['b', 'c']);
    expect(
      olderSearchResults(
        hits,
        shownIds: const {},
        include: (d) => d['assignedTo'] == 'u1',
      ).map((h) => h.id),
      ['b'],
    );
  });

  group('OlderSearchResults widget', () {
    Future<void> pump(WidgetTester tester, {required String query, Set<String> shown = const {}}) {
      return tester.pumpWidget(
        ProviderScope(
          overrides: [
            isAdminProvider.overrideWithValue(true),
            serverEnquirySearchProvider.overrideWith(
              (ref, q) async => [_hit('old1'), _hit('live1')],
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: OlderSearchResults(query: query, shownIds: shown, dropdownLookup: null),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('appends unseen server hits under "Older results"', (tester) async {
      await pump(tester, query: 'Customer', shown: {'live1'});
      await tester.pumpAndSettle();
      expect(find.text('OLDER RESULTS'), findsOneWidget);
      expect(find.text('Customer old1'), findsOneWidget);
      expect(find.text('Customer live1'), findsNothing);
    });

    testWidgets('nothing for short queries or when every hit is shown', (tester) async {
      await pump(tester, query: 'Cu');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('older-search-results')), findsNothing);

      await pump(tester, query: 'Customer', shown: {'old1', 'live1'});
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('older-search-results')), findsNothing);
    });
  });
}
