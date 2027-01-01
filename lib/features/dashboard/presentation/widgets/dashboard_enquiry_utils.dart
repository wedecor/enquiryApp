import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../../../core/constants/status_vocabulary.dart';
import '../../../../core/utils/color_parsing.dart';
import '../../../../core/utils/phone_normalizer.dart';
import '../../../enquiries/domain/event_functions.dart';
import '../../../reengagement/domain/occasion_reminder.dart';

/// Inclusive IST calendar-day window for auto follow-up (today .. today+N).
/// Must match `FOLLOW_UP_WINDOW_DAYS` in `functions/src/followUpsLogic.ts`.
const int kFollowUpWindowDays = 10;

/// Hours after last contact / follow-up WhatsApp before the enquiry is due again.
/// Must match `FOLLOW_UP_QUIET_HOURS` in `functions/src/followUpsLogic.ts`.
const int kFollowUpQuietHours = 48;

/// Weekly cadence for New / In Talks events more than [kFollowUpWindowDays] away.
/// Must match `FOLLOW_UP_FAR_CADENCE_DAYS` in `functions/src/followUpsLogic.ts`.
const int kFollowUpFarCadenceDays = 7;

/// Inclusive IST day window before first function for pre-event confirm.
/// Must match `PRE_EVENT_CONFIRM_MIN/MAX_DAYS` in `functions/src/followUpsLogic.ts`.
const int kPreEventConfirmMinDays = 1;
const int kPreEventConfirmMaxDays = 2;

@Deprecated('Use kFollowUpWindowDays')
const int kFollowUpLeadDays = kFollowUpWindowDays;

DateTime? parseEnquiryDateTime(dynamic value) {
  if (value == null) return null;
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
  return null;
}

Color? parseDashboardColor(String? input) => parseDropdownColor(input);

Color? colorFromDynamic(dynamic value) {
  if (value == null) return null;
  if (value is Color) return value;
  if (value is int) {
    final normalized = value <= 0xFFFFFF ? 0xFF000000 | value : value;
    return Color(normalized);
  }
  if (value is String) {
    return parseDashboardColor(value);
  }
  return null;
}

int compareByCreatedDate(QueryDocumentSnapshot<Object?> a, QueryDocumentSnapshot<Object?> b) {
  final aData = a.data() as Map<String, dynamic>;
  final bData = b.data() as Map<String, dynamic>;

  final aCreated =
      parseEnquiryDateTime(aData['createdAt']) ?? DateTime.fromMillisecondsSinceEpoch(0);
  final bCreated =
      parseEnquiryDateTime(bData['createdAt']) ?? DateTime.fromMillisecondsSinceEpoch(0);

  return aCreated.compareTo(bCreated);
}

int compareByEventDate(QueryDocumentSnapshot<Object?> a, QueryDocumentSnapshot<Object?> b) {
  final aData = a.data() as Map<String, dynamic>;
  final bData = b.data() as Map<String, dynamic>;

  // Multi-function bookings sort by their next upcoming function.
  final now = DateTime.now();
  final aEvent = listSortDateOf(aData, now);
  final bEvent = listSortDateOf(bData, now);

  if (aEvent != null && bEvent != null) {
    return aEvent.compareTo(bEvent);
  }

  if (aEvent != null && bEvent == null) {
    return -1;
  }
  if (aEvent == null && bEvent != null) {
    return 1;
  }

  final aCreated =
      parseEnquiryDateTime(aData['createdAt']) ?? DateTime.fromMillisecondsSinceEpoch(0);
  final bCreated =
      parseEnquiryDateTime(bData['createdAt']) ?? DateTime.fromMillisecondsSinceEpoch(0);
  return aCreated.compareTo(bCreated);
}

int compareByNearestEventDate(
  QueryDocumentSnapshot<Object?> a,
  QueryDocumentSnapshot<Object?> b,
  DateTime now,
) {
  const int maxDiffMagnitude = 1 << 62;

  final aData = a.data() as Map<String, dynamic>;
  final bData = b.data() as Map<String, dynamic>;

  // Multi-function bookings sort by their next upcoming function.
  final aEvent = listSortDateOf(aData, now);
  final bEvent = listSortDateOf(bData, now);

  final aDiff = aEvent?.difference(now);
  final bDiff = bEvent?.difference(now);

  final aIsFuture = aDiff != null && !aDiff.isNegative;
  final bIsFuture = bDiff != null && !bDiff.isNegative;

  if (aIsFuture != bIsFuture) {
    return aIsFuture ? -1 : 1;
  }

  final aMagnitude = aDiff != null ? aDiff.inMilliseconds.abs() : maxDiffMagnitude;
  final bMagnitude = bDiff != null ? bDiff.inMilliseconds.abs() : maxDiffMagnitude;

  final magnitudeComparison = aMagnitude.compareTo(bMagnitude);
  if (magnitudeComparison != 0) {
    return magnitudeComparison;
  }

  if (aEvent != null && bEvent != null) {
    final eventComparison = aEvent.compareTo(bEvent);
    if (eventComparison != 0) {
      return eventComparison;
    }
  } else if (aEvent == null && bEvent != null) {
    return 1;
  } else if (aEvent != null && bEvent == null) {
    return -1;
  }

  final aCreated =
      parseEnquiryDateTime(aData['createdAt']) ?? DateTime.fromMillisecondsSinceEpoch(0);
  final bCreated =
      parseEnquiryDateTime(bData['createdAt']) ?? DateTime.fromMillisecondsSinceEpoch(0);
  return bCreated.compareTo(aCreated);
}

/// Digit strings to try for a phone search, so the country code / trunk zero
/// doesn't matter either way: "+91 98765 43210", "0 98765 43210" and
/// "9876543210" all find a number stored as "9876543210" or "+919876543210".
/// Partial input works too ("+91 98765" also tries "98765").
Set<String> phoneSearchVariants(String digits, {String rawQuery = ''}) {
  final variants = <String>{digits};
  // Full number typed with +91 / 0091 / trunk 0: compare the stored key (last 10).
  // Foreign numbers keep their country code, so they never match on the last 10.
  if (digits.length > 10) variants.add(normalizePhone(rawQuery.isEmpty ? digits : rawQuery));
  // Partial number typed with an explicit +91 / 0091 prefix: drop the prefix.
  // (A bare "91…" isn't stripped — Indian mobiles can start with 91.)
  final raw = rawQuery.replaceAll(RegExp(r'\s'), '');
  if (raw.startsWith('+91') && digits.length > 2) variants.add(digits.substring(2));
  if (digits.startsWith('0091') && digits.length > 4) variants.add(digits.substring(4));
  // Trunk zero ("098765…"): mobiles never start with 0.
  if (digits.startsWith('0') && digits.length > 1) {
    variants.add(digits.replaceFirst(RegExp('^0+'), ''));
  }
  variants.remove('');
  return variants;
}

bool matchesEnquirySearchQuery(Map<String, dynamic> data, String searchQuery) {
  if (searchQuery.isEmpty) return true;

  final query = searchQuery.trim();
  final queryLower = query.toLowerCase();

  if (queryLower.isNotEmpty) {
    final lowerFields = <String>[
      (data['customerName'] as String? ?? '').toLowerCase(),
      (data['customerNameLower'] as String? ?? '').toLowerCase(),
      (data['textIndex'] as String? ?? '').toLowerCase(),
    ];
    if (lowerFields.any((field) => field.contains(queryLower))) {
      return true;
    }
  }

  final digitQuery = query.replaceAll(RegExp(r'\D'), '');
  if (digitQuery.isEmpty) {
    return false;
  }
  final digitQueries = phoneSearchVariants(digitQuery, rawQuery: query);

  bool matchesDigits(String? input) {
    if (input == null || input.isEmpty) return false;
    final cleaned = input.replaceAll(RegExp(r'\D'), '');
    return digitQueries.any(cleaned.contains);
  }

  return matchesDigits(data['customerPhone'] as String?) ||
      matchesDigits(data['whatsappNumber'] as String?) ||
      matchesDigits(data['phoneNormalized'] as String?);
}

/// IST calendar day as a UTC date at midnight (year/month/day = IST Y/M/D).
DateTime _istCalendarDay(DateTime instant) {
  final ist = IstDate.calendar(instant);
  return DateTime.utc(ist.year, ist.month, ist.day);
}

/// First function dated today or later (IST), else null. Multi-function bookings
/// use the earliest upcoming function; single-event uses `eventDate` via [functionsOf].
DateTime? earliestUpcomingFollowUpDay(Map<String, dynamic> enquiryData, DateTime now) {
  final today = _istCalendarDay(now);
  DateTime? best;
  for (final f in functionsOf(enquiryData)) {
    final day = _istCalendarDay(f.day);
    if (day.isBefore(today)) continue;
    if (best == null || day.isBefore(best)) best = day;
  }
  return best;
}

bool _isFollowUpPipelineStatus(String? statusValue) {
  final status = EnquiryStatus.fromValue(statusValue);
  return status == EnquiryStatus.newEnquiry || status == EnquiryStatus.inTalks;
}

/// False when lastContactAt, lastReminderSentAt, or followUpLastCompletedAt is
/// within [kFollowUpQuietHours].
bool isOutsideQuietWindow(Map<String, dynamic> enquiryData, DateTime now) {
  final cutoff = now.subtract(const Duration(hours: kFollowUpQuietHours));
  for (final key in ['lastContactAt', 'lastReminderSentAt', 'followUpLastCompletedAt']) {
    final at = parseEnquiryDateTime(enquiryData[key]);
    // Equal to cutoff still counts as within the quiet window.
    if (at != null && !at.isBefore(cutoff)) return false;
  }
  return true;
}

/// Approved booking due for "Confirm timing & venue" when the first function
/// is 1 or 2 IST days away. Matches `isPreEventConfirmDue` in followUpsLogic.ts.
bool isPreEventConfirmDue(Map<String, dynamic> enquiryData, DateTime now) {
  if (enquiryData['mergedInto'] != null) return false;
  if (EnquiryStatus.fromValue(enquiryData['statusValue'] as String?) != EnquiryStatus.approved) {
    return false;
  }
  if (!isOutsideQuietWindow(enquiryData, now)) return false;
  final upcoming = earliestUpcomingFollowUpDay(enquiryData, now);
  if (upcoming == null) return false;
  final days = upcoming.difference(_istCalendarDay(now)).inDays;
  if (days < kPreEventConfirmMinDays || days > kPreEventConfirmMaxDays) return false;
  final approvedAt = parseEnquiryDateTime(enquiryData['approvedAt']);
  if (approvedAt != null) {
    final approvedDaysBefore = upcoming.difference(_istCalendarDay(approvedAt)).inDays;
    if (approvedDaysBefore < kPreEventConfirmMaxDays) return false;
  }
  return true;
}

/// Shared Follow Up tab / Today counter rule. Matches
/// `isFollowUpDue` in `functions/src/followUpsLogic.ts`.
///
/// Enquiries whose every function day is before today are never due (auto-closed).
/// Approved pre-event confirm (today+2) is always included when due.
/// [includePastEvent] is ignored (kept for call-site compat).
bool isFollowUpDue(Map<String, dynamic> enquiryData, DateTime now, {bool includePastEvent = true}) {
  if (enquiryData['mergedInto'] != null) return false;

  if (isPreEventConfirmDue(enquiryData, now)) return true;

  if (!_isFollowUpPipelineStatus(enquiryData['statusValue'] as String?)) return false;

  // Every function day already passed → never due (incl. manual / callback).
  final fns = functionsOf(enquiryData);
  if (fns.isNotEmpty && earliestUpcomingFollowUpDay(enquiryData, now) == null) {
    return false;
  }

  // Open callback / manual date is checked before the 48h quiet window.
  if (isCallbackOpen(enquiryData)) {
    final dueAt = parseEnquiryDateTime(enquiryData['followUpDueAt']);
    return dueAt != null && !dueAt.isAfter(now);
  }

  if (!isOutsideQuietWindow(enquiryData, now)) return false;

  final upcoming = earliestUpcomingFollowUpDay(enquiryData, now);
  // No date decided yet (past dates returned above): the weekly cadence.
  if (upcoming == null) return _isFarOffFollowUpDue(enquiryData, now);
  final days = upcoming.difference(_istCalendarDay(now)).inDays;
  if (days >= 0 && days <= kFollowUpWindowDays) return true;
  if (days > kFollowUpWindowDays) return _isFarOffFollowUpDue(enquiryData, now);
  return false;
}

/// Latest of lastContactAt, lastReminderSentAt, and followUpLastCompletedAt;
/// otherwise createdAt.
DateTime? followUpLastTouchAt(Map<String, dynamic> enquiryData) {
  DateTime? latest;
  for (final key in ['lastContactAt', 'lastReminderSentAt', 'followUpLastCompletedAt']) {
    final at = parseEnquiryDateTime(enquiryData[key]);
    if (at != null && (latest == null || at.isAfter(latest))) latest = at;
  }
  return latest ?? parseEnquiryDateTime(enquiryData['createdAt']);
}

/// IST calendar days since the last touch, or null when no touch timestamp exists.
int? daysSinceFollowUpTouch(Map<String, dynamic> enquiryData, DateTime now) {
  final touch = followUpLastTouchAt(enquiryData);
  if (touch == null) return null;
  return _istCalendarDay(now).difference(_istCalendarDay(touch)).inDays;
}

bool _isFarOffFollowUpDue(Map<String, dynamic> enquiryData, DateTime now) {
  final days = daysSinceFollowUpTouch(enquiryData, now);
  return days != null && days >= kFollowUpFarCadenceDays;
}

/// callback/manual date with no contact or reminder at or after that time.
bool isCallbackOpen(Map<String, dynamic> enquiryData) {
  final dueAt = parseEnquiryDateTime(enquiryData['followUpDueAt']);
  final reason = enquiryData['followUpReason'] as String?;
  if (dueAt == null || (reason != 'callback' && reason != 'manual')) return false;
  for (final key in ['lastContactAt', 'lastReminderSentAt']) {
    final at = parseEnquiryDateTime(enquiryData[key]);
    if (at != null && !at.isBefore(dueAt)) return false;
  }
  return true;
}

bool _isOpenCallbackReached(Map<String, dynamic> enquiryData, DateTime now) {
  final dueAt = parseEnquiryDateTime(enquiryData['followUpDueAt']);
  return isCallbackOpen(enquiryData) && dueAt != null && !dueAt.isAfter(now);
}

/// Daily 10:00 IST push rule. Matches `isFollowUpPushDue` in followUpsLogic.ts.
bool isFollowUpPushDue(Map<String, dynamic> enquiryData, DateTime now) {
  if (!isFollowUpDue(enquiryData, now, includePastEvent: false)) return false;
  if (isPreEventConfirmDue(enquiryData, now)) return true;
  if (_isOpenCallbackReached(enquiryData, now)) return true;
  final upcoming = earliestUpcomingFollowUpDay(enquiryData, now);
  if (upcoming != null && upcoming.difference(_istCalendarDay(now)).inDays <= kFollowUpWindowDays) {
    return true;
  }
  final since = daysSinceFollowUpTouch(enquiryData, now);
  return since != null && since >= kFollowUpFarCadenceDays && since % kFollowUpFarCadenceDays == 0;
}

/// Alias kept for older call sites / tests.
bool shouldShowReminder(Map<String, dynamic> enquiryData, DateTime now) =>
    isFollowUpDue(enquiryData, now);

/// Calendar days from [now]'s IST day to [eventDate]'s IST day (0 = today, negative = past).
int eventDayOffset(DateTime eventDate, DateTime now) {
  return _istCalendarDay(eventDate).difference(_istCalendarDay(now)).inDays;
}

bool shouldShowInTalks(Map<String, dynamic> enquiryData) =>
    EnquiryStatus.isInTalks(enquiryData['statusValue'] as String?);

String formatAgeLabel(DateTime createdAt) {
  final age = DateTime.now().difference(createdAt);
  if (age.inMinutes < 1) return 'Just now';
  if (age.inMinutes < 60) return '${age.inMinutes}m old';
  if (age.inHours < 24) return '${age.inHours}h old';
  if (age.inDays < 7) return '${age.inDays}d old';
  final weeks = age.inDays ~/ 7;
  if (weeks < 5) return '${weeks}w old';
  final months = age.inDays ~/ 30;
  if (months < 12) return '${months}mo old';
  final years = age.inDays ~/ 365;
  return '${years}y old';
}

String formatDateLabel(DateTime? date) {
  if (date == null) return 'Date TBC';
  if (date.year <= 1971) return '—';
  final day = date.day.toString().padLeft(2, '0');
  final month = date.month.toString().padLeft(2, '0');
  final year = date.year.toString();
  return '$day/$month/$year';
}

String? formatEventCountdownLabel(DateTime? date) {
  if (date == null) return null;
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final eventDay = DateTime(date.year, date.month, date.day);
  final days = eventDay.difference(today).inDays;

  if (days > 1) return 'In $days days';
  if (days == 1) return 'Tomorrow';
  if (days == 0) return 'Today';
  if (days == -1) return 'Yesterday';
  return '${days.abs()} days ago';
}

String formatDateForMessage(DateTime? date) {
  if (date == null) return '';
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  final day = date.day.toString().padLeft(2, '0');
  final month = months[date.month - 1];
  final year = date.year.toString();
  return '$day $month $year';
}

String buildReminderMessage(
  String customerName,
  String eventType,
  DateTime createdAt,
  DateTime? eventDate, {
  DateTime? now,
}) {
  final clock = now ?? DateTime.now();
  final daysUntilEvent = eventDate != null ? eventDayOffset(eventDate, clock) : null;
  final first = customerName.trim().isEmpty ? '' : customerName.trim().split(RegExp(r'\s+')).first;
  final hello = first.isEmpty ? 'Hi' : 'Hi $first';
  final event = eventType.trim().isEmpty ? 'celebration' : eventType.trim().toLowerCase();

  final String urgencyMessage;
  if (daysUntilEvent == 0) {
    urgencyMessage = 'Your $event is TODAY!';
  } else if (daysUntilEvent == 1) {
    urgencyMessage = 'Your $event is TOMORROW!';
  } else if (daysUntilEvent != null && daysUntilEvent > 1) {
    urgencyMessage = 'Your $event is in $daysUntilEvent days';
  } else {
    urgencyMessage = 'Your upcoming $event needs attention';
  }

  final formattedDate = eventDate != null ? formatDateForMessage(eventDate) : '';
  final dateText = formattedDate.isNotEmpty ? ' on $formattedDate' : '';

  return '$hello, greetings from We Decor.\n\n'
      '$urgencyMessage.\n\n'
      'We\'re excited to be part of your $event$dateText and happy to help make it special.\n\n'
      'If you\'ve already booked with another vendor, please reply "not interested" so we can update our records.\n\n'
      'Otherwise reply anytime — we\'re here for any questions.\n\n'
      'Team We Decor';
}
