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
        (name: 'Balloon arch', qty: 1, done: false, skipped: false),
        (name: 'LED letters', qty: 1, done: true, skipped: false),
        (name: 'Extra tape', qty: 2, done: false, skipped: true),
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
      '*Checklist* (1/2)\n'
      '☐ Balloon arch\n'
      '☑ LED letters',
    );
    expect(text.toLowerCase().contains('cost'), isFalse);
    expect(text.toLowerCase().contains('₹'), isFalse);
    expect(text.toLowerCase().contains('profit'), isFalse);
    expect(text.contains('Extra tape'), isFalse);
  });

  test('setupChipLabel formats afternoon time', () {
    expect(
      setupChipLabel(const EventDaySheet(times: EventDayTimes(setupStart: '14:00'))),
      'Setup 2:00 PM',
    );
  });
}
