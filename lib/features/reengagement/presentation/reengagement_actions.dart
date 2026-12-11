import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/contacts/contact_launcher.dart';
import '../../../core/logging/logger.dart';
import '../../../core/providers/role_provider.dart';
import '../../../core/utils/callable_errors.dart';
import '../../../shared/models/user_model.dart';
import '../../../shared/widgets/confirmation_dialog.dart';
import '../../enquiries/presentation/screens/enquiry_details_screen.dart';
import '../../settings/providers/settings_providers.dart';
import '../data/reengagement_repository.dart';
import '../domain/occasion_kind.dart';
import '../domain/occasion_reminder.dart';
import '../domain/past_customer_occasion.dart';
import '../domain/reengagement_config.dart';
import '../domain/reengagement_templates.dart';
import 'occasion_card_share.dart';
import 'reengagement_providers.dart';
import 'wish_card.dart';

/// Row actions for a yearly reminder (dashboard section and list screen).
class ReengagementActions {
  ReengagementActions._();

  /// The filled WhatsApp message for [reminder] with the current templates: the
  /// past-customer version, or the "only enquired" one.
  static String messageFor(WidgetRef ref, OccasionReminder reminder) => _render(
    ref,
    enquired: !reminder.pastCustomer,
    kind: reminder.kind,
    customerName: reminder.customerName,
    nth: reminder.nth,
    date: reminder.occasionDate,
    person: reminder.person,
    eventType: reminder.eventTypeLabel,
  );

  /// The filled WhatsApp message for a past-customer row (next occurrence).
  static String messageForPast(WidgetRef ref, PastCustomerRow row) => _render(
    ref,
    enquired: false,
    kind: row.source.kind,
    customerName: row.source.customerName,
    nth: row.nth,
    date: row.nextDate,
    person: row.source.person,
    eventType: row.source.eventTypeLabel,
  );

  static String _render(
    WidgetRef ref, {
    required bool enquired,
    required OccasionKind kind,
    required String customerName,
    required int nth,
    required DateTime? date,
    required String? person,
    required String eventType,
  }) {
    final config = ref.read(reengagementConfigProvider).valueOrNull ?? const ReengagementConfig();
    final business = ref.read(appGeneralConfigProvider).valueOrNull?.companyName;
    return ReengagementTemplates.render(
      config.templateFor(kind, enquired: enquired),
      customerName: customerName,
      nth: nth,
      date: date,
      person: person,
      eventType: eventType,
      business: business,
    );
  }

  /// Digits in a normalized E.164-like phone (ignores `+` and formatting).
  static int _digitCount(String normalized) => normalized.replaceAll(RegExp(r'\D'), '').length;

  /// True when [raw] normalizes to at least 10 digits.
  static bool isUsablePhone(ContactLauncher launcher, String? raw) {
    if (raw == null || raw.trim().isEmpty) return false;
    return _digitCount(launcher.normalize(raw)) >= 10;
  }

  /// Prefer a phone that yields a solid WhatsApp jid (11–15 digits).
  /// Falls back to [phoneNormalized] (last 10) when the display number is weak.
  static String? resolveWishPhone(
    ContactLauncher launcher, {
    required String? customerPhone,
    required String phoneNormalized,
  }) {
    final primary = customerPhone?.trim();
    final fallback = phoneNormalized.trim();

    if (primary != null && primary.isNotEmpty && _jidLooksSolid(launcher, primary)) {
      return primary;
    }
    if (fallback.isNotEmpty && _jidLooksSolid(launcher, fallback)) {
      return fallback;
    }
    if (primary != null && isUsablePhone(launcher, primary)) {
      return primary;
    }
    if (isUsablePhone(launcher, fallback)) {
      return fallback;
    }
    return null;
  }

  static bool _jidLooksSolid(ContactLauncher launcher, String raw) {
    final digits = launcher.toWhatsAppDigits(raw);
    return digits.length >= 11 && digits.length <= 15;
  }

  /// Shares the wish card + wish text through the share sheet (pick WhatsApp, then
  /// the customer's chat). Falls back to opening the chat with the text only when
  /// sharing an image isn't possible (e.g. a desktop browser). Logged on the
  /// enquiry as contact type `reengagement`; marks the reminder sent.
  static Future<void> sendWhatsApp(
    BuildContext context,
    WidgetRef ref,
    OccasionReminder reminder,
  ) async {
    final sent = await _sendWish(
      context,
      ref,
      kind: reminder.kind,
      customerName: reminder.customerName,
      nth: reminder.nth,
      person: reminder.person,
      phone: reminder.customerPhone,
      phoneNormalized: reminder.phoneNormalized,
      enquired: !reminder.pastCustomer,
      enquiryId: reminder.enquiryId.isEmpty ? null : reminder.enquiryId,
      text: messageFor(ref, reminder),
    );
    if (!sent || !context.mounted) return;
    await markSent(context, ref, reminder, quiet: true);
  }

  /// Past-customer row: same as [sendWhatsApp]; if this year's reminder doc
  /// exists, marks it sent.
  static Future<void> sendPastWhatsApp(
    BuildContext context,
    WidgetRef ref,
    PastCustomerRow row,
  ) async {
    final sent = await _sendWish(
      context,
      ref,
      kind: row.source.kind,
      customerName: row.source.customerName,
      nth: row.nth,
      person: row.source.person,
      phone: row.source.customerPhone,
      phoneNormalized: row.source.phoneNormalized,
      enquired: false,
      enquiryId: row.source.enquiryId,
      text: messageForPast(ref, row),
    );
    if (!sent || !context.mounted) return;
    final uid = ref.read(currentUserUidProvider);
    if (uid == null || row.source.phoneNormalized.isEmpty) return;
    try {
      await ref.read(reengagementRepositoryProvider).markSentIfExists(row.reminderDocId, uid);
    } catch (e) {
      Log.w('Past-customer reminder markSent failed', data: {'error': e.toString()});
    }
  }

  /// True when the wish went out (card shared, or WhatsApp opened with the text).
  static Future<bool> _sendWish(
    BuildContext context,
    WidgetRef ref, {
    required OccasionKind kind,
    required String customerName,
    required int nth,
    required String? person,
    required String? phone,
    required String phoneNormalized,
    required bool enquired,
    required String? enquiryId,
    required String text,
  }) async {
    final result = await OccasionCardShare.share(
      context: context,
      launcher: ref.read(contactLauncherProvider),
      content: CustomerCardContent.forOccasion(
        kind: kind,
        customerName: customerName,
        nth: nth,
        enquired: enquired,
        person: person,
      ),
      text: text,
      customerPhone: phone,
      phoneNormalized: phoneNormalized,
      customerName: customerName,
      enquiryId: enquiryId,
      contactType: ContactType.reengagement,
      imageFileName: 'we-decor-wish.png',
      cardAttachFailedMessage: "Couldn't attach the wish card — sending text only",
    );
    return result == OccasionShareResult.sent;
  }

  /// Admin "Check now": runs the daily reminder job immediately
  /// (`runReengagementNow`, asia-south1) and refreshes the lists.
  static Future<void> checkNow(BuildContext context, WidgetRef ref) async {
    try {
      final result = await FirebaseFunctions.instanceFor(
        region: 'asia-south1',
      ).httpsCallable('runReengagementNow').call<dynamic>(<String, dynamic>{});
      final data = result.data;
      final created = data is Map && data['created'] is num ? (data['created'] as num).toInt() : 0;
      final enabled = !(data is Map && data['enabled'] == false);
      if (!context.mounted) return;
      ref.invalidate(upcomingRemindersProvider);
      ref.invalidate(pastCustomerOccasionsProvider);
      if (!enabled) {
        _snack(context, 'Yearly reminders are turned off in settings');
      } else {
        _snack(context, created == 1 ? 'Created 1 reminder' : 'Created $created reminders');
      }
    } on FirebaseFunctionsException catch (e) {
      Log.w('runReengagementNow failed', data: {'code': e.code, 'error': e.message});
      if (context.mounted) _snack(context, e.message ?? 'Could not check reminders');
    } catch (e) {
      Log.w('runReengagementNow failed', data: {'error': e.toString()});
      if (context.mounted) _snack(context, 'Could not check reminders');
    }
  }

  /// "Mark sent": the wish went out some other way.
  static Future<void> markSent(
    BuildContext context,
    WidgetRef ref,
    OccasionReminder reminder, {
    bool quiet = false,
  }) async {
    final uid = ref.read(currentUserUidProvider);
    if (uid == null) return;
    try {
      await ref.read(reengagementRepositoryProvider).markSent(reminder.id, uid);
      if (!quiet && context.mounted) _snack(context, 'Marked as sent');
    } catch (e) {
      Log.w('Reminder markSent failed', data: {'error': e.toString()});
      if (context.mounted) _snack(context, 'Could not update the reminder');
    }
  }

  /// "Skip": not this year.
  static Future<void> skip(BuildContext context, WidgetRef ref, OccasionReminder reminder) async {
    try {
      await ref.read(reengagementRepositoryProvider).skip(reminder.id);
      if (context.mounted) _snack(context, 'Skipped for this year');
    } catch (e) {
      Log.w('Reminder skip failed', data: {'error': e.toString()});
      if (context.mounted) _snack(context, 'Could not update the reminder');
    }
  }

  /// "Don't remind again": opts the customer out and skips this reminder.
  static Future<void> dontRemindAgain(
    BuildContext context,
    WidgetRef ref,
    OccasionReminder reminder,
  ) async {
    final uid = ref.read(currentUserUidProvider);
    if (uid == null) return;
    final confirmed = await ConfirmationDialog.show(
      context: context,
      title: 'Stop yearly reminders?',
      message: "We won't remind the team about ${reminder.customerName} again.",
      confirmText: "Don't remind",
      cancelText: 'Cancel',
      icon: Icons.notifications_off_outlined,
    );
    if (!confirmed || !context.mounted) return;
    final repo = ref.read(reengagementRepositoryProvider);
    try {
      if (reminder.phoneNormalized.isNotEmpty) {
        await repo.setNoReminders(reminder.phoneNormalized, value: true, uid: uid);
      }
      await repo.skip(reminder.id, reason: OccasionReminder.skipReasonOptOut);
      if (context.mounted) _snack(context, 'Reminders turned off for ${reminder.customerName}');
    } catch (e) {
      Log.w('Reminder opt-out failed', data: {'error': e.toString()});
      if (context.mounted) _snack(context, rateLimitMessage(e) ?? 'Could not update the reminder');
    }
  }

  /// Staff can open only enquiries assigned to them (rules); admins can open any.
  static bool canOpenEnquiry(WidgetRef ref, OccasionReminder reminder) {
    if (reminder.enquiryId.isEmpty) return false;
    if (ref.read(roleProvider).valueOrNull == UserRole.admin) return true;
    final uid = ref.read(currentUserUidProvider);
    return uid != null && reminder.assignedTo == uid;
  }

  static void openEnquiry(BuildContext context, OccasionReminder reminder) =>
      openEnquiryById(context, reminder.enquiryId);

  static void openEnquiryById(BuildContext context, String enquiryId) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => EnquiryDetailsScreen(enquiryId: enquiryId)),
    );
  }

  static void _snack(BuildContext context, String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }
}
