import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../../../core/constants/status_vocabulary.dart';
import '../../../../../core/logging/logger.dart';
import '../../../../../core/providers/role_provider.dart';
import '../../../../../core/theme/tokens.dart';
import '../../../../../shared/models/user_model.dart';
import '../../../../../shared/widgets/status_dropdown.dart';
import '../enquiry_form_section.dart';
import 'enquiry_assign_to_field.dart';

/// Status, priority, lead source and (admin-only) assignment for the form.
class EnquiryFormPipelineFields extends ConsumerWidget {
  const EnquiryFormPipelineFields({
    super.key,
    required this.selectedStatus,
    required this.onStatusChanged,
    required this.selectedPriority,
    required this.onPriorityChanged,
    required this.selectedAssignedTo,
    required this.onAssignedToChanged,
    this.handledBeforeHint,
    this.selectedSource,
    this.onSourceChanged,
    this.showLeadSource = false,
    this.showStatus = true,
    this.newEnquiryStatuses,
    this.callBackOn,
    this.onSelectCallBack,
    this.onClearCallBack,
  });

  final String? selectedStatus;
  final ValueChanged<String?> onStatusChanged;
  final String? selectedPriority;
  final ValueChanged<String?> onPriorityChanged;
  final String? selectedAssignedTo;
  final ValueChanged<String?> onAssignedToChanged;

  /// Shown under Assign To when lookup suggested a prior handler.
  final String? handledBeforeHint;
  final String? selectedSource;
  final ValueChanged<String?>? onSourceChanged;
  final bool showLeadSource;
  final bool showStatus;

  /// Create mode: the few statuses a new enquiry can start in (null = every status).
  final List<EnquiryStatus>? newEnquiryStatuses;

  /// Create mode: optional callback date; hidden when [onSelectCallBack] is null.
  final DateTime? callBackOn;
  final VoidCallback? onSelectCallBack;
  final VoidCallback? onClearCallBack;

  String? get _statusHint => switch (EnquiryStatus.fromValue(selectedStatus)) {
    EnquiryStatus.newEnquiry => 'Nobody has spoken to them yet',
    EnquiryStatus.inTalks => 'You already spoke to them — today is saved as the first contact',
    EnquiryStatus.approved => 'You confirm the location and amount after saving',
    _ => null,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final roleAsync = ref.watch(roleProvider);

    return EnquiryFormSection(
      eyebrow: 'Pipeline',
      title: 'Lead & Assignment',
      children: [
        if (showStatus && newEnquiryStatuses != null) ...[
          DropdownButtonFormField<String>(
            key: const ValueKey('newEnquiryStatus'),
            initialValue: selectedStatus,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: 'Status',
              prefixIcon: const Icon(Icons.flag_outlined),
              helperText: _statusHint,
              helperMaxLines: 2,
            ),
            items: [
              for (final status in newEnquiryStatuses!)
                DropdownMenuItem(value: status.value, child: Text(status.label)),
            ],
            onChanged: onStatusChanged,
          ),
          const SizedBox(height: kEnquiryFieldGap),
        ] else if (showStatus) ...[
          StatusDropdown(
            collectionName: 'statuses',
            value: selectedStatus,
            label: 'Status',
            onChanged: (value) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                onStatusChanged(value);
              });
            },
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return 'Please select a status';
              }
              return null;
            },
          ),
          const SizedBox(height: kEnquiryFieldGap),
        ],
        StatusDropdown(
          collectionName: 'priorities',
          value: selectedPriority,
          label: 'Priority',
          onChanged: (value) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              onPriorityChanged(value);
            });
          },
          validator: (value) {
            if (value == null || value.trim().isEmpty) {
              return 'Please select a priority';
            }
            return null;
          },
        ),
        const SizedBox(height: kEnquiryFieldGap),
        if (showLeadSource && onSourceChanged != null) ...[
          StatusDropdown(
            collectionName: 'sources',
            value: selectedSource,
            label: 'Lead Source',
            required: true,
            onChanged: (value) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                onSourceChanged!(value);
              });
            },
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return 'Please select a lead source';
              }
              return null;
            },
          ),
          const SizedBox(height: kEnquiryFieldGap),
        ],
        if (onSelectCallBack != null) ...[
          InkWell(
            onTap: onSelectCallBack,
            borderRadius: AppRadius.medium,
            child: InputDecorator(
              isEmpty: callBackOn == null,
              decoration: InputDecoration(
                labelText: 'Call back on (optional)',
                prefixIcon: const Icon(Icons.phone_callback_outlined),
                suffixIcon: callBackOn == null
                    ? const Icon(Icons.expand_more_rounded)
                    : IconButton(
                        tooltip: 'Clear',
                        onPressed: onClearCallBack,
                        icon: const Icon(Icons.close_rounded),
                      ),
              ),
              child: Text(
                callBackOn == null ? '' : DateFormat('EEE, d MMM yyyy').format(callBackOn!),
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            ),
          ),
          const SizedBox(height: kEnquiryFieldGap),
        ],
        roleAsync.when(
          data: (role) {
            if (role != UserRole.admin) {
              return const SizedBox.shrink();
            }

            return EnquiryAssignToField(
              selectedAssignedTo: selectedAssignedTo,
              onAssignedToChanged: onAssignedToChanged,
              handledBeforeHint: handledBeforeHint,
            );
          },
          loading: () => TextFormField(
            decoration: const InputDecoration(
              labelText: 'Assign To',
              prefixIcon: Icon(Icons.person_add_outlined),
              hintText: 'Checking permissions...',
            ),
            enabled: false,
          ),
          error: (error, stack) {
            Log.e('Error checking admin status', error: error);
            return const SizedBox.shrink();
          },
        ),
      ],
    );
  }
}
