import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/enquiries/domain/event_day.dart';

void main() {
  test('buildEventDayShareText golden — never includes money fields', () {
    final text = buildEventDayShareText(
      eventTypeLabel: 'Wedding',
      customerName: 'Priya',
      dateLabel: '12 Dec 2026',
      times: const EventDayTimes(setupStart: '14:00', readyBy: '16:30'),
      locationLabel: 'JP Nagar',
      mapsUrl: 'https://maps.example/x',
      sheet: const EventDaySheet(
        crew: [
          EventDayCrewMember(name: 'Ravi'),
          EventDayCrewMember(name: 'Helper'),
        ],
        vehicle: 'Tempo',
        venueContactName: 'Manager',
        venueContactPhone: '9876543210',
        accessNotes: 'No nails; lift from basement',
      ),
      checklist: const [
        (name: 'Balloon arch', qty: 1),
        (name: 'LED letters', qty: 1),
        (name: 'Extra tape', qty: 2),
      ],
    );

    expect(
      text,
      '*Wedding — Priya*\n'
      '📅 12 Dec 2026  ⏰ Setup 14:00 · Ready by 16:30\n'
      '📍 JP Nagar  https://maps.example/x\n'
      '👥 Crew: Ravi, Helper   🚐 Tempo\n'
      '☎️ Venue: Manager 9876543210\n'
      '📝 No nails; lift from basement\n'
      '\n'
      '*Items*\n'
      '• Balloon arch × 1\n'
      '• LED letters × 1\n'
      '• Extra tape × 2',
    );
    expect(text.toLowerCase().contains('cost'), isFalse);
    expect(text.toLowerCase().contains('₹'), isFalse);
    expect(text.toLowerCase().contains('profit'), isFalse);
  });

  test('setupChipLabel formats afternoon time', () {
    expect(
      setupChipLabel(const EventDaySheet(times: EventDayTimes(setupStart: '14:00'))),
      'Setup 2:00 PM',
    );
  });

  group('multi-function booking', () {
    const sheet = EventDaySheet(
      times: EventDayTimes(setupStart: '09:00'),
      venueContactName: 'Old manager',
      byFunction: {
        'haldi': EventDayFunctionDetails(
          times: EventDayTimes(setupStart: '07:00', readyBy: '10:00'),
          venueContactName: 'Asha',
          accessNotes: 'Terrace',
        ),
      },
      crew: [EventDayCrewMember(name: 'Ravi')],
    );

    test('each function keeps its own times and venue; others use the booking ones', () {
      expect(sheet.timesFor('haldi').setupStart, '07:00');
      expect(sheet.detailsFor('haldi').venueContactName, 'Asha');
      expect(sheet.timesFor('wedding').setupStart, '09:00');
      expect(sheet.detailsFor('wedding').venueContactName, 'Old manager');
      expect(setupChipLabel(sheet, functionId: 'haldi'), 'Setup 7:00 AM');
    });

    test('round-trips through the stored map', () {
      final copy = EventDaySheet.fromEnquiry({'eventDay': sheet.toMap()});
      expect(copy.detailsFor('haldi').accessNotes, 'Terrace');
      expect(copy.detailsFor('haldi').times.readyBy, '10:00');
      expect(copy.venueContactName, 'Old manager');
    });

    test('share text uses the shared function venue, not the booking one', () {
      final text = buildEventDayShareText(
        eventTypeLabel: 'Haldi',
        customerName: 'Priya',
        dateLabel: '10 Dec 2026',
        times: sheet.timesFor('haldi'),
        venue: sheet.detailsFor('haldi'),
        locationLabel: 'Home, JP Nagar',
        sheet: sheet,
        checklist: const [],
      );
      expect(text, contains('Setup 07:00 · Ready by 10:00'));
      expect(text, contains('☎️ Venue: Asha'));
      expect(text, contains('📝 Terrace'));
      expect(text, isNot(contains('Old manager')));
    });
  });
}
