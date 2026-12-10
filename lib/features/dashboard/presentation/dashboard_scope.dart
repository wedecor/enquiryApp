import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/providers/role_provider.dart';
import '../../enquiries/filters/filters_controller.dart';

/// SharedPreferences key for the admin Dashboard All / Mine switch.
const String kDashboardScopePrefsKey = 'dashboard_scope';

/// Whether the admin Dashboard (and Enquiries "Assigned to Me") is scoped to
/// the current user. Staff are always "mine" via Firestore rules.
bool isDashboardMine(WidgetRef ref) {
  final uid = ref.watch(currentUserUidProvider);
  final assigneeId = ref.watch(enquiryFiltersProvider).assigneeId;
  return uid != null && assigneeId == uid;
}

/// Persist and apply All (`null`) or Mine (`uid`) to [enquiryFiltersProvider].
Future<void> setDashboardScope(WidgetRef ref, {required bool mine}) async {
  final uid = ref.read(currentUserUidProvider);
  final next = mine && uid != null ? uid : null;
  ref.read(enquiryFiltersProvider.notifier).updateAssigneeFilter(next);
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kDashboardScopePrefsKey, mine && uid != null ? 'mine' : 'all');
  } catch (_) {
    /* ignore persist errors */
  }
}

/// Restores `dashboard_scope` from SharedPreferences once the uid is known.
/// Default is All. Idempotent — safe to call from Dashboard build.
final dashboardScopeRestoredProvider = FutureProvider<void>((ref) async {
  final uid = ref.watch(currentUserUidProvider);
  if (uid == null) return;
  try {
    final prefs = await SharedPreferences.getInstance();
    final scope = prefs.getString(kDashboardScopePrefsKey) ?? 'all';
    if (scope != 'mine') return;
    final current = ref.read(enquiryFiltersProvider).assigneeId;
    if (current == uid) return;
    ref.read(enquiryFiltersProvider.notifier).updateAssigneeFilter(uid);
  } catch (_) {
    /* keep default All */
  }
});

/// Local New-tab override: show only unassigned while Mine is on.
final dashboardShowUnassignedProvider = StateProvider<bool>((ref) => false);

/// True when [assignedTo] is null or blank.
bool enquiryIsUnassigned(Map<String, dynamic> data) {
  final raw = data['assignedTo'];
  if (raw == null) return true;
  if (raw is String) return raw.trim().isEmpty;
  return false;
}
