import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/dashboard/presentation/widgets/dashboard_enquiry_utils.dart';

void main() {
  group('unreturnedBadgeCount', () {
    final now = DateTime.utc(2026, 12, 15, 6); // after Dec 11 IST

    test('shows badge when checklistOut > 0 and last event day passed', () {
      expect(
        unreturnedBadgeCount({'eventDate': DateTime(2026, 12, 11), 'checklistOut': 3}, now),
        3,
      );
    });

    test('hides badge while event day is today or future', () {
      expect(
        unreturnedBadgeCount({'eventDate': DateTime(2026, 12, 15), 'checklistOut': 2}, now),
        0,
      );
      expect(
        unreturnedBadgeCount({'eventDate': DateTime(2026, 12, 20), 'checklistOut': 2}, now),
        0,
      );
    });

    test('falls back to legacy checklistUnreturned', () {
      expect(
        unreturnedBadgeCount({'eventDate': DateTime(2026, 12, 1), 'checklistUnreturned': 4}, now),
        4,
      );
    });

    test('uses last function day for multi-function bookings', () {
      expect(
        unreturnedBadgeCount({
          'eventDate': DateTime(2026, 12, 14),
          'functions': [
            {
              'id': 'a',
              'eventType': 'haldi',
              'eventTypeLabel': 'Haldi',
              'date': DateTime(2026, 12, 10),
            },
            {
              'id': 'b',
              'eventType': 'wedding',
              'eventTypeLabel': 'Wedding',
              'date': DateTime(2026, 12, 14),
            },
          ],
          'checklistOut': 1,
        }, now),
        1,
      );
      expect(
        unreturnedBadgeCount({
          'functions': [
            {
              'id': 'a',
              'eventType': 'haldi',
              'eventTypeLabel': 'Haldi',
              'date': DateTime(2026, 12, 16),
            },
          ],
          'checklistOut': 1,
        }, now),
        0,
      );
    });
  });

  group('formatDateLabel', () {
    test('returns dash for epoch fallback dates', () {
      expect(formatDateLabel(DateTime.fromMillisecondsSinceEpoch(0)), '—');
    });

    test('returns Date TBC for null', () {
      expect(formatDateLabel(null), 'Date TBC');
    });

    test('formats valid dates', () {
      expect(formatDateLabel(DateTime(2026, 3, 5)), '05/03/2026');
    });
  });

  group('phone search ignores +91 / 0 prefixes', () {
    bool m(String stored, String query) =>
        matchesEnquirySearchQuery({'customerPhone': stored}, query);

    test('stored without code, searched with code', () {
      expect(m('9876543210', '+91 98765 43210'), isTrue);
      expect(m('9876543210', '919876543210'), isTrue);
      expect(m('9876543210', '0091 9876543210'), isTrue);
      expect(m('9876543210', '09876543210'), isTrue);
      expect(m('9876543210', '+91 98765'), isTrue);
    });

    test('stored with code, searched without', () {
      expect(m('+91 98765 43210', '9876543210'), isTrue);
      expect(m('+919876543210', '98765'), isTrue);
    });

    test('different numbers do not match', () {
      expect(m('9812345678', '9123456789'), isFalse);
      expect(m('9876543210', '+91 99999'), isFalse);
    });

    test('foreign numbers match with their country code only', () {
      expect(m('+44 7911 123456', '+44 7911 123456'), isTrue);
      expect(m('+44 7911 123456', '7911 123456'), isTrue);
      expect(m('7911123456', '+44 7911 123456'), isFalse);
    });
  });
}
