import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../../core/services/contact_log_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../ui/primitives/primitives.dart';
import 'contact_buttons.dart';
import 'enquiry_round_action.dart';
import 'enquiry_sheet_header.dart';
import 'review_request_button.dart';

/// Expanding sheet header for enquiry details: event eyebrow, customer name,
/// enquiry reference, live status and round contact actions.
///
/// Thank-you / review is shown only when [statusValue] is `completed`.
class EnquiryDetailsHeader extends ConsumerWidget {
  const EnquiryDetailsHeader({
    super.key,
    required this.enquiryId,
    required this.customerName,
    required this.customerPhone,
    required this.location,
    required this.eventTypeLabel,
    required this.eventDate,
    required this.statusValue,
    required this.statusLabel,
    this.whatsappPhone,
    this.phoneNormalized = '',
    this.firstContact = true,
    this.actions = const [],
    this.repeatCustomer = false,
    this.locationPending = false,
    this.amountPending = false,
  });

  final String enquiryId;
  final String customerName;

  /// Voice / dialer number.
  final String? customerPhone;

  /// WhatsApp number when different from [customerPhone].
  final String? whatsappPhone;
  final String? location;
  final String eventTypeLabel;
  final DateTime? eventDate;
  final String statusValue;
  final String statusLabel;
  final String phoneNormalized;

  /// No prior app contact → first-touch WhatsApp copy.
  final bool firstContact;
  final List<Widget> actions;

  /// Shows a small "Repeat customer" badge beside the status.
  final bool repeatCustomer;

  /// Approved without a known location (only "Bangalore" or empty): shows a
  /// "Location pending" badge so an admin can add the area.
  final bool locationPending;

  /// Admins only: approved / completed without a total amount — "Amount pending".
  final bool amountPending;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final textScale = (MediaQuery.textScalerOf(context).scale(16) / 16).clamp(1.0, 2.0);
    final statusColor = AppColorScheme.statusColorFor(statusValue);
    final date = eventDate;
    final shortId = enquiryId.length > 8 ? enquiryId.substring(0, 8) : enquiryId;
    final place = location?.trim();
    final showThankYou = statusValue == 'completed';
    final thankedAt = showThankYou
        ? ref.watch(lastReviewRequestAtProvider(enquiryId)).valueOrNull
        : null;
    final thankedExtra = thankedAt != null ? (AppTokens.space1 + 14 * textScale) : 0.0;

    return EnquirySheetHeader(
      title: customerName,
      eyebrow: [
        eventTypeLabel,
        if (date != null && date.year > 1971) DateFormat('d MMM yyyy').format(date),
      ].join(' · '),
      subtitle: [
        'Enquiry #$shortId',
        if (place != null && place.isNotEmpty && place != 'N/A') place,
      ].join(' · '),
      tint: statusColor,
      actions: actions,
      meta: Row(
        children: [
          StatusDot(color: statusColor, size: 9, pulse: statusValue == 'new'),
          const SizedBox(width: AppTokens.space2),
          Flexible(
            child: Text(
              statusLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.labelLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          if (repeatCustomer) ...[
            const SizedBox(width: AppTokens.space3),
            const _RepeatCustomerBadge(),
          ],
          if (locationPending) ...[
            const SizedBox(width: AppTokens.space2),
            const Flexible(child: LocationPendingBadge()),
          ],
          if (amountPending) ...[
            const SizedBox(width: AppTokens.space2),
            const Flexible(child: AmountPendingBadge()),
          ],
        ],
      ),
      footerHeight: EnquiryRoundAction.circleSize + 6 + 18 * textScale + thankedExtra,
      footer: Wrap(
        spacing: AppTokens.space2,
        runSpacing: AppTokens.space2,
        children: [
          ContactButtons(
            customerPhone: customerPhone,
            whatsappPhone: whatsappPhone ?? customerPhone,
            customerName: customerName,
            enquiryId: enquiryId,
            eventType: eventTypeLabel,
            eventDate: eventDate,
            firstContact: firstContact,
            statusValue: statusValue,
          ),
          if (showThankYou)
            ReviewRequestButton(
              customerPhone: whatsappPhone ?? customerPhone,
              customerName: customerName,
              phoneNormalized: phoneNormalized,
              eventTypeLabel: eventTypeLabel,
              enquiryId: enquiryId,
            ),
        ],
      ),
    );
  }
}

/// Small pill marking a customer who has other enquiries.
class _RepeatCustomerBadge extends StatelessWidget {
  const _RepeatCustomerBadge();

  @override
  Widget build(BuildContext context) {
    return _HeaderBadge(label: 'Repeat customer', ink: AppSurfaces.of(context).accentInk);
  }
}

/// Small amber pill on an approved enquiry whose location is only the city.
class LocationPendingBadge extends StatelessWidget {
  const LocationPendingBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Tooltip(
      message: 'Add the area or venue',
      child: _HeaderBadge(
        label: 'Location pending',
        ink: dark ? AppColorScheme.warningDark : AppColorScheme.onWarningContainerLight,
      ),
    );
  }
}

/// Small amber pill (admins) on an approved / completed booking without a total
/// amount — same styling as [LocationPendingBadge].
class AmountPendingBadge extends StatelessWidget {
  const AmountPendingBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Tooltip(
      message: 'Edit the enquiry to add the amount',
      child: _HeaderBadge(
        label: 'Amount pending',
        ink: dark ? AppColorScheme.warningDark : AppColorScheme.onWarningContainerLight,
      ),
    );
  }
}

class _HeaderBadge extends StatelessWidget {
  const _HeaderBadge({required this.label, required this.ink});

  final String label;
  final Color ink;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: ink.withValues(alpha: 0.10),
        borderRadius: AppRadius.full,
        border: Border.all(color: ink.withValues(alpha: 0.24)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppTokens.space2, vertical: 2),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: t.labelSmall?.copyWith(color: ink, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}
