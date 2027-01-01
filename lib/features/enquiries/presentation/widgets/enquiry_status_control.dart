import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/dropdown_defaults.dart';
import '../../../../core/constants/status_vocabulary.dart';
import '../../../../core/providers/role_provider.dart';
import '../../../../core/services/firestore_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../services/dropdown_lookup.dart';
import '../../../../shared/widgets/confirmation_dialog.dart';
import '../../data/enquiry_repository.dart';
import '../../domain/event_functions.dart';
import 'approved_date_clash_prompt.dart';
import 'confirm_booking_sheet.dart';
import 'enquiry_status_parts.dart';
import 'lost_reason_sheet.dart';
import 'reopen_enquiry.dart';

/// How [EnquiryStatusControl] presents the available statuses.
enum EnquiryStatusLayout {
  /// Glass pill dropdown for rows and inline use.
  compact,

  /// Full list of glass options with a gold selection, for sheets.
  list,

  /// Plain rows for the long-press sheet: the likely next statuses, the rest
  /// behind "Other status".
  rows,
}

/// Statuses listed up front in [EnquiryStatusLayout.rows] for an enquiry that is
/// [current]; the others sit behind "Other status".
Set<String> primaryStatusValues(String? current) {
  final status = EnquiryStatus.fromValue(current);
  final open = {
    EnquiryStatus.newEnquiry.value,
    EnquiryStatus.inTalks.value,
    EnquiryStatus.approved.value,
    EnquiryStatus.notInterested.value,
  };
  return switch (status) {
    EnquiryStatus.approved => {
      EnquiryStatus.inTalks.value,
      EnquiryStatus.approved.value,
      EnquiryStatus.completed.value,
      EnquiryStatus.cancelled.value,
    },
    EnquiryStatus.completed => {EnquiryStatus.approved.value, EnquiryStatus.completed.value},
    _ => {...open, ?status?.value},
  };
}

/// Status picker with role-based transition guards for enquiry details.
class EnquiryStatusControl extends ConsumerStatefulWidget {
  const EnquiryStatusControl({
    super.key,
    required this.enquiryId,
    required this.enquiryData,
    required this.currentStatusValue,
    required this.currentStatusLabel,
    required this.isAdmin,
    this.isAssignee = true,
    this.layout = EnquiryStatusLayout.compact,
    this.onStatusChanged,
  });

  final String enquiryId;
  final Map<String, dynamic> enquiryData;
  final String currentStatusValue;
  final String currentStatusLabel;
  final bool isAdmin;
  final bool isAssignee;
  final EnquiryStatusLayout layout;

  /// Called after a status change has been saved.
  final VoidCallback? onStatusChanged;

  @override
  ConsumerState<EnquiryStatusControl> createState() => _EnquiryStatusControlState();
}

class _EnquiryStatusControlState extends ConsumerState<EnquiryStatusControl> {
  String? _selectedStatus;
  bool _isUpdatingStatus = false;
  bool _showAllStatuses = false;

  // Created once, not on every rebuild (avoids resubscribing to the dropdown items).
  late final Stream<QuerySnapshot> _statusItems = ref
      .read(firestoreServiceProvider)
      .watchActiveStatusDropdownItems();

  @override
  void didUpdateWidget(covariant EnquiryStatusControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Follow live updates: a status saved elsewhere replaces any stale local selection.
    if (oldWidget.currentStatusValue != widget.currentStatusValue ||
        oldWidget.enquiryId != widget.enquiryId) {
      _selectedStatus = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isAdmin && !widget.isAssignee) {
      return _ReadOnlyStatusChip(
        label: widget.currentStatusLabel,
        statusValue: widget.currentStatusValue,
      );
    }

    return StreamBuilder<QuerySnapshot>(
      stream: _statusItems,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting && !snapshot.hasData) {
          return const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          );
        }

        List<Map<String, String>> statuses;
        if (snapshot.hasError || !snapshot.hasData || snapshot.data!.docs.isEmpty) {
          statuses = DropdownDefaults.statuses;
        } else {
          statuses = DropdownDefaults.resolveStatusOptions(
            FirestoreService.parseDropdownOptions(
              snapshot.data!.docs.cast<QueryDocumentSnapshot<Map<String, dynamic>>>(),
            ),
          );
        }

        final rawCurrent = (_selectedStatus ?? widget.currentStatusValue);
        final currentStatus = EnquiryStatus.canonicalValue(rawCurrent) ?? rawCurrent;
        final values = statuses.map((s) => s['value'] ?? '').toList();
        if (!values.contains(currentStatus)) {
          return _ReadOnlyStatusChip(
            label: widget.currentStatusLabel.isNotEmpty ? widget.currentStatusLabel : currentStatus,
            statusValue: currentStatus,
          );
        }

        final nextOptions = <Map<String, String>>[...statuses];
        if (!widget.isAdmin) {
          final allowed = EnquiryStatus.staffAllowedNextValues(rawCurrent);
          nextOptions.retainWhere((s) {
            final v = s['value'] ?? '';
            return v == currentStatus || allowed.contains(v);
          });
        }

        final canChange = widget.isAdmin || (!widget.isAdmin && widget.isAssignee);
        final enabled = canChange && !_isUpdatingStatus;

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: widget.layout == EnquiryStatusLayout.compact
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.stretch,
          children: [
            if (widget.layout == EnquiryStatusLayout.rows)
              ..._rows(nextOptions, currentStatus, enabled ? rawCurrent : null)
            else if (widget.layout == EnquiryStatusLayout.list)
              for (final status in nextOptions)
                Padding(
                  padding: AppSpacing.bottom(AppTokens.space2),
                  child: EnquiryStatusOption(
                    label: status['label'] ?? status['value'] ?? '',
                    color: statusColorFor(context, status['value']),
                    selected: (status['value'] ?? '') == currentStatus,
                    onTap: enabled ? () => _handleStatusChange(status['value'], rawCurrent) : null,
                  ),
                )
            else
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: EnquiryStatusPill(
                      color: statusColorFor(context, currentStatus),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          key: const Key('statusDropdown'),
                          value: currentStatus,
                          isDense: true,
                          borderRadius: AppRadius.large,
                          icon: const Icon(Icons.expand_more_rounded),
                          items: nextOptions.map((status) {
                            final value = status['value'] ?? '';
                            final label = status['label'] ?? value;
                            return DropdownMenuItem<String>(
                              value: value,
                              child: EnquiryStatusLabel(
                                label: label,
                                color: statusColorFor(context, value),
                              ),
                            );
                          }).toList(),
                          onChanged: enabled
                              ? (value) => _handleStatusChange(value, rawCurrent)
                              : null,
                        ),
                      ),
                    ),
                  ),
                  if (_isUpdatingStatus) ...[
                    const SizedBox(width: AppTokens.space2),
                    const SizedBox(
                      height: 16,
                      width: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ],
                ],
              ),
            if (_isUpdatingStatus && widget.layout != EnquiryStatusLayout.compact)
              const LinearProgressIndicator(minHeight: 2),
            if (!widget.isAdmin && !widget.isAssignee) ...[
              const SizedBox(height: AppTokens.space1 + 2),
              Text(
                'Only the assigned user can change status',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        );
      },
    );
  }

  /// [rawCurrent] is null while a change can't be made.
  List<Widget> _rows(List<Map<String, String>> options, String currentStatus, String? rawCurrent) {
    final primary = primaryStatusValues(currentStatus);
    bool isPrimary(Map<String, String> s) => primary.contains(s['value']);
    Widget row(Map<String, String> status) => EnquiryStatusRow(
      key: ValueKey('status-row-${status['value']}'),
      label: status['label'] ?? status['value'] ?? '',
      color: statusColorFor(context, status['value']),
      selected: (status['value'] ?? '') == currentStatus,
      onTap: rawCurrent == null ? null : () => _handleStatusChange(status['value'], rawCurrent),
    );
    final rest = options.where((s) => !isPrimary(s)).toList();
    return [
      for (final status in options.where(isPrimary)) row(status),
      if (rest.isNotEmpty && !_showAllStatuses)
        InkWell(
          onTap: () => setState(() => _showAllStatuses = true),
          child: Container(
            constraints: const BoxConstraints(minHeight: AppTokens.minTapTarget),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: AppSurfaces.of(context).microBorder)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Other status',
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Icon(
                  Icons.expand_more_rounded,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      if (_showAllStatuses)
        for (final status in rest) row(status),
    ];
  }

  Future<void> _handleStatusChange(String? value, String currentStatusValue) async {
    if (value == null || EnquiryStatus.statusesMatch(value, currentStatusValue)) return;

    final safeValue = (_selectedStatus ?? widget.currentStatusValue);
    if (!widget.isAdmin) {
      if (!EnquiryStatus.isStaffTransitionAllowed(safeValue, value)) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('This status change is not allowed'),
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
          );
        }
        return;
      }
    }

    final lookup = await ref.read(dropdownLookupProvider.future);
    final nextLabel = lookup.labelForStatus(value);
    final oldStatusLabel = lookup.labelForStatus(currentStatusValue);

    if (!mounted) return;
    // Reopening after the event date would only be closed again by the daily job, so a
    // new date is part of reopening. List rows can hold partial data: read it again.
    Map<String, Object?>? dateFields;
    if (isReopening(currentStatusValue, value)) {
      var data = widget.enquiryData;
      try {
        data = await ref.read(firestoreServiceProvider).getEnquiry(widget.enquiryId) ?? data;
      } catch (_) {
        // Fall back to the data we have.
      }
      if (!mounted) return;
      if (isEventOver(data, DateTime.now())) {
        dateFields = await promptReopenDate(context, data);
        if (dateFields == null || !mounted) return;
      }
    }
    final approving =
        EnquiryStatus.isApproved(value) && !EnquiryStatus.isApproved(currentStatusValue);
    // Approving: Confirm booking for everyone (location required; amounts optional),
    // asked before the date check.
    Map<String, Object?>? bookingFields;
    var bookingSheetConfirmed = false;
    if (approving) {
      // No busy spinner here: the sheet is modal, and a spinner left running behind
      // it never settles.
      final booking = await ensureApprovalBooking(
        context,
        ref,
        enquiryId: widget.enquiryId,
        data: widget.enquiryData,
        isAdmin: widget.isAdmin,
      );
      if (!mounted) return;
      if (!booking.proceed) {
        setState(() => _selectedStatus = currentStatusValue);
        return;
      }
      bookingFields = booking.fields;
      bookingSheetConfirmed = booking.sheetShown;
    }
    // Approving: warn when other approved bookings already fall on the event date.
    var clashWarningAccepted = false;
    if (approving) {
      // Every function day of the booking (legacy enquiries: the event date). Callers
      // that pass a partial map (no `functions`) get the stored doc re-read.
      var clashData = widget.enquiryData;
      if (!clashData.containsKey('functions')) {
        try {
          clashData =
              await ref.read(firestoreServiceProvider).getEnquiry(widget.enquiryId) ?? clashData;
        } catch (_) {
          // Fall back to the data we have; the check never blocks approving.
        }
        if (!mounted) return;
      }
      final functionDays = functionDaysOf({...clashData, ...?dateFields});
      if (functionDays.isNotEmpty) {
        setState(() => _isUpdatingStatus = true);
        final decision = await approvedDateClashDecision(
          context,
          ref,
          eventDates: functionDays,
          excludeEnquiryId: widget.enquiryId,
          isDateChange: false,
        );
        if (!mounted) return;
        setState(() => _isUpdatingStatus = false);
        if (!decision.proceed) {
          setState(() => _selectedStatus = currentStatusValue);
          return;
        }
        clashWarningAccepted = decision.shown;
      }
    }
    // Lost statuses ask for a reason; the reason sheet doubles as confirmation.
    final lostPrompt = await promptLostReasonIfNeeded(context, value);
    if (!mounted) return;
    final bool confirmed;
    if (EnquiryStatus.isLost(value)) {
      confirmed = lostPrompt.proceed;
    } else if (clashWarningAccepted ||
        bookingSheetConfirmed ||
        dateFields != null ||
        EnquiryStatus.fromValue(value) == EnquiryStatus.newEnquiry ||
        EnquiryStatus.isInTalks(value)) {
      // Already confirmed by a sheet, or a New / In Talks move that is one tap to undo.
      confirmed = true;
    } else {
      confirmed = await ConfirmationDialog.show(
        context: context,
        title: 'Change Status',
        message:
            'Change status from "$oldStatusLabel" to "$nextLabel"?\n\nThis will notify all admins.',
        confirmText: 'Change Status',
        cancelText: 'Cancel',
        isDestructive: false,
        icon: Icons.info_outline,
      );
    }

    if (!mounted) return;
    if (!confirmed) {
      setState(() {
        _selectedStatus = currentStatusValue;
      });
      return;
    }

    setState(() {
      _isUpdatingStatus = true;
      _selectedStatus = value;
    });

    try {
      final userId = ref.read(currentUserWithFirestoreProvider).value?.uid ?? 'unknown';
      // Route through repository — handles audit history, statusLabel,
      // statusUpdatedBy, notifications, and legacy field cleanup in one place.
      await ref
          .read(enquiryRepositoryProvider)
          .updateStatus(
            id: widget.enquiryId,
            nextStatus: value,
            userId: userId,
            lostReason: lostPrompt.choice,
            extraFields: dateFields == null ? bookingFields : {...dateFields, ...?bookingFields},
          );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Status updated'),
            backgroundColor: Theme.of(context).colorScheme.primary,
          ),
        );
        widget.onStatusChanged?.call();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _selectedStatus = currentStatusValue;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to update status: $e'),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isUpdatingStatus = false;
        });
      }
    }
  }
}

class _ReadOnlyStatusChip extends StatelessWidget {
  const _ReadOnlyStatusChip({required this.label, required this.statusValue});

  final String label;
  final String statusValue;

  @override
  Widget build(BuildContext context) {
    return EnquiryStatusChip(label: label, color: statusColorFor(context, statusValue));
  }
}

Color statusColorFor(BuildContext context, String? status) {
  return AppColorScheme.statusColorFor(status);
}
