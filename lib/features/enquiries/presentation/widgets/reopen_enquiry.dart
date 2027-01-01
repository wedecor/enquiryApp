import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../../../core/constants/status_vocabulary.dart';
import '../../domain/event_functions.dart';

/// True when a closed or completed enquiry goes back to New / In Talks / Approved.
bool isReopening(String? fromRaw, String? toRaw) {
  final from = EnquiryStatus.fromValue(fromRaw);
  final to = EnquiryStatus.fromValue(toRaw);
  final closed = from == EnquiryStatus.completed || from?.category == StatusCategory.lost;
  return closed &&
      (to == EnquiryStatus.newEnquiry ||
          to == EnquiryStatus.inTalks ||
          to == EnquiryStatus.approved);
}

/// Every function day is before today. False when no date is set.
bool isEventOver(Map<String, dynamic> data, DateTime now) {
  final days = functionDaysOf(data);
  return days.isNotEmpty && days.last.isBefore(DateTime(now.year, now.month, now.day));
}

/// Asks for the new event date. Returns the fields to save with the status change, or
/// null when cancelled. A booking with several functions has several dates, so those
/// are changed in its Functions list first.
Future<Map<String, Object?>?> promptReopenDate(
  BuildContext context,
  Map<String, dynamic> data,
) async {
  if (functionsOf(data).length > 1) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('The event dates have passed. Change them under Functions, then reopen.'),
      ),
    );
    return null;
  }
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final picked = await showDatePicker(
    context: context,
    initialDate: today,
    firstDate: today,
    lastDate: today.add(const Duration(days: 730)),
    helpText: 'The event date has passed. Pick the new date',
  );
  return picked == null ? null : reopenDateFields(data, picked);
}

/// Event date fields for a single event moved to [day]; the one stored function (an
/// event with a time or notes) moves with it.
Map<String, Object?> reopenDateFields(Map<String, dynamic> data, DateTime day) {
  final date = Timestamp.fromDate(DateTime(day.year, day.month, day.day));
  final raw = data['functions'];
  return {
    'eventDate': date,
    if (raw is List && raw.length == 1 && raw.first is Map) ...{
      'functions': [
        {...Map<String, Object?>.from(raw.first as Map), 'date': date},
      ],
      'eventStartDate': date,
    },
  };
}
