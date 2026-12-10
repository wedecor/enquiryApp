/// Pure helpers for the edit-enquiry flow, moved out of
/// `EnquiryFormScreen._updateEnquiry` so the screen holds layout, not logic:
/// audit/history helpers plus the "save only what changed" diff
/// ([enquiryEditDiff], [enquiryEditConflicts], [enquiryEditWriteFields]).
library;

import 'package:cloud_firestore/cloud_firestore.dart';

import '../../../core/constants/status_vocabulary.dart';
import '../../../core/utils/enquiry_fields.dart';
import 'enquiry_location.dart';
import 'event_functions.dart';

/// Confirmation text shown before saving a change to total cost / advance paid.
String buildFinancialChangeMessage({
  required num? oldTotalCost,
  required double? newTotalCost,
  required num? oldAdvancePaid,
  required double? newAdvancePaid,
  // Optional extra fields (omitted = not tracked by this caller).
  DateTime? newEventDate,
  String? eventTypeValue,
  int? newGuestCount,
  String? newBudgetRange,
  String? newCustomerEmail,
  String? newNotes,
  String? sourceValue,
  Map<String, Object?>? quoteFields,
  int? oldImageCount,
  int? newImageCount,
}) {
  final costChanged = oldTotalCost != newTotalCost;
  final advanceChanged = oldAdvancePaid != newAdvancePaid;

  String message = 'You are about to update financial information:\n\n';
  if (costChanged) {
    final oldCostStr = oldTotalCost != null ? '₹${oldTotalCost.toStringAsFixed(0)}' : 'Not set';
    final newCostStr = newTotalCost != null ? '₹${newTotalCost.toStringAsFixed(0)}' : 'Not set';
    message += '• Total Cost: $oldCostStr → $newCostStr\n';
  }
  if (advanceChanged) {
    final oldAdvanceStr = oldAdvancePaid != null
        ? '₹${oldAdvancePaid.toStringAsFixed(0)}'
        : 'Not set';
    final newAdvanceStr = newAdvancePaid != null
        ? '₹${newAdvancePaid.toStringAsFixed(0)}'
        : 'Not set';
    message += '• Advance Paid: $oldAdvanceStr → $newAdvanceStr\n';
  }
  message += '\nContinue with this change?';
  return message;
}

/// Field-level audit entries (`{field: {old_value, new_value}}`) for an edit.
/// Stores VALUES, not labels, exactly as before the extraction.
Map<String, Map<String, dynamic>> buildEnquiryAuditChanges({
  required Map<String, dynamic> oldEnquiryData,
  required String statusValue,
  required String? assignedTo,
  required String? priorityValue,
  required String? paymentStatusValue,
  required String newCustomerName,
  required String newCustomerPhone,
  required String newEventLocation,
  required num? oldTotalCost,
  required double? newTotalCost,
  required num? oldAdvancePaid,
  required double? newAdvancePaid,
  // Optional extra fields (omitted = not tracked by this caller).
  DateTime? newEventDate,
  String? eventTypeValue,
  int? newGuestCount,
  String? newBudgetRange,
  String? newCustomerEmail,
  String? newNotes,
  String? sourceValue,
  Map<String, Object?>? quoteFields,
  int? oldImageCount,
  int? newImageCount,
}) {
  final changes = <String, Map<String, dynamic>>{};

  // Track status change (store canonical VALUES, not labels). A legacy alias
  // that resolves to the same canonical status is not a change.
  final oldRaw = oldEnquiryData['statusValue'] as String?;
  final oldStatusValue = EnquiryStatus.canonicalValue(oldRaw) ?? oldRaw ?? 'new';
  if (oldStatusValue != (EnquiryStatus.canonicalValue(statusValue) ?? statusValue)) {
    changes['statusValue'] = {'old_value': oldStatusValue, 'new_value': statusValue};
  }

  // Track assignment change
  final oldAssignedTo = oldEnquiryData['assignedTo'] as String?;
  if (oldAssignedTo != assignedTo) {
    changes['assignedTo'] = {
      'old_value': oldAssignedTo, // null = previously unassigned; display layer shows "Unassigned"
      'new_value': assignedTo, // null = clearing the assignment
    };
  }

  // Track priority change
  final oldPriorityValue = oldEnquiryData['priorityValue'] ?? oldEnquiryData['priority'];
  if (oldPriorityValue != priorityValue) {
    changes['priority'] = {
      'old_value': oldPriorityValue ?? 'Not Set',
      'new_value': priorityValue ?? 'Not Set',
    };
  }

  // Track payment status change
  final oldPaymentStatusValue =
      oldEnquiryData['paymentStatusValue'] ?? oldEnquiryData['paymentStatus'];
  if (oldPaymentStatusValue != paymentStatusValue) {
    changes['paymentStatus'] = {
      'old_value': oldPaymentStatusValue ?? 'Not Set',
      'new_value': paymentStatusValue ?? 'Not Set',
    };
  }

  // Track customer name change
  final oldCustomerName = oldEnquiryData['customerName'] as String? ?? '';
  if (oldCustomerName != newCustomerName) {
    changes['customerName'] = {
      'old_value': oldCustomerName.isEmpty ? 'Not Set' : oldCustomerName,
      'new_value': newCustomerName.isEmpty ? 'Not Set' : newCustomerName,
    };
  }

  // Track customer phone change
  final oldCustomerPhone = oldEnquiryData['customerPhone'] as String? ?? '';
  if (oldCustomerPhone != newCustomerPhone) {
    changes['customerPhone'] = {
      'old_value': oldCustomerPhone.isEmpty ? 'Not Set' : oldCustomerPhone,
      'new_value': newCustomerPhone.isEmpty ? 'Not Set' : newCustomerPhone,
    };
  }

  // Track event location change
  final oldEventLocation = oldEnquiryData['eventLocation'] as String? ?? '';
  if (oldEventLocation != newEventLocation) {
    changes['eventLocation'] = {
      'old_value': oldEventLocation.isEmpty ? 'Not Set' : oldEventLocation,
      'new_value': newEventLocation.isEmpty ? 'Not Set' : newEventLocation,
    };
  }

  // Track total cost change
  if (oldTotalCost != newTotalCost) {
    changes['totalCost'] = {'old_value': oldTotalCost ?? 0, 'new_value': newTotalCost ?? 0};
  }

  // Track advance paid change
  if (oldAdvancePaid != newAdvancePaid) {
    changes['advancePaid'] = {'old_value': oldAdvancePaid ?? 0, 'new_value': newAdvancePaid ?? 0};
  }

  // Track event date change (calendar day; stored as Timestamp so history formats it as a date)
  if (newEventDate != null) {
    final oldEventDate = _asDateTime(oldEnquiryData['eventDate']);
    if (oldEventDate == null || !_sameDay(oldEventDate, newEventDate)) {
      changes['eventDate'] = {
        'old_value': oldEventDate != null ? Timestamp.fromDate(oldEventDate) : 'Not Set',
        'new_value': Timestamp.fromDate(newEventDate),
      };
    }
  }

  // Track event type change (VALUES, like status)
  if (eventTypeValue != null) {
    final oldEventType =
        (oldEnquiryData['eventTypeValue'] ?? oldEnquiryData['eventType']) as String?;
    if (oldEventType != eventTypeValue) {
      changes['eventType'] = {'old_value': oldEventType ?? 'Not Set', 'new_value': eventTypeValue};
    }
  }

  // Track guest count change (null = cleared / not set)
  final oldGuestRaw = oldEnquiryData['guestCount'];
  final oldGuestCount = oldGuestRaw is num
      ? oldGuestRaw.toInt()
      : int.tryParse('${oldGuestRaw ?? ''}');
  final guestTracked = newGuestCount != null || oldGuestCount != null;
  if (guestTracked &&
      oldGuestCount != newGuestCount &&
      !(newGuestCount == null && oldGuestCount == 0)) {
    changes['guestCount'] = {
      'old_value': oldGuestCount ?? 'Not Set',
      'new_value': newGuestCount ?? 'Not Set',
    };
  }

  _trackText(changes, oldEnquiryData, 'budgetRange', newBudgetRange);
  if (newCustomerEmail != null) {
    final oldEmail = (oldEnquiryData['customerEmail'] as String? ?? '').trim().toLowerCase();
    final newEmail = newCustomerEmail.trim().toLowerCase();
    if (oldEmail != newEmail) {
      changes['customerEmail'] = {
        'old_value': oldEmail.isEmpty ? 'Not Set' : oldEmail,
        'new_value': newEmail.isEmpty ? 'Not Set' : newEmail,
      };
    }
  }

  // Track notes change (notes, falling back to legacy description)
  if (newNotes != null) {
    final oldNotesRaw = oldEnquiryData['notes'] as String?;
    final oldNotes = (oldNotesRaw != null && oldNotesRaw.trim().isNotEmpty)
        ? oldNotesRaw.trim()
        : (oldEnquiryData['description'] as String? ?? '').trim();
    final notes = newNotes.trim();
    if (oldNotes != notes) {
      changes['notes'] = {
        'old_value': oldNotes.isEmpty ? 'Not Set' : oldNotes,
        'new_value': notes.isEmpty ? 'Not Set' : notes,
      };
    }
  }

  // Track source change (VALUES)
  if (sourceValue != null) {
    final oldSource = (oldEnquiryData['sourceValue'] ?? oldEnquiryData['source']) as String?;
    if (oldSource != sourceValue) {
      changes['source'] = {'old_value': oldSource ?? 'Not Set', 'new_value': sourceValue};
    }
  }

  // Track quote changes — [quoteFields] holds only the quote fields that differ.
  if (quoteFields != null) {
    if (quoteFields.containsKey('quotedAmount')) {
      changes['quotedAmount'] = {
        'old_value': oldEnquiryData['quotedAmount'] ?? 0,
        'new_value': quoteFields['quotedAmount'] ?? 0,
      };
    }
    if (quoteFields.containsKey('quotedAt')) {
      changes['quotedAt'] = {
        'old_value': oldEnquiryData['quotedAt'] ?? 'Not Set',
        'new_value': quoteFields['quotedAt'] ?? 'Not Set',
      };
    }
  }

  // Track reference images as a count change
  if (oldImageCount != null && newImageCount != null && oldImageCount != newImageCount) {
    changes['images'] = {'old_value': oldImageCount, 'new_value': newImageCount};
  }

  return changes;
}

void _trackText(
  Map<String, Map<String, dynamic>> changes,
  Map<String, dynamic> oldData,
  String field,
  String? newValue,
) {
  if (newValue == null) return;
  final oldValue = (oldData[field] as String? ?? '').trim();
  final value = newValue.trim();
  if (oldValue != value) {
    changes[field] = {
      'old_value': oldValue.isEmpty ? 'Not Set' : oldValue,
      'new_value': value.isEmpty ? 'Not Set' : value,
    };
  }
}

DateTime? _asDateTime(Object? value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  return null;
}

bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

// ---------------------------------------------------------------------------
// Edit diff: "save only what changed"
// ---------------------------------------------------------------------------

/// Comparable snapshot of the editable enquiry fields (see [EnquiryEditField]).
///
/// Built by [enquiryEditValues] (from the form) or [enquiryEditValuesFromData]
/// (from a Firestore document), so both sides are normalized the same way:
/// text is trimmed (empty = `null`), email lower-cased, dates are `yyyy-MM-dd`
/// calendar days, money is `double?`, functions are one canonical sorted string
/// (null for a plain single event) and images are a list of URLs.
typedef EnquiryEditValues = Map<String, Object?>;

/// Keys of an [EnquiryEditValues] snapshot.
abstract final class EnquiryEditField {
  static const String name = 'name';
  static const String email = 'email';
  static const String phone = 'phone';
  static const String whatsapp = 'whatsapp';
  static const String eventType = 'eventType';
  static const String eventDate = 'eventDate';
  static const String functions = 'functions';
  static const String location = 'location';
  static const String place = 'place';
  static const String guests = 'guests';
  static const String budget = 'budget';
  static const String notes = 'notes';
  static const String source = 'source';
  static const String priority = 'priority';
  static const String images = 'images';
  static const String totalCost = 'totalCost';
  static const String advancePaid = 'advancePaid';

  /// Quoted amount + quoted-at, kept or overwritten together.
  static const String quote = 'quote';
}

/// Every field, in the order they are listed to the user.
const List<String> enquiryEditFieldOrder = [
  EnquiryEditField.name,
  EnquiryEditField.phone,
  EnquiryEditField.email,
  EnquiryEditField.whatsapp,
  EnquiryEditField.eventType,
  EnquiryEditField.eventDate,
  EnquiryEditField.functions,
  EnquiryEditField.location,
  EnquiryEditField.place,
  EnquiryEditField.guests,
  EnquiryEditField.budget,
  EnquiryEditField.notes,
  EnquiryEditField.source,
  EnquiryEditField.priority,
  EnquiryEditField.images,
  EnquiryEditField.totalCost,
  EnquiryEditField.advancePaid,
  EnquiryEditField.quote,
];

/// The event itself. These travel together when the booking has a `functions`
/// array (the array mirrors type / date / location), so they are kept or
/// overwritten as one unit there.
const Set<String> enquiryEventFieldKeys = {
  EnquiryEditField.eventType,
  EnquiryEditField.eventDate,
  EnquiryEditField.functions,
  EnquiryEditField.location,
  EnquiryEditField.place,
};

const Map<String, String> _editFieldLabels = {
  EnquiryEditField.name: 'Name',
  EnquiryEditField.phone: 'Phone',
  EnquiryEditField.email: 'Email',
  EnquiryEditField.whatsapp: 'WhatsApp',
  EnquiryEditField.eventType: 'Event type',
  EnquiryEditField.eventDate: 'Event date',
  EnquiryEditField.functions: 'Functions',
  EnquiryEditField.location: 'Location',
  EnquiryEditField.place: 'Location',
  EnquiryEditField.guests: 'Guest count',
  EnquiryEditField.budget: 'Budget',
  EnquiryEditField.notes: 'Notes',
  EnquiryEditField.source: 'Source',
  EnquiryEditField.priority: 'Priority',
  EnquiryEditField.images: 'Images',
  EnquiryEditField.totalCost: 'Total cost',
  EnquiryEditField.advancePaid: 'Advance paid',
  EnquiryEditField.quote: 'Quote',
};

/// Readable, de-duplicated labels for [fields] ("Location" once for text + place).
List<String> enquiryEditFieldLabels(Iterable<String> fields) {
  final wanted = fields.toSet();
  final labels = <String>[];
  for (final key in enquiryEditFieldOrder) {
    if (!wanted.contains(key)) continue;
    final label = _editFieldLabels[key] ?? key;
    if (!labels.contains(label)) labels.add(label);
  }
  return labels;
}

/// Canonical, label-free text of the stored `functions` array; null for a plain
/// single event (no array needed, the top-level fields carry it).
String? enquiryFunctionsKey(List<EventFunction>? functions) {
  if (functions == null || functions.isEmpty || !needsFunctionArray(functions)) return null;
  return sortEventFunctions(functions)
      .map(
        (f) => [
          f.id,
          f.eventType,
          _dayKey(f.day),
          f.time?.trim() ?? '',
          f.location?.trim() ?? '',
          f.locationArea?.trim() ?? '',
          f.locationPlaceId?.trim() ?? '',
          f.locationAddress?.trim() ?? '',
          f.notes?.trim() ?? '',
        ].join('\u241f'),
      )
      .join('\u241e');
}

/// Normalized snapshot from raw values (the form's current state).
EnquiryEditValues enquiryEditValues({
  String? name,
  String? email,
  String? phone,
  String? whatsapp,
  String? eventType,
  DateTime? eventDate,
  List<EventFunction>? functions,
  String? location,
  EnquiryPlace? place,
  int? guests,
  String? budget,
  String? notes,
  String? source,
  String? priority,
  List<String> images = const [],
  double? totalCost,
  double? advancePaid,
  double? quotedAmount,
  DateTime? quotedAt,
}) {
  return {
    EnquiryEditField.name: _text(name),
    EnquiryEditField.email: _text(email)?.toLowerCase(),
    EnquiryEditField.phone: _text(phone),
    EnquiryEditField.whatsapp: _text(whatsapp),
    EnquiryEditField.eventType: _text(eventType),
    EnquiryEditField.eventDate: eventDate == null ? null : _dayKey(eventDate),
    EnquiryEditField.functions: enquiryFunctionsKey(functions),
    EnquiryEditField.location: _text(location),
    EnquiryEditField.place: _placeKey(place),
    EnquiryEditField.guests: guests,
    EnquiryEditField.budget: _text(budget),
    EnquiryEditField.notes: _text(notes),
    EnquiryEditField.source: _text(source),
    EnquiryEditField.priority: _text(priority),
    EnquiryEditField.images: List<String>.unmodifiable(images),
    EnquiryEditField.totalCost: totalCost,
    EnquiryEditField.advancePaid: advancePaid,
    EnquiryEditField.quote: _quoteKey(quotedAmount, quotedAt),
  };
}

/// Source an enquiry gets in the form when it has none stored.
const String kEnquiryEditDefaultSource = 'instagram';

/// Snapshot of a stored enquiry (money merged in, as `getEnquiryWithFinancials`
/// returns it). Mirrors how the edit form hydrates its controllers, so an
/// untouched form diffs as unchanged.
EnquiryEditValues enquiryEditValuesFromData(Map<String, dynamic> data) {
  final guestRaw = data['guestCount'];
  final source = _text(data['sourceValue'] ?? data['source']) ?? kEnquiryEditDefaultSource;
  final rawImages = data['images'];
  final functions = functionsOf(data);
  return enquiryEditValues(
    name: data['customerName'] as String?,
    email: data['customerEmail'] as String?,
    phone: data['customerPhone'] as String?,
    whatsapp: data['whatsappNumber'] as String?,
    eventType: (data['eventTypeValue'] ?? data['eventType']) as String?,
    eventDate: _asDateTime(data['eventDate']),
    functions: functions,
    location: data['eventLocation'] as String?,
    place: EnquiryPlace.fromData(data),
    guests: guestRaw is num ? guestRaw.toInt() : int.tryParse('${guestRaw ?? ''}'),
    budget: data['budgetRange'] as String?,
    notes: enquiryNotesFrom(data),
    source: source,
    priority: (data['priorityValue'] ?? data['priority']) as String?,
    images: rawImages is List
        ? [
            for (final e in rawImages)
              if (e.toString().isNotEmpty) e.toString(),
          ]
        : const [],
    totalCost: _asDouble(data['totalCost']),
    advancePaid: _asDouble(data['advancePaid']),
    quotedAmount: _asDouble(data['quotedAmount']),
    quotedAt: _asDateTime(data['quotedAt']),
  );
}

/// Fields whose value differs between [initial] and [current], with the
/// [current] value. Empty = nothing changed.
Map<String, Object?> enquiryEditDiff(EnquiryEditValues initial, EnquiryEditValues current) {
  final keys = <String>{...initial.keys, ...current.keys};
  return {
    for (final key in keys)
      if (!_sameValue(initial[key], current[key])) key: current[key],
  };
}

/// True when the document's `updatedAt` moved since the form opened.
bool enquiryServerMovedSince(Object? initialUpdatedAt, Object? serverUpdatedAt) {
  final a = _asDateTime(initialUpdatedAt);
  final b = _asDateTime(serverUpdatedAt);
  if (a == null && b == null) return false;
  return a != b;
}

bool _hasFunctionArray(List<EnquiryEditValues> all) =>
    all.any((v) => v[EnquiryEditField.functions] != null);

/// Fields the user changed that someone else ALSO changed on the server to a
/// different value (so a silent merge would lose one of them).
///
/// [serverMoved] = `updatedAt` moved since open; false means no conflicts.
/// Images never conflict (they are merged). When the booking has a `functions`
/// array, the event fields (type / date / location / functions) conflict as a unit.
List<String> enquiryEditConflicts({
  required EnquiryEditValues initial,
  required EnquiryEditValues current,
  required EnquiryEditValues server,
  bool serverMoved = true,
}) {
  if (!serverMoved) return const [];
  final mine = enquiryEditDiff(initial, current);
  final theirs = enquiryEditDiff(initial, server);
  final conflicts = <String>{
    for (final key in enquiryEditFieldOrder)
      if (key != EnquiryEditField.images &&
          mine.containsKey(key) &&
          theirs.containsKey(key) &&
          !_sameValue(current[key], server[key]))
        key,
  };
  if (_hasFunctionArray([initial, current, server]) &&
      mine.keys.any(enquiryEventFieldKeys.contains) &&
      theirs.keys.any(enquiryEventFieldKeys.contains) &&
      enquiryEventFieldKeys.any((k) => !_sameValue(current[k], server[k]))) {
    conflicts.addAll(theirs.keys.where(enquiryEventFieldKeys.contains));
  }
  return [
    for (final key in enquiryEditFieldOrder)
      if (conflicts.contains(key)) key,
  ];
}

/// Fields to write: the ones the user changed (vs [initial]) whose value is not
/// already on the [server]. Non-overlapping server changes are untouched, so they
/// merge silently. With [keepTheirs] the [enquiryEditConflicts] are left out too
/// (the whole event group when one of its fields conflicts); false = overwrite.
Set<String> enquiryEditWriteFields({
  required EnquiryEditValues initial,
  required EnquiryEditValues current,
  required EnquiryEditValues server,
  bool serverMoved = true,
  bool keepTheirs = true,
}) {
  final mine = enquiryEditDiff(initial, current);
  final write = <String>{
    for (final key in mine.keys)
      if (!_sameValue(current[key], server[key])) key,
  };
  if (keepTheirs) {
    final conflicts = enquiryEditConflicts(
      initial: initial,
      current: current,
      server: server,
      serverMoved: serverMoved,
    );
    write.removeAll(conflicts);
    if (conflicts.any(enquiryEventFieldKeys.contains)) write.removeAll(enquiryEventFieldKeys);
  }
  // The functions array mirrors type / date / location: write the event as a unit.
  if (_hasFunctionArray([initial, current, server]) && write.any(enquiryEventFieldKeys.contains)) {
    write.addAll(enquiryEventFieldKeys);
  }
  return write;
}

/// Edit-field each audit entry belongs to; entries not listed (status, assignee,
/// money, quote, lost reason) are decided elsewhere and always kept.
const Map<String, String> _auditKeyToEditField = {
  'customerName': EnquiryEditField.name,
  'customerPhone': EnquiryEditField.phone,
  'customerEmail': EnquiryEditField.email,
  'eventLocation': EnquiryEditField.location,
  'eventDate': EnquiryEditField.eventDate,
  'eventType': EnquiryEditField.eventType,
  'guestCount': EnquiryEditField.guests,
  'budgetRange': EnquiryEditField.budget,
  'notes': EnquiryEditField.notes,
  'source': EnquiryEditField.source,
  'priority': EnquiryEditField.priority,
  'images': EnquiryEditField.images,
};

/// History entries only for fields in [written]; the rest of [changes] is kept.
Map<String, Map<String, dynamic>> filterEnquiryAuditChanges(
  Map<String, Map<String, dynamic>> changes,
  Set<String> written,
) {
  return {
    for (final entry in changes.entries)
      if (!_auditKeyToEditField.containsKey(entry.key) ||
          written.contains(_auditKeyToEditField[entry.key]))
        entry.key: entry.value,
  };
}

String? _text(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

String _dayKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

String? _placeKey(EnquiryPlace? place) {
  if (place == null) return null;
  return [
    place.placeId,
    place.address?.trim() ?? '',
    place.lat?.toString() ?? '',
    place.lng?.toString() ?? '',
    place.area?.trim() ?? '',
    place.city?.trim() ?? '',
  ].join('\u241f');
}

String? _quoteKey(double? amount, DateTime? at) {
  if (amount == null && at == null) return null;
  return '${amount ?? ''}|${at?.millisecondsSinceEpoch ?? ''}';
}

double? _asDouble(Object? value) => value is num ? value.toDouble() : null;

bool _sameValue(Object? a, Object? b) {
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
  return a == b;
}
