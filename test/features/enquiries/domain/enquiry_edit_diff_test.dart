import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/enquiries/domain/enquiry_change_set.dart';
import 'package:we_decor_enquiries/features/enquiries/domain/enquiry_location.dart';
import 'package:we_decor_enquiries/features/enquiries/domain/event_functions.dart';

Map<String, dynamic> _doc({Map<String, dynamic> extra = const {}}) => {
  'customerName': 'Ayesha Khan',
  'customerPhone': '9876543210',
  'customerEmail': 'Ayesha@Example.com',
  'eventTypeValue': 'wedding',
  'eventDate': Timestamp.fromDate(DateTime(2026, 12, 20, 18)),
  'eventLocation': 'Grand Hotel',
  'guestCount': 150,
  'budgetRange': '5-10L',
  'notes': 'Rose theme',
  'sourceValue': 'instagram',
  'priorityValue': 'medium',
  'images': ['a.jpg', 'b.jpg'],
  'totalCost': 100000,
  'advancePaid': 25000,
  'updatedAt': Timestamp.fromDate(DateTime(2026, 12, 1)),
  ...extra,
};

EnquiryEditValues _values(Map<String, dynamic> data) => enquiryEditValuesFromData(data);

EventFunction _fn(String id, String type, DateTime date, {String? time, String? notes}) =>
    EventFunction(id: id, eventType: type, date: date, time: time, notes: notes);

void main() {
  group('enquiryEditValuesFromData', () {
    test('normalizes stored data', () {
      final v = _values(_doc());
      expect(v[EnquiryEditField.name], 'Ayesha Khan');
      expect(v[EnquiryEditField.email], 'ayesha@example.com');
      expect(v[EnquiryEditField.eventDate], '2026-12-20');
      expect(v[EnquiryEditField.guests], 150);
      expect(v[EnquiryEditField.totalCost], 100000.0);
      expect(v[EnquiryEditField.functions], isNull);
      expect(v[EnquiryEditField.place], isNull);
      expect(v[EnquiryEditField.images], ['a.jpg', 'b.jpg']);
    });

    test('defaults a missing source like the form does', () {
      final v = _values(_doc(extra: {'sourceValue': null, 'source': null}));
      expect(v[EnquiryEditField.source], kEnquiryEditDefaultSource);
    });

    test('falls back to legacy description / eventType', () {
      final v = _values(
        _doc(
          extra: {
            'notes': null,
            'description': ' legacy ',
            'eventTypeValue': null,
            'eventType': 'mehendi',
          },
        ),
      );
      expect(v[EnquiryEditField.notes], 'legacy');
      expect(v[EnquiryEditField.eventType], 'mehendi');
    });
  });

  group('enquiryEditDiff', () {
    test('unchanged → empty', () {
      final a = _values(_doc());
      expect(enquiryEditDiff(a, _values(_doc())), isEmpty);
    });

    test('whitespace, email case, empty strings and date time-of-day are not changes', () {
      final initial = _values(_doc(extra: {'budgetRange': null}));
      final current = enquiryEditValues(
        name: '  Ayesha Khan ',
        email: 'AYESHA@example.com',
        phone: '9876543210',
        eventType: 'wedding',
        eventDate: DateTime(2026, 12, 20, 3),
        location: 'Grand Hotel  ',
        guests: 150,
        budget: '   ',
        notes: 'Rose theme',
        source: 'instagram',
        priority: 'medium',
        images: ['a.jpg', 'b.jpg'],
        totalCost: 100000,
        advancePaid: 25000,
      );
      expect(enquiryEditDiff(initial, current), isEmpty);
    });

    test('single field change reports only that field with the new value', () {
      final initial = _values(_doc());
      final current = _values(_doc(extra: {'customerPhone': '9000000000'}));
      expect(enquiryEditDiff(initial, current), {EnquiryEditField.phone: '9000000000'});
    });

    test('multiple field changes', () {
      final initial = _values(_doc());
      final current = _values(
        _doc(
          extra: {
            'guestCount': 200,
            'priorityValue': 'high',
            'eventDate': Timestamp.fromDate(DateTime(2026, 12, 21)),
            'images': ['a.jpg'],
            'totalCost': 120000,
          },
        ),
      );
      expect(enquiryEditDiff(initial, current).keys.toSet(), {
        EnquiryEditField.guests,
        EnquiryEditField.priority,
        EnquiryEditField.eventDate,
        EnquiryEditField.images,
        EnquiryEditField.totalCost,
      });
    });

    test('place fields and location text are separate fields', () {
      final initial = _values(_doc());
      final current = enquiryEditValuesFromData(
        _doc(extra: {'locationPlaceId': 'p1', 'locationArea': 'Indiranagar'}),
      );
      expect(enquiryEditDiff(initial, current).keys, [EnquiryEditField.place]);
    });

    test('functions are compared as a sorted canonical summary (order, labels ignored)', () {
      final f1 = _fn('a', 'haldi', DateTime(2026, 12, 10));
      final f2 = _fn('b', 'wedding', DateTime(2026, 12, 12), time: '19:00');
      final initial = enquiryEditValues(functions: [f1, f2]);
      expect(enquiryEditDiff(initial, enquiryEditValues(functions: [f2, f1])), isEmpty);
      final moved = enquiryEditValues(
        functions: [
          f1,
          _fn('b', 'wedding', DateTime(2026, 12, 13), time: '19:00'),
        ],
      );
      expect(enquiryEditDiff(initial, moved).keys, [EnquiryEditField.functions]);
    });

    test('a plain single function is not a functions value', () {
      expect(enquiryFunctionsKey([_fn('a', 'haldi', DateTime(2026, 12, 10))]), isNull);
      expect(
        enquiryFunctionsKey([_fn('a', 'haldi', DateTime(2026, 12, 10), notes: 'x')]),
        isNotNull,
      );
    });

    test('cleared optional field is a change to null', () {
      final initial = _values(_doc());
      final current = _values(_doc(extra: {'budgetRange': ''}));
      expect(enquiryEditDiff(initial, current), {EnquiryEditField.budget: null});
    });

    test('quote amount / date change as one field', () {
      final initial = _values(_doc(extra: {'quotedAmount': 90000}));
      final current = _values(_doc(extra: {'quotedAmount': 95000}));
      expect(enquiryEditDiff(initial, current).keys, [EnquiryEditField.quote]);
    });
  });

  group('enquiryServerMovedSince', () {
    test('same / different / missing updatedAt', () {
      final t = Timestamp.fromDate(DateTime(2026, 12, 1));
      expect(enquiryServerMovedSince(t, Timestamp.fromDate(DateTime(2026, 12, 1))), isFalse);
      expect(enquiryServerMovedSince(t, Timestamp.fromDate(DateTime(2026, 12, 2))), isTrue);
      expect(enquiryServerMovedSince(null, null), isFalse);
      expect(enquiryServerMovedSince(null, t), isTrue);
    });
  });

  group('enquiryEditConflicts / enquiryEditWriteFields', () {
    final initial = _values(_doc());

    test('non-overlapping changes merge silently', () {
      final current = _values(_doc(extra: {'customerName': 'Ayesha K'}));
      final server = _values(_doc(extra: {'customerPhone': '9000000000'}));
      expect(enquiryEditConflicts(initial: initial, current: current, server: server), isEmpty);
      expect(enquiryEditWriteFields(initial: initial, current: current, server: server), {
        EnquiryEditField.name,
      });
    });

    test('same field changed on both sides conflicts', () {
      final current = _values(_doc(extra: {'customerPhone': '9111111111', 'guestCount': 99}));
      final server = _values(_doc(extra: {'customerPhone': '9222222222'}));
      expect(enquiryEditConflicts(initial: initial, current: current, server: server), [
        EnquiryEditField.phone,
      ]);
    });

    test('keep theirs drops conflicting keys but keeps the rest', () {
      final current = _values(_doc(extra: {'customerPhone': '9111111111', 'guestCount': 99}));
      final server = _values(_doc(extra: {'customerPhone': '9222222222'}));
      expect(enquiryEditWriteFields(initial: initial, current: current, server: server), {
        EnquiryEditField.guests,
      });
    });

    test('overwrite writes the conflicting keys too', () {
      final current = _values(_doc(extra: {'customerPhone': '9111111111', 'guestCount': 99}));
      final server = _values(_doc(extra: {'customerPhone': '9222222222'}));
      expect(
        enquiryEditWriteFields(
          initial: initial,
          current: current,
          server: server,
          keepTheirs: false,
        ),
        {EnquiryEditField.phone, EnquiryEditField.guests},
      );
    });

    test('both sides made the same change → no conflict, nothing to write', () {
      final current = _values(_doc(extra: {'guestCount': 99}));
      final server = _values(_doc(extra: {'guestCount': 99}));
      expect(enquiryEditConflicts(initial: initial, current: current, server: server), isEmpty);
      expect(enquiryEditWriteFields(initial: initial, current: current, server: server), isEmpty);
    });

    test('server not moved → never a conflict', () {
      final current = _values(_doc(extra: {'guestCount': 99}));
      final server = _values(_doc(extra: {'guestCount': 120}));
      expect(
        enquiryEditConflicts(
          initial: initial,
          current: current,
          server: server,
          serverMoved: false,
        ),
        isEmpty,
      );
    });

    test('server-only changes are never written back', () {
      final server = _values(_doc(extra: {'customerName': 'Someone Else', 'guestCount': 10}));
      expect(enquiryEditWriteFields(initial: initial, current: initial, server: server), isEmpty);
    });

    test('images never conflict', () {
      final current = _values(
        _doc(
          extra: {
            'images': ['a.jpg'],
          },
        ),
      );
      final server = _values(
        _doc(
          extra: {
            'images': ['a.jpg', 'b.jpg', 'c.jpg'],
          },
        ),
      );
      expect(enquiryEditConflicts(initial: initial, current: current, server: server), isEmpty);
      expect(enquiryEditWriteFields(initial: initial, current: current, server: server), {
        EnquiryEditField.images,
      });
    });

    test('with a functions array the event fields are kept or overwritten as a unit', () {
      final f1 = _fn('a', 'haldi', DateTime(2026, 12, 10));
      final f2 = _fn('b', 'wedding', DateTime(2026, 12, 12), time: '19:00');
      final baseData = _doc(
        extra: {
          'functions': [f1.toMap(), f2.toMap()],
          'eventDate': Timestamp.fromDate(DateTime(2026, 12, 12)),
        },
      );
      final multiInitial = _values(baseData);
      // I moved the wedding a day; someone else changed the top-level location.
      final mine = _values({
        ...baseData,
        'functions': [
          f1.toMap(),
          _fn('b', 'wedding', DateTime(2026, 12, 13), time: '19:00').toMap(),
        ],
      });
      final theirs = _values({...baseData, 'eventLocation': 'New Venue'});
      expect(enquiryEditConflicts(initial: multiInitial, current: mine, server: theirs), [
        EnquiryEditField.location,
      ]);
      expect(enquiryEditWriteFields(initial: multiInitial, current: mine, server: theirs), isEmpty);
      final overwrite = enquiryEditWriteFields(
        initial: multiInitial,
        current: mine,
        server: theirs,
        keepTheirs: false,
      );
      expect(overwrite, containsAll(enquiryEventFieldKeys));
    });

    test('plain single event: date and location change independently', () {
      final current = _values(
        _doc(extra: {'eventDate': Timestamp.fromDate(DateTime(2026, 12, 21))}),
      );
      final server = _values(_doc(extra: {'eventLocation': 'New Venue'}));
      expect(enquiryEditConflicts(initial: initial, current: current, server: server), isEmpty);
      expect(enquiryEditWriteFields(initial: initial, current: current, server: server), {
        EnquiryEditField.eventDate,
      });
    });
  });

  group('enquiryEditFieldLabels / filterEnquiryAuditChanges', () {
    test('labels are ordered and de-duplicated', () {
      expect(
        enquiryEditFieldLabels([
          EnquiryEditField.place,
          EnquiryEditField.location,
          EnquiryEditField.name,
        ]),
        ['Name', 'Location'],
      );
    });

    test('history keeps only written fields (and unmapped entries)', () {
      final changes = buildEnquiryAuditChanges(
        oldEnquiryData: _doc(),
        statusValue: 'new',
        assignedTo: null,
        priorityValue: 'high',
        paymentStatusValue: null,
        newCustomerName: 'Ayesha K',
        newCustomerPhone: '9876543210',
        newEventLocation: 'Elsewhere',
        oldTotalCost: 100000,
        newTotalCost: 100000,
        oldAdvancePaid: 25000,
        newAdvancePaid: 25000,
      );
      expect(changes.keys, containsAll(['customerName', 'eventLocation', 'priority']));
      final filtered = filterEnquiryAuditChanges(changes, {EnquiryEditField.name});
      expect(filtered.containsKey('customerName'), isTrue);
      expect(filtered.containsKey('eventLocation'), isFalse);
      expect(filtered.containsKey('priority'), isFalse);
      expect(filtered.containsKey('assignedTo'), changes.containsKey('assignedTo'));
    });
  });

  test('EnquiryPlace key is stable for equal places', () {
    const place = EnquiryPlace(placeId: 'p', address: 'a', area: 'x');
    expect(
      enquiryEditValues(place: place)[EnquiryEditField.place],
      enquiryEditValues(
        place: const EnquiryPlace(placeId: 'p', address: ' a ', area: 'x'),
      )[EnquiryEditField.place],
    );
  });
}
