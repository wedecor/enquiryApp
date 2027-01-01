import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../features/reengagement/domain/reengagement_templates.dart';
import '../../features/reengagement/presentation/customer_card.dart';
import '../constants/status_vocabulary.dart';
import '../logging/logger.dart';
import 'contact_launcher.dart';
import 'whatsapp_direct_share.dart';

/// Prefill copy + matching customer card for day-to-day enquiry WhatsApp.
///
/// **First contact** / **follow-up**: brand card.
/// **Follow Up tab**: countdown card (brand when the event date is unusable).
class EnquiryWhatsApp {
  EnquiryWhatsApp._();

  /// True when this enquiry has never been contacted from the app.
  static bool isFirstContact({Object? firstContactAt, Object? contactCount}) {
    if (firstContactAt != null) return false;
    if (contactCount is num && contactCount > 0) return false;
    return true;
  }

  static bool isFirstContactFrom(Map<String, dynamic>? enquiryData) {
    if (enquiryData == null) return true;
    return isFirstContact(
      firstContactAt: enquiryData['firstContactAt'],
      contactCount: enquiryData['contactCount'],
    );
  }

  /// Message body. Uses first name; never emoji-heavy.
  ///
  /// WhatsApp plain text cannot use colour. Event type and *We Decor* are
  /// wrapped in `*…*` so WhatsApp shows them bold.
  static String message({
    required String customerName,
    required bool firstContact,
    String? eventTypeLabel,
    DateTime? eventDate,
    String? statusValue,
    DateTime? now,
  }) {
    final name = ReengagementTemplates.firstName(customerName);
    final hello = name == 'there' ? 'Hi' : 'Hi $name';
    final rawEvent = (eventTypeLabel ?? '').trim();
    final event = rawEvent.isEmpty ? '' : rawEvent.toLowerCase();
    // Bold the event type (or the word "enquiry" when type is unknown).
    final eventBit = event.isEmpty ? '*enquiry*' : '*$event* enquiry';
    final dateBit = _dateSuffix(eventDate);
    const brand = '*We Decor*';

    // Booked, delivered and closed customers are never written to as an open enquiry.
    final status = EnquiryStatus.fromValue(statusValue);
    final eventName = event.isEmpty ? '*event*' : '*$event*';
    switch (status) {
      case EnquiryStatus.approved:
        if (isConfirmWindow(eventDate, now ?? DateTime.now())) {
          return '$hello, greetings from $brand.\n'
              'Your $eventName is on ${dateBit.replaceFirst(' for ', '')}. '
              'Could you please confirm the setup time, the venue and who we should '
              'contact there?';
        }
        return '$hello, greetings from $brand.\n'
            'This is about your $eventName booking$dateBit. '
            'Please let us know if anything has changed, or if you have any questions.';
      case EnquiryStatus.completed:
        return '$hello, greetings from $brand.\n'
            'Thank you again for having us at your $eventName. How can we help you today?';
      case EnquiryStatus.notInterested:
      case EnquiryStatus.closedLost:
      case EnquiryStatus.cancelled:
        return '$hello, greetings from $brand.\n'
            'We had spoken about your $eventBit. How can we help you today?';
      case EnquiryStatus.newEnquiry:
      case EnquiryStatus.inTalks:
      case null:
        break;
    }

    if (firstContact) {
      return '$hello, greetings from $brand.\n'
          'I\'m writing about your $eventBit$dateBit. '
          'How can we help you today?';
    }
    return '$hello, greetings from $brand.\n'
        'Just checking in on your $eventBit$dateBit — '
        'happy to answer any questions.';
  }

  /// The event is today or up to [confirmWindowDays] days away: a booked customer is
  /// asked to confirm the timing and venue.
  static bool isConfirmWindow(DateTime? eventDate, DateTime now) {
    if (eventDate == null || eventDate.year <= 1971) return false;
    final days = DateTime.utc(
      eventDate.year,
      eventDate.month,
      eventDate.day,
    ).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
    return days >= 0 && days <= confirmWindowDays;
  }

  static const int confirmWindowDays = 2;

  static String _dateSuffix(DateTime? eventDate) {
    if (eventDate == null || eventDate.year <= 1971) return '';
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final day = eventDate.day.toString();
    final month = months[eventDate.month - 1];
    return ' for $day $month';
  }

  /// Card for enquiry WhatsApp (personalised) or follow-up countdown.
  static CustomerCardContent cardFor({
    required String customerName,
    String? eventTypeLabel,
    DateTime? eventDate,
    bool countdown = false,
    DateTime? now,
    String? websiteUrl,
    String? instagramHandle,
    String? statusValue,
  }) {
    final status = EnquiryStatus.fromValue(statusValue);
    if (status == EnquiryStatus.completed) {
      return CustomerCardContent.thankYou(
        customerName: customerName,
        eventTypeLabel: eventTypeLabel,
      );
    }
    if (countdown || status == EnquiryStatus.approved) {
      final c = CustomerCardContent.countdown(
        customerName: customerName,
        eventTypeLabel: eventTypeLabel,
        eventDate: eventDate,
        now: now ?? DateTime.now(),
      );
      if (c != null) return c;
    }
    return CustomerCardContent.enquiry(
      customerName: customerName,
      eventTypeLabel: eventTypeLabel,
      eventDate: eventDate,
    );
  }

  /// Opens the customer chat with the right prefill, logs contact, then shares
  /// the matching customer card (Android direct-to-chat when possible).
  ///
  /// Pass [context] on Android so the glass WhatsApp / Business picker can show
  /// when both apps are installed.
  static Future<ContactLaunchStatus> open({
    required ContactLauncher launcher,
    required String phone,
    required String customerName,
    BuildContext? context,
    String? enquiryId,
    String? eventTypeLabel,
    DateTime? eventDate,
    bool firstContact = true,

    /// Enquiry status: booked / completed / closed customers get their own wording.
    String? statusValue,
    bool shareCard = true,

    /// Follow Up tab: share countdown (falls back to brand when date unusable).
    bool countdownCard = false,
    DateTime? now,
    String? websiteUrl,
    String? instagramHandle,
    ContactType contactType = ContactType.whatsapp,
    String? messageOverride,
  }) async {
    final text =
        messageOverride ??
        message(
          customerName: customerName,
          firstContact: firstContact,
          eventTypeLabel: eventTypeLabel,
          eventDate: eventDate,
          statusValue: statusValue,
          now: now,
        );

    // Render card when shareCard is on. On Android the first open per device is
    // text-only (+ save contact); the card is used on later opens for that chat.
    Uint8List? png;
    if (shareCard && !kIsWeb) {
      try {
        final content = cardFor(
          customerName: customerName,
          eventTypeLabel: eventTypeLabel,
          eventDate: eventDate,
          countdown: countdownCard,
          now: now,
          websiteUrl: websiteUrl,
          instagramHandle: instagramHandle,
          statusValue: statusValue,
        );
        png = await CustomerCardRenderer.renderPng(content);
      } catch (e, st) {
        Log.w(
          'EnquiryWhatsApp: card render failed',
          data: {'error': e.toString(), 'stack': st.toString()},
        );
      }
    }

    // Android: contact prep + chat (and card when we have one / known chat).
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      final direct = await WhatsAppDirectShare.shareImageToChat(
        launcher: launcher,
        png: png,
        phone: phone,
        text: text,
        context: (context != null && context.mounted) ? context : null,
        customerFullName: customerName,
        eventDate: eventDate,
      );
      if (direct == WhatsAppDirectShareResult.opened ||
          direct == WhatsAppDirectShareResult.textOnly) {
        launcher.recordContact(enquiryId: enquiryId, type: contactType);
        return ContactLaunchStatus.opened;
      }
      if (direct == WhatsAppDirectShareResult.cancelled) {
        return ContactLaunchStatus.failed;
      }
    }

    final status = await launcher.openWhatsAppWithAudit(
      phone,
      prefillText: text,
      enquiryId: enquiryId,
      contactType: contactType,
    );
    if (status == ContactLaunchStatus.opened && png != null && !kIsWeb) {
      await _sharePngAfterChat(png);
    }
    return status;
  }

  static Future<void> _sharePngAfterChat(Uint8List png) async {
    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/we-decor-card.png');
      await file.writeAsBytes(png, flush: true);
      await Share.shareXFiles([XFile(file.path, mimeType: 'image/png', name: 'we-decor-card.png')]);
    } catch (e, st) {
      Log.w(
        'EnquiryWhatsApp: card share-after-chat failed',
        data: {'error': e.toString(), 'stack': st.toString()},
      );
    }
  }
}
