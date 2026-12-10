import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers/role_provider.dart';
import '../../../shared/models/user_model.dart';
import '../data/reengagement_repository.dart';
import '../domain/occasion_reminder.dart';
import '../domain/past_customer_occasion.dart';
import '../domain/reengagement_config.dart';

/// `app_config/reengagement` (defaults when the doc is missing). Consumers use
/// `valueOrNull ?? const ReengagementConfig()` so a read error falls back to defaults.
final reengagementConfigProvider = StreamProvider<ReengagementConfig>((ref) {
  return ref.watch(reengagementRepositoryProvider).watchConfig();
});

/// Pending reminders from today up to the lead time (Settings → Lead days),
/// soonest first. Admins: all; staff: their own. Hides opted-out phones
/// (`customer_prefs.noReminders`) as a safety net for older queued docs.
final upcomingRemindersProvider = StreamProvider.autoDispose<List<OccasionReminder>>((ref) {
  final uid = ref.watch(currentUserUidProvider);
  final role = ref.watch(roleProvider).valueOrNull;
  if (uid == null || role == null) return const Stream<List<OccasionReminder>>.empty();
  final config = ref.watch(reengagementConfigProvider).valueOrNull ?? const ReengagementConfig();
  final from = IstDate.todayStart(DateTime.now());
  final to = from.add(Duration(days: config.windowDays + 1));
  final repo = ref.watch(reengagementRepositoryProvider);
  return repo.watchPending(isAdmin: role == UserRole.admin, uid: uid, from: from, to: to).asyncMap((
    list,
  ) async {
    if (list.isEmpty) return list;
    final optedOut = await repo.fetchOptedOutPhonesFor(list.map((r) => r.phoneNormalized));
    if (optedOut.isEmpty) return list;
    return list.where((r) => !optedOut.contains(r.phoneNormalized)).toList(growable: false);
  });
});

/// Every completed customer with an occasion stamp, one row per (phone, kind),
/// soonest next occurrence first. Opted-out customers, reminders-off enquiries and
/// merged duplicates are hidden. Admins: all; staff: enquiries assigned to them.
/// One-shot read; refresh with `ref.invalidate`.
final pastCustomerOccasionsProvider = FutureProvider.autoDispose<List<PastCustomerRow>>((
  ref,
) async {
  final uid = ref.watch(currentUserUidProvider);
  final repo = ref.watch(reengagementRepositoryProvider);
  final role = await ref.watch(roleProvider.future);
  if (uid == null) return const [];
  final isAdmin = role == UserRole.admin;
  final sources = await repo.fetchCompletedOccasions(isAdmin: isAdmin, uid: uid);
  final optedOut = isAdmin
      ? await repo.fetchOptedOutPhones()
      : await repo.fetchOptedOutPhonesFor(sources.map((s) => s.phoneNormalized));
  return PastCustomers.build(sources, now: DateTime.now(), optedOutPhones: optedOut);
});
