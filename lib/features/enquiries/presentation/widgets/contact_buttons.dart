import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/contacts/contact_launcher.dart';
import '../../../../core/contacts/enquiry_whatsapp.dart';
import '../../../../core/contacts/whatsapp_contacts.dart';
import '../../../../core/services/contact_log_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/tokens.dart';
import '../../../settings/domain/app_config.dart';
import '../../../settings/providers/settings_providers.dart';
import '../customer_contact_actions.dart';
import 'enquiry_round_action.dart';

/// Contact action buttons for calling and messaging customers
///
/// Provides accessible Call and WhatsApp buttons with proper error handling,
/// audit logging, and platform-appropriate fallbacks.
class ContactButtons extends ConsumerWidget {
  const ContactButtons({
    super.key,
    required this.customerPhone,
    required this.customerName,
    this.whatsappPhone,
    this.enquiryId,
    this.enabled = true,
    this.eventType,
    this.eventDate,
    this.firstContact = true,
    this.shareCard = true,
    this.statusValue,
  });

  /// Voice / dialer number.
  final String? customerPhone;

  /// WhatsApp chat number; falls back to [customerPhone] when null/empty.
  final String? whatsappPhone;
  final String customerName;
  final String? enquiryId;
  final bool enabled;
  final String? eventType;
  final DateTime? eventDate;

  /// No prior app contact → first-touch WhatsApp copy.
  final bool firstContact;

  /// Attach the brand/countdown card after opening chat (off in unit tests).
  final bool shareCard;

  /// Picks the WhatsApp wording. When New and there is no usable number, shows
  /// "Mark as contacted".
  final String? statusValue;

  String? get _waPhone {
    final wa = whatsappPhone?.trim();
    if (wa != null && wa.isNotEmpty) return wa;
    final call = customerPhone?.trim();
    return (call != null && call.isNotEmpty) ? call : null;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final s = AppSurfaces.of(context);
    final contactLauncher = ref.read(contactLauncherProvider);
    final callPhone = customerPhone?.trim();
    final hasCall = callPhone != null && callPhone.isNotEmpty;
    final hasWa = _waPhone != null;

    // No dialable number: New leads can still be marked contacted (website / WhatsApp).
    if (!hasCall && !hasWa) {
      final isNew = statusValue == 'new';
      if (isNew && enquiryId != null && enquiryId!.trim().isNotEmpty) {
        return EnquiryRoundAction(
          icon: Icons.check_circle_outline,
          label: 'Mark as contacted',
          color: AppColorScheme.info,
          enabled: enabled,
          onTap: () => _handleMarkContacted(context, ref),
          semanticLabel: 'Mark $customerName as contacted',
          semanticHint: 'Logs that you already replied without a phone number',
        );
      }
      return DecoratedBox(
        decoration: BoxDecoration(
          color: s.glassFill,
          borderRadius: AppRadius.full,
          border: Border.all(color: s.microBorder),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppTokens.space4,
            vertical: AppTokens.space3,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.info_outline,
                size: AppTokens.iconSmall,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppTokens.space2),
              Flexible(
                child: Text(
                  'Add a phone number to enable Call and WhatsApp actions',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w300,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final savePhone = _waPhone ?? callPhone;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasCall)
          EnquiryRoundAction(
            icon: Icons.call_outlined,
            label: 'Call',
            color: AppColorScheme.phoneCall,
            enabled: enabled,
            onTap: () => _handleCall(context, ref, callPhone),
            semanticLabel: 'Call $customerName',
            semanticHint: 'Opens phone dialer with customer number',
          ),
        if (hasCall && savePhone != null) const SizedBox(width: AppTokens.space2),
        if (savePhone != null)
          EnquiryRoundAction(
            icon: Icons.person_add_alt_1_outlined,
            label: 'Save',
            color: AppColorScheme.info,
            enabled: enabled,
            onTap: () => _handleSaveContact(context, ref, contactLauncher, savePhone),
            semanticLabel: 'Save $customerName to contacts',
            semanticHint: 'Saves the customer number on this phone',
          ),
        if (savePhone != null && hasWa) const SizedBox(width: AppTokens.space2),
        if (hasWa)
          EnquiryRoundAction(
            icon: Icons.chat,
            label: 'WhatsApp',
            color: AppColorScheme.whatsApp,
            enabled: enabled,
            onTap: () => _handleWhatsApp(context, ref, contactLauncher, _waPhone!),
            semanticLabel: 'Message $customerName on WhatsApp',
            semanticHint: 'Opens WhatsApp chat with customer',
          ),
      ],
    );
  }

  Future<void> _handleMarkContacted(BuildContext context, WidgetRef ref) async {
    final id = enquiryId?.trim();
    if (id == null || id.isEmpty) return;
    final ok = await ref
        .read(contactLogServiceProvider)
        .record(enquiryId: id, type: ContactType.manual);
    if (!context.mounted) return;
    _showErrorSnackBar(
      context,
      ok ? 'Marked as contacted' : 'Could not mark as contacted',
      isError: !ok,
    );
  }

  Future<void> _handleSaveContact(
    BuildContext context,
    WidgetRef ref,
    ContactLauncher contactLauncher,
    String phone,
  ) async {
    final result = await WhatsAppContacts.saveCustomerFromButton(
      context: context,
      customerName: customerName,
      customerPhone: customerPhone?.trim().isNotEmpty == true ? customerPhone!.trim() : phone,
      whatsappPhone: _waPhone,
      eventDate: eventDate,
      launcher: contactLauncher,
    );
    if (!context.mounted) return;
    final ok =
        result == StaffSaveContactResult.saved || result == StaffSaveContactResult.alreadySaved;
    _showErrorSnackBar(context, WhatsAppContacts.messageFor(result), isError: !ok);
  }

  /// Handle call button tap
  Future<void> _handleCall(BuildContext context, WidgetRef ref, String phone) async {
    try {
      final status = await CustomerContactActions.call(
        context,
        ref,
        phone: phone,
        customerName: customerName,
        enquiryId: enquiryId,
      );

      if (!context.mounted) return;

      switch (status) {
        case ContactLaunchStatus.opened:
          // Success - no UI feedback needed
          break;

        case ContactLaunchStatus.invalidNumber:
          _showErrorSnackBar(
            context,
            'Invalid phone number format',
            action: 'Copy Number',
            onAction: () => _copyToClipboard(context, phone),
          );
          break;

        case ContactLaunchStatus.notInstalled:
          _showErrorSnackBar(
            context,
            'Phone dialer not available on this device',
            action: 'Copy Number',
            onAction: () => _copyToClipboard(context, phone),
          );
          break;

        case ContactLaunchStatus.failed:
          _showErrorSnackBar(
            context,
            'Could not open phone dialer',
            action: 'Copy Number',
            onAction: () => _copyToClipboard(context, phone),
          );
          break;
      }
    } catch (e) {
      if (context.mounted) {
        _showErrorSnackBar(
          context,
          'Error launching phone dialer',
          action: 'Copy Number',
          onAction: () => _copyToClipboard(context, phone),
        );
      }
    }
  }

  /// Handle WhatsApp button tap
  Future<void> _handleWhatsApp(
    BuildContext context,
    WidgetRef ref,
    ContactLauncher contactLauncher,
    String phone,
  ) async {
    try {
      AppGeneralConfig? config;
      try {
        config = ref.read(appGeneralConfigProvider).valueOrNull;
      } catch (_) {
        config = null;
      }
      final status = await EnquiryWhatsApp.open(
        launcher: contactLauncher,
        phone: phone,
        customerName: customerName,
        context: context,
        enquiryId: enquiryId,
        eventTypeLabel: eventType,
        eventDate: eventDate,
        firstContact: firstContact,
        statusValue: statusValue,
        shareCard: shareCard,
        websiteUrl: config?.websiteUrl,
        instagramHandle: config?.instagramHandle,
      );

      if (!context.mounted) return;

      switch (status) {
        case ContactLaunchStatus.opened:
          break;

        case ContactLaunchStatus.invalidNumber:
          _showErrorSnackBar(
            context,
            'Invalid phone number format',
            action: 'Copy Number',
            onAction: () => _copyToClipboard(context, phone),
          );
          break;

        case ContactLaunchStatus.notInstalled:
          _showErrorSnackBar(
            context,
            'WhatsApp not installed. Opened in browser instead.',
            isError: false,
          );
          break;

        case ContactLaunchStatus.failed:
          _showErrorSnackBar(
            context,
            'Could not open WhatsApp',
            action: 'Copy Number',
            onAction: () => _copyToClipboard(context, phone),
          );
          break;
      }
    } catch (e) {
      if (context.mounted) {
        _showErrorSnackBar(
          context,
          'Error launching WhatsApp',
          action: 'Copy Number',
          onAction: () => _copyToClipboard(context, phone),
        );
      }
    }
  }

  /// Show error snackbar with optional action
  void _showErrorSnackBar(
    BuildContext context,
    String message, {
    String? action,
    VoidCallback? onAction,
    bool isError = true,
  }) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError
            ? Theme.of(context).colorScheme.error
            : Theme.of(context).colorScheme.primary,
        action: action != null && onAction != null
            ? SnackBarAction(
                label: action,
                textColor: isError
                    ? Theme.of(context).colorScheme.onError
                    : Theme.of(context).colorScheme.onPrimary,
                onPressed: onAction,
              )
            : null,
      ),
    );
  }

  /// Copy phone number to clipboard
  Future<void> _copyToClipboard(BuildContext context, String phoneNumber) async {
    try {
      await Clipboard.setData(ClipboardData(text: phoneNumber));

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Phone number copied to clipboard'),
            backgroundColor: Theme.of(context).colorScheme.primary,
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Failed to copy phone number'),
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
        );
      }
    }
  }
}
