import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/dashboard/presentation/widgets/dashboard_enquiry_utils.dart';
import 'package:we_decor_enquiries/features/enquiries/data/follow_up_service.dart';
import 'package:we_decor_enquiries/features/enquiries/domain/follow_up.dart';

void main() {
  final now = DateTime.parse('2026-11-07T12:00:00+05:30');

  Map<String, dynamic> hydrate(Map<String, dynamic> raw) {
    final out = Map<String, dynamic>.from(raw);
    for (final key in [
      'eventDate',
      'lastContactAt',
      'lastReminderSentAt',
      'followUpDueAt',
      'pastEventReviewAt',
      'createdAt',
      'approvedAt',
    ]) {
      final v = out[key];
      if (v is String) out[key] = Timestamp.fromDate(DateTime.parse(v));
    }
    final functions = out['functions'];
    if (functions is List) {
      out['functions'] = [
        for (final f in functions)
          {
            ...Map<String, dynamic>.from(f as Map),
            if (f['date'] is String)
              'date': Timestamp.fromDate(DateTime.parse(f['date'] as String)),
          },
      ];
    }
    return out;
  }

  group('follow-up constants', () {
    test('match TypeScript FOLLOW_UP_WINDOW_DAYS / QUIET_HOURS', () {
      expect(kFollowUpWindowDays, 10);
      expect(kFollowUpQuietHours, 48);
    });
  });

  group('FollowUpInfo.stateAt', () {
    Map<String, dynamic> tracked({
      String status = 'in_talks',
      DateTime? dueAt,
      String reason = 'auto',
      int seq = 2,
    }) => {
      'statusValue': status,
      'followUpSeq': seq,
      'followUpDueAt': dueAt == null ? null : Timestamp.fromDate(dueAt),
      'followUpReason': reason,
    };

    test('scheduled → due → overdue after 24 h', () {
      final due = DateTime(2026, 11, 7, 10);
      final info = FollowUpInfo.fromData(tracked(dueAt: due));
      expect(info.stateAt(due.subtract(const Duration(minutes: 1))), FollowUpState.scheduled);
      expect(info.stateAt(due), FollowUpState.due);
      expect(info.stateAt(due.add(const Duration(hours: 23))), FollowUpState.due);
      expect(info.stateAt(due.add(const Duration(hours: 24))), FollowUpState.overdue);
    });

    test('no due time → none; legacy docs are not tracked', () {
      expect(FollowUpInfo.fromData(tracked()).stateAt(now), FollowUpState.none);
      expect(FollowUpInfo.fromData({'statusValue': 'in_talks'}).tracked, isFalse);
    });
  });

  group('isFollowUpDue — shared fixture matrix', () {
    late final Map<String, dynamic> fixture;
    late final DateTime fixtureNow;

    setUpAll(() {
      final path = File('test/fixtures/follow_up_cases.json');
      fixture = jsonDecode(path.readAsStringSync()) as Map<String, dynamic>;
      fixtureNow = DateTime.parse(fixture['now'] as String);
    });

    test('every fixture case matches expectDue / expectPush', () {
      final cases = fixture['cases'] as List<dynamic>;
      for (final raw in cases) {
        final c = raw as Map<String, dynamic>;
        final data = hydrate(Map<String, dynamic>.from(c['data'] as Map));
        final id = c['id'] as String;
        expect(isFollowUpDue(data, fixtureNow), c['expectDue'] as bool, reason: '$id tab');
        expect(
          isFollowUpDue(data, fixtureNow, includePastEvent: false),
          c['expectPush'] as bool,
          reason: '$id push',
        );
      }
    });

    test('shouldShowReminder aliases isFollowUpDue', () {
      final data = hydrate({'statusValue': 'in_talks', 'eventDate': '2026-11-12T00:00:00+05:30'});
      expect(shouldShowReminder(data, fixtureNow), isFollowUpDue(data, fixtureNow));
    });
  });

  group('FollowUpService field sets (must match firestore.rules)', () {
    test('completion clears the due time and the sent stage, attributed to the user', () {
      final f = FollowUpService.completionFields('staff1');
      expect(f['followUpDueAt'], isNull);
      expect(f['followUpNotifiedStage'], isNull);
      expect(f['followUpLastCompletedBy'], 'staff1');
      expect(f['followUpSeq'], isA<FieldValue>());
      expect(f['followUpLastCompletedAt'], isA<FieldValue>());
    });

    test('reschedule sets a callback by the user and caps the note', () {
      final f = FollowUpService.rescheduleFields(
        userId: 'staff1',
        dueAt: DateTime(2026, 11, 9, 18, 30),
        note: '  ${'x' * 400}  ',
      );
      expect(f['followUpReason'], 'callback');
      expect(f['followUpScheduledBy'], 'staff1');
      expect(f['followUpNotifiedStage'], isNull);
      expect((f['followUpNote'] as String).length, FollowUpService.maxNoteLength);
      expect((f['followUpDueAt'] as Timestamp).toDate(), DateTime(2026, 11, 9, 18, 30));
      expect(f.containsKey('followUpLastCompletedAt'), isFalse);
    });

    test('blank notes are stored as null', () {
      expect(FollowUpService.cleanNote('   '), isNull);
      expect(FollowUpService.cleanNote(null), isNull);
    });
  });
}
