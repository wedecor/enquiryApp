import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/status_vocabulary.dart';
import '../../../../core/providers/role_provider.dart';
import '../../../../shared/models/user_model.dart';
import 'enquiry_status_control.dart';

/// The status list of the long-press sheet, for a list row's enquiry data.
class EnquiryStatusRows extends ConsumerWidget {
  const EnquiryStatusRows({
    super.key,
    required this.enquiryId,
    required this.enquiryData,
    required this.onChanged,
  });

  final String enquiryId;
  final Map<String, dynamic> enquiryData;

  /// Called after a status was saved.
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isAdmin = ref.watch(roleProvider).valueOrNull == UserRole.admin;
    final uid = ref.watch(currentUserWithFirestoreProvider).valueOrNull?.uid;
    final assignedTo = enquiryData['assignedTo'] as String?;
    final status = EnquiryStatus.canonicalValue(enquiryData['statusValue'] as String?) ?? 'new';
    return EnquiryStatusControl(
      enquiryId: enquiryId,
      enquiryData: enquiryData,
      currentStatusValue: status,
      currentStatusLabel: EnquiryStatus.fromValue(status)?.label ?? status,
      isAdmin: isAdmin,
      // Staff only ever see their own enquiries; some rows leave the owner out.
      isAssignee: assignedTo == null || assignedTo == uid,
      layout: EnquiryStatusLayout.rows,
      onStatusChanged: onChanged,
    );
  }
}

/// "Haldi · 18/01/2027 · JP Nagar" under the name in the long-press sheet.
String enquirySheetSubtitle({String? eventTypeLabel, String? dateLabel, String? location}) => [
  eventTypeLabel?.trim() ?? '',
  dateLabel?.trim() ?? '',
  location?.trim() ?? '',
].where((part) => part.isNotEmpty && part != '—').join(' · ');
