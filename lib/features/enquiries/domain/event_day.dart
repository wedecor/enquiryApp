import '../../../core/utils/phone_normalizer.dart';

/// Crew member on an event-day sheet (app user and/or free-text helper).
class EventDayCrewMember {
  const EventDayCrewMember({this.uid, required this.name});

  final String? uid;
  final String name;

  factory EventDayCrewMember.fromMap(Map<String, dynamic> data) {
    return EventDayCrewMember(
      uid: (data['uid'] as String?)?.trim(),
      name: (data['name'] as String?)?.trim() ?? '',
    );
  }

  Map<String, Object?> toMap() => {
    if (uid != null && uid!.isNotEmpty) 'uid': uid,
    'name': name.trim(),
  };
}

/// Times for one function (or the whole booking when there is no functions array).
class EventDayTimes {
  const EventDayTimes({this.setupStart, this.readyBy});

  final String? setupStart; // HH:mm
  final String? readyBy;

  factory EventDayTimes.fromMap(Map<String, dynamic>? data) {
    if (data == null) return const EventDayTimes();
    return EventDayTimes(
      setupStart: (data['setupStart'] as String?)?.trim(),
      readyBy: (data['readyBy'] as String?)?.trim(),
    );
  }

  Map<String, Object?> toMap() => {
    if (setupStart != null && setupStart!.isNotEmpty) 'setupStart': setupStart,
    if (readyBy != null && readyBy!.isNotEmpty) 'readyBy': readyBy,
  };

  bool get hasSetup => setupStart != null && setupStart!.isNotEmpty;
}

/// `enquiries/{id}.eventDay` — ops sheet for the booking day.
class EventDaySheet {
  const EventDaySheet({
    this.times = const EventDayTimes(),
    this.byFunction = const {},
    this.crew = const [],
    this.vehicle,
    this.venueContactName,
    this.venueContactPhone,
    this.accessNotes,
  });

  final EventDayTimes times;
  final Map<String, EventDayTimes> byFunction;
  final List<EventDayCrewMember> crew;
  final String? vehicle;
  final String? venueContactName;
  final String? venueContactPhone;
  final String? accessNotes;

  static const maxCrew = 15;
  static const maxVehicle = 60;
  static const maxVenueName = 60;
  static const maxAccessNotes = 500;

  factory EventDaySheet.fromEnquiry(Map<String, dynamic> enquiry) {
    final raw = enquiry['eventDay'];
    if (raw is! Map) return const EventDaySheet();
    final data = Map<String, dynamic>.from(raw);
    final byFn = <String, EventDayTimes>{};
    final rawBy = data['byFunction'];
    if (rawBy is Map) {
      rawBy.forEach((k, v) {
        if (v is Map) {
          byFn[k.toString()] = EventDayTimes.fromMap(Map<String, dynamic>.from(v));
        }
      });
    }
    final crewRaw = data['crew'];
    final crew = <EventDayCrewMember>[];
    if (crewRaw is List) {
      for (final e in crewRaw) {
        if (e is Map) {
          final m = EventDayCrewMember.fromMap(Map<String, dynamic>.from(e));
          if (m.name.isNotEmpty) crew.add(m);
        } else if (e is String && e.trim().isNotEmpty) {
          crew.add(EventDayCrewMember(name: e.trim()));
        }
      }
    }
    return EventDaySheet(
      times: EventDayTimes.fromMap(data),
      byFunction: byFn,
      crew: crew.take(maxCrew).toList(),
      vehicle: (data['vehicle'] as String?)?.trim(),
      venueContactName: (data['venueContactName'] as String?)?.trim(),
      venueContactPhone: (data['venueContactPhone'] as String?)?.trim(),
      accessNotes: (data['accessNotes'] as String?)?.trim(),
    );
  }

  EventDayTimes timesFor(String? functionId) {
    if (functionId != null && byFunction.containsKey(functionId)) {
      return byFunction[functionId]!;
    }
    return times;
  }

  Map<String, Object?> toMap() {
    final byFn = <String, Object?>{};
    byFunction.forEach((k, v) {
      final m = v.toMap();
      if (m.isNotEmpty) byFn[k] = m;
    });
    return {
      ...times.toMap(),
      if (byFn.isNotEmpty) 'byFunction': byFn,
      if (crew.isNotEmpty) 'crew': crew.map((e) => e.toMap()).toList(),
      if (vehicle != null && vehicle!.isNotEmpty)
        'vehicle': vehicle!.length > maxVehicle ? vehicle!.substring(0, maxVehicle) : vehicle,
      if (venueContactName != null && venueContactName!.isNotEmpty)
        'venueContactName': venueContactName!.length > maxVenueName
            ? venueContactName!.substring(0, maxVenueName)
            : venueContactName,
      if (venueContactPhone != null && venueContactPhone!.isNotEmpty)
        'venueContactPhone': venueContactPhone,
      if (accessNotes != null && accessNotes!.isNotEmpty)
        'accessNotes': accessNotes!.length > maxAccessNotes
            ? accessNotes!.substring(0, maxAccessNotes)
            : accessNotes,
    };
  }
}

/// Pure WhatsApp / share body for the event-day sheet (never includes money).
String buildEventDayShareText({
  required String eventTypeLabel,
  required String customerName,
  required String dateLabel,
  required EventDayTimes times,
  String? locationLabel,
  String? mapsUrl,
  required EventDaySheet sheet,
  required List<({String name, int qty, bool done, bool skipped})> checklist,
}) {
  final buf = StringBuffer();
  buf.writeln('*$eventTypeLabel — $customerName*');
  final setup = times.setupStart ?? '—';
  final ready = times.readyBy ?? '—';
  buf.writeln('📅 $dateLabel  ⏰ Setup $setup · Ready by $ready');
  final loc = locationLabel?.trim();
  if (loc != null && loc.isNotEmpty) {
    buf.write('📍 $loc');
    if (mapsUrl != null && mapsUrl.isNotEmpty) buf.write('  $mapsUrl');
    buf.writeln();
  }
  final crewNames = sheet.crew.map((c) => c.name).where((n) => n.isNotEmpty).join(', ');
  if (crewNames.isNotEmpty || (sheet.vehicle != null && sheet.vehicle!.isNotEmpty)) {
    buf.write('👥 Crew: ${crewNames.isEmpty ? '—' : crewNames}');
    if (sheet.vehicle != null && sheet.vehicle!.isNotEmpty) {
      buf.write('   🚐 ${sheet.vehicle}');
    }
    buf.writeln();
  }
  final vName = sheet.venueContactName?.trim() ?? '';
  final vPhone = sheet.venueContactPhone?.trim() ?? '';
  if (vName.isNotEmpty || vPhone.isNotEmpty) {
    buf.writeln('☎️ Venue: ${[vName, vPhone].where((s) => s.isNotEmpty).join(' ')}');
  }
  final notes = sheet.accessNotes?.trim() ?? '';
  if (notes.isNotEmpty) buf.writeln('📝 $notes');

  final visible = checklist.where((c) => !c.skipped).toList();
  if (visible.isNotEmpty) {
    buf.writeln();
    final done = visible.where((c) => c.done).length;
    buf.writeln('*Checklist* ($done/${visible.length})');
    for (final c in visible) {
      final mark = c.done ? '☑' : '☐';
      final qty = c.qty > 1 ? ' ×${c.qty}' : '';
      buf.writeln('$mark ${c.name}$qty');
    }
  }
  return buf.toString().trimRight();
}

/// Format setup time for dashboard chip, e.g. "Setup 2:00 PM".
String? setupChipLabel(EventDaySheet sheet, {String? functionId}) {
  final t = sheet.timesFor(functionId).setupStart;
  if (t == null || t.isEmpty) return null;
  final parts = t.split(':');
  if (parts.length < 2) return 'Setup $t';
  final h = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  if (h == null || m == null) return 'Setup $t';
  final dt = DateTime(2000, 1, 1, h, m);
  final hour = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
  final ampm = dt.hour >= 12 ? 'PM' : 'AM';
  final mm = dt.minute.toString().padLeft(2, '0');
  return 'Setup $hour:$mm $ampm';
}

String? normalizeEventDayPhone(String? raw) {
  final n = normalizePhone(raw);
  return n.isEmpty ? null : n;
}
