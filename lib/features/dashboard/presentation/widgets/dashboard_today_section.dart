import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/status_vocabulary.dart';
import '../../../../core/services/firestore_service.dart';
import '../../../enquiries/domain/event_functions.dart';
import '../../../enquiries/filters/filters_controller.dart';
import '../dashboard_providers.dart';
import 'dashboard_enquiry_utils.dart';
import 'dashboard_metric_tiles.dart';

/// Summary counters (New · Follow-ups · This week) computed from live data.
/// Each counter is tappable and jumps to the matching tab / Calendar.
class DashboardTodaySection extends ConsumerWidget {
  const DashboardTodaySection({
    super.key,
    required this.isAdmin,
    required this.userId,
    this.onBucketTap,
  });

  final bool isAdmin;
  final String? userId;

  /// Optional callback so the parent can navigate to the right tab/filter.
  /// bucket: 'new' | 'reminders' | 'this_week'
  final void Function(String bucket)? onBucketTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Same shared listeners as the dashboard tabs. Lost enquiries never count
    // here, so only the active and completed slices are needed.
    final enquiriesAsync = watchRoleScopedEnquiries(
      ref,
      isAdmin: isAdmin,
      uid: userId,
      scopes: const [EnquiryScope.active, EnquiryScope.completed],
    );
    // Admins keep the all-enquiries listener; Mine filters in memory via assigneeId.
    final mineUid = isAdmin ? ref.watch(enquiryFiltersProvider).assigneeId : null;
    final docs = enquiriesAsync.valueOrNull?.where((doc) {
      if (mineUid == null) return true;
      return (doc.data() as Map<String, dynamic>)['assignedTo'] == mineUid;
    }).toList();
    if (docs == null) {
      return DashboardMetricCluster(
        hero: const DashboardMetric(bucket: 'this_week', label: 'This week', value: null),
        heroUnit: 'events',
        heroSeries: List.filled(7, 0),
        first: const DashboardMetric(bucket: 'new', label: 'New', value: null),
        second: const DashboardMetric(bucket: 'reminders', label: 'Follow-ups', value: null),
        onTap: onBucketTap,
      );
    }

    final now = DateTime.now();

    int newUncontacted = 0;
    int staleNew = 0;
    int pendingReminders = 0;
    int eventsThisWeek = 0;
    int undecidedThisWeek = 0;
    final perDay = List<double>.filled(7, 0);

    DateTime? nearestEventDate;
    int? nearestDayOffset;
    String? nearestEventName;

    for (final doc in docs) {
      final data = doc.data() as Map<String, dynamic>;
      final status = EnquiryStatus.fromValue(data['statusValue'] as String?);
      final eventDate = (data['eventDate'] as Timestamp?)?.toDate();

      if (status == EnquiryStatus.newEnquiry) {
        newUncontacted++;
        final createdAt = (data['createdAt'] as Timestamp?)?.toDate();
        if (createdAt != null && now.difference(createdAt).inDays > 3) staleNew++;
      }
      if (isFollowUpDue(data, now)) pendingReminders++;
      if (eventDate == null || status?.category == StatusCategory.lost) continue;
      // Events are counted per function (a 4-function booking is 4 events).
      final functions = functionsOf(data);
      final days = functions.length > 1 ? [for (final f in functions) f.day] : [eventDate];
      for (final day in days) {
        final dayOffset = eventDayOffset(day, now);
        if (dayOffset < 0 || dayOffset >= 7) continue;
        // Only booked events count; New / In Talks are mentioned beside them.
        if (status?.category != StatusCategory.won) {
          undecidedThisWeek++;
          continue;
        }
        eventsThisWeek++;
        perDay[dayOffset]++;
        if (nearestEventDate == null || day.isBefore(nearestEventDate)) {
          nearestEventDate = day;
          nearestDayOffset = dayOffset;
          nearestEventName = data['customerName'] as String?;
        }
      }
    }

    String? thisWeekSublabel;
    if (nearestDayOffset != null) {
      final name = nearestEventName ?? 'Event';
      if (nearestDayOffset == 0) {
        thisWeekSublabel = '$name today';
      } else if (nearestDayOffset == 1) {
        thisWeekSublabel = '$name tomorrow';
      } else {
        thisWeekSublabel = '$name in ${nearestDayOffset}d';
      }
    }

    if (undecidedThisWeek > 0) {
      thisWeekSublabel = [?thisWeekSublabel, '$undecidedThisWeek undecided'].join(' · ');
    }

    return DashboardMetricCluster(
      hero: DashboardMetric(
        bucket: 'this_week',
        label: 'This week',
        value: eventsThisWeek,
        note: thisWeekSublabel,
      ),
      heroUnit: eventsThisWeek == 1 ? 'booked event' : 'booked events',
      heroSeries: perDay,
      first: DashboardMetric(
        bucket: 'new',
        label: 'New',
        value: newUncontacted,
        note: staleNew > 0 ? '$staleNew waiting 3d+' : null,
        alert: staleNew > 0,
      ),
      second: DashboardMetric(
        bucket: 'reminders',
        label: 'Follow-ups',
        value: pendingReminders,
        note: pendingReminders > 0 ? 'Due now' : null,
      ),
      onTap: onBucketTap,
    );
  }
}
