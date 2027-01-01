import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/status_vocabulary.dart';
import '../../../core/contacts/contact_launcher.dart';
import '../../../core/contacts/enquiry_whatsapp.dart';
import '../../../core/logging/logger.dart';
import '../../../core/providers/role_provider.dart';
import '../../../core/services/contact_log_service.dart';
import '../../../core/services/firestore_service.dart';
import '../../../core/theme/tokens.dart';
import '../../dashboard/presentation/widgets/dashboard_enquiry_utils.dart';
import '../../reengagement/domain/occasion_reminder.dart';
import '../../settings/providers/settings_providers.dart';
import '../data/follow_up_service.dart';
import '../domain/event_functions.dart';
import '../domain/follow_up.dart';

/// What happened on a call started from the app.
enum CallOutcome { spoke, noAnswer }

/// Call and WhatsApp for an enquiry's customer. Every screen goes through here, so a
/// call is only counted when someone answered and the WhatsApp text always follows the
/// enquiry's current status.
class CustomerContactActions {
  CustomerContactActions._();

  /// Opens the dialler. When the user is back in the app, asks whether they spoke:
  /// * Spoke → logged as a call (New moves to In Talks).
  /// * No answer → not counted as contact; an open enquiry is set to call back tomorrow.
  /// * Dismissed → nothing is logged, so the enquiry stays due.
  static Future<ContactLaunchStatus> call(
    BuildContext context,
    WidgetRef ref, {
    required String phone,
    required String customerName,
    required String? enquiryId,
  }) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final navigator = Navigator.of(context, rootNavigator: true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final launcher = ref.read(contactLauncherProvider);
    // Attached before dialling so leaving the app is never missed.
    final back = _BackInApp();
    final ContactLaunchStatus status;
    try {
      status = await launcher.callNumberWithAudit(phone, enquiryId: enquiryId);
    } catch (_) {
      back.dispose();
      rethrow;
    }
    final id = enquiryId?.trim() ?? '';
    if (status != ContactLaunchStatus.opened || id.isEmpty) {
      back.dispose();
      return status;
    }
    unawaited(
      _askOutcome(
        back: back,
        container: container,
        navigator: navigator,
        messenger: messenger,
        enquiryId: id,
        customerName: customerName,
      ),
    );
    return status;
  }

  static Future<void> _askOutcome({
    required _BackInApp back,
    required ProviderContainer container,
    required NavigatorState navigator,
    required ScaffoldMessengerState? messenger,
    required String enquiryId,
    required String customerName,
  }) async {
    // The browser hands `tel:` to another app without pausing the page.
    if (!kIsWeb) await back.future;
    back.dispose();
    if (!navigator.mounted) return;
    final outcome = await showModalBottomSheet<CallOutcome>(
      context: navigator.context,
      showDragHandle: true,
      builder: (_) => CallOutcomeSheet(customerName: customerName),
    );
    if (outcome == null) return;
    final message = await saveOutcome(container, enquiryId: enquiryId, outcome: outcome);
    if (messenger != null && messenger.mounted) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  /// Logs [outcome] and returns the line to show.
  static Future<String> saveOutcome(
    ProviderContainer container, {
    required String enquiryId,
    required CallOutcome outcome,
  }) async {
    final log = container.read(contactLogServiceProvider);
    if (outcome == CallOutcome.spoke) {
      final ok = await log.record(enquiryId: enquiryId, type: ContactType.call);
      return ok ? 'Call saved' : 'Could not save the call';
    }
    final ok = await log.record(enquiryId: enquiryId, type: ContactType.noAnswer);
    if (!ok) return 'Could not save the call';
    try {
      final data = await container.read(firestoreServiceProvider).getEnquiry(enquiryId);
      final uid = container.read(currentUserUidProvider);
      final dueAt = data == null ? null : noAnswerCallbackAt(data, DateTime.now());
      if (dueAt != null && uid != null) {
        await container
            .read(followUpServiceProvider)
            .reschedule(
              enquiryId: enquiryId,
              userId: uid,
              dueAt: dueAt,
              note: kNoAnswerCallbackNote,
            );
        return 'No answer saved. We will remind you tomorrow morning.';
      }
    } catch (e) {
      Log.w('No-answer callback failed', data: {'error': e.toString()});
    }
    return 'No answer saved';
  }

  /// Tomorrow 09:00 IST, or null when no callback should be set: the enquiry is not
  /// open, already has one, or its event is today or tomorrow (it stays in Follow Up).
  static DateTime? noAnswerCallbackAt(Map<String, dynamic> data, DateTime now) {
    if (!FollowUpInfo.isEligibleStatus(data['statusValue'] as String?)) return null;
    if (isCallbackOpen(data)) return null;
    final today = IstDate.calendar(now);
    final tomorrow = DateTime.utc(today.year, today.month, today.day + 1);
    if (functionsOf(data).isNotEmpty) {
      final eventDay = earliestUpcomingFollowUpDay(data, now);
      if (eventDay == null || !eventDay.isAfter(tomorrow)) return null;
    }
    return IstDate.startOfDay(
      tomorrow.year,
      tomorrow.month,
      tomorrow.day,
    ).add(const Duration(hours: 9));
  }

  /// Opens WhatsApp with the text for the enquiry as it is stored now. List rows can
  /// hold partial or old data, so the enquiry is read again first.
  static Future<ContactLaunchStatus> whatsApp(
    BuildContext context,
    WidgetRef ref, {
    required String phone,
    required String customerName,
    required String enquiryId,
    Map<String, dynamic>? fallback,
  }) async {
    final launcher = ref.read(contactLauncherProvider);
    final config = ref.read(appGeneralConfigProvider).valueOrNull;
    var data = fallback ?? const <String, dynamic>{};
    try {
      data = await ref.read(firestoreServiceProvider).getEnquiry(enquiryId) ?? data;
    } catch (e) {
      Log.w('WhatsApp: fresh read failed', data: {'error': e.toString()});
    }
    final event = messageEventOf(data, DateTime.now());
    return EnquiryWhatsApp.open(
      launcher: launcher,
      phone: whatsAppNumberOf(data) ?? phone,
      customerName: customerName,
      // ignore: use_build_context_synchronously
      context: context.mounted ? context : null,
      enquiryId: enquiryId,
      eventTypeLabel: event.label,
      eventDate: event.date,
      firstContact: EnquiryWhatsApp.isFirstContactFrom(data),
      statusValue: data['statusValue'] as String?,
      websiteUrl: config?.websiteUrl,
      instagramHandle: config?.instagramHandle,
    );
  }

  /// The separate WhatsApp number, else the phone number; null when there is neither.
  static String? whatsAppNumberOf(Map<String, dynamic> data) {
    for (final key in const ['whatsappNumber', 'customerPhone']) {
      final value = (data[key] as String?)?.trim() ?? '';
      if (value.isNotEmpty) return value;
    }
    return null;
  }

  /// Event name and day for a message. A booked customer with several functions is
  /// written to about the next one; otherwise the booking's own name is used.
  static ({String? label, DateTime? date}) messageEventOf(Map<String, dynamic> data, DateTime now) {
    final label = (data['eventTypeLabel'] as String?) ?? (data['eventType'] as String?);
    final functions = functionsOf(data);
    if (functions.length > 1) {
      final next = nextFunctionOf(functions, now);
      final booked = EnquiryStatus.isApproved(data['statusValue'] as String?);
      return (label: booked ? next?.label ?? label : label, date: next?.day);
    }
    return (label: label, date: parseEnquiryDateTime(data['eventDate']));
  }
}

/// Completes the first time the app is in front again after being left.
class _BackInApp {
  _BackInApp() {
    _listener = AppLifecycleListener(
      onInactive: () => _left = true,
      onHide: () => _left = true,
      onResume: () {
        if (_left && !_done.isCompleted) _done.complete();
      },
    );
  }

  late final AppLifecycleListener _listener;
  final Completer<void> _done = Completer<void>();
  bool _left = false;
  bool _disposed = false;

  Future<void> get future => _done.future;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _listener.dispose();
  }
}

/// "Did you speak to Priya?" — shown once the user is back from the dialler.
class CallOutcomeSheet extends StatelessWidget {
  const CallOutcomeSheet({super.key, required this.customerName});

  final String customerName;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppTokens.space4, 0, AppTokens.space4, AppTokens.space4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Did you speak to $customerName?', style: t.titleMedium),
            const SizedBox(height: AppTokens.space4),
            FilledButton(
              key: const Key('callOutcomeSpoke'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(AppTokens.minTapTarget),
              ),
              onPressed: () => Navigator.of(context).pop(CallOutcome.spoke),
              child: const Text('Yes, we spoke'),
            ),
            const SizedBox(height: AppTokens.space2),
            OutlinedButton(
              key: const Key('callOutcomeNoAnswer'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(AppTokens.minTapTarget),
              ),
              onPressed: () => Navigator.of(context).pop(CallOutcome.noAnswer),
              child: const Text('No answer'),
            ),
            const SizedBox(height: AppTokens.space2),
            Text(
              'No answer does not count as contacted.',
              textAlign: TextAlign.center,
              style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
