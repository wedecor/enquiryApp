import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../../core/providers/role_provider.dart';
import '../../../../core/services/contact_log_service.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../ui/components/glass_dialog.dart';
import '../../../dashboard/presentation/widgets/dashboard_enquiry_utils.dart';
import '../../../reengagement/domain/occasion_reminder.dart';
import '../../data/follow_up_service.dart';
import '../../domain/follow_up.dart';
import 'enquiry_detail_section.dart';

/// "Call back on" for an open (New / In Talks) enquiry.
class FollowUpSection extends ConsumerStatefulWidget {
  const FollowUpSection({
    super.key,
    required this.enquiryId,
    required this.enquiryData,
    required this.canAct,
  });

  final String enquiryId;
  final Map<String, dynamic> enquiryData;

  /// Admin or the assigned staff member (the rules enforce the same).
  final bool canAct;

  /// Shown for New / In Talks. Approved and closed enquiries hide the section.
  static bool shouldShow(Map<String, dynamic> data) {
    return FollowUpInfo.isEligibleStatus(data['statusValue'] as String?);
  }

  @override
  ConsumerState<FollowUpSection> createState() => _FollowUpSectionState();
}

class _FollowUpSectionState extends ConsumerState<FollowUpSection> {
  bool _busy = false;

  Future<void> _run(Future<void> Function(String userId) action, String done) async {
    final userId = ref.read(currentUserWithFirestoreProvider).valueOrNull?.uid;
    if (userId == null || _busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action(userId);
      messenger.showSnackBar(SnackBar(content: Text(done)));
    } catch (e) {
      messenger.showSnackBar(const SnackBar(content: Text('Could not update the follow-up')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _complete(FollowUpInfo info) => _run(
    (userId) => ref
        .read(followUpServiceProvider)
        .complete(
          enquiryId: widget.enquiryId,
          userId: userId,
          enquiryData: widget.enquiryData,
          previousDueAt: info.dueAt,
        ),
    'Callback marked done',
  );

  /// Spoke to them outside the app (another phone, WhatsApp on the laptop, in person).
  Future<void> _logContact() => _run((_) async {
    final ok = await ref
        .read(contactLogServiceProvider)
        .record(enquiryId: widget.enquiryId, type: ContactType.manual);
    if (!ok) throw StateError('contact not saved');
  }, 'Saved as contacted');

  DateTime? _eventDay() {
    final upcoming = earliestUpcomingFollowUpDay(widget.enquiryData, DateTime.now());
    if (upcoming != null) {
      return DateTime(upcoming.year, upcoming.month, upcoming.day);
    }
    final raw = widget.enquiryData['eventDate'];
    final date = raw is Timestamp
        ? raw.toDate()
        : raw is DateTime
        ? raw
        : null;
    if (date == null) return null;
    final ist = IstDate.calendar(date);
    return DateTime(ist.year, ist.month, ist.day);
  }

  DateTime _today() {
    final today = IstDate.calendar(DateTime.now());
    return DateTime(today.year, today.month, today.day);
  }

  /// Earlier of the event day and 365 days from today. Rules reject dates past 400 days.
  DateTime _callbackLastDate() {
    final cap = _today().add(const Duration(days: 365));
    final eventDay = _eventDay();
    if (eventDay == null || eventDay.isAfter(cap)) return cap;
    return eventDay;
  }

  bool get _canPickLaterDay {
    final tomorrow = _today().add(const Duration(days: 1));
    return !_callbackLastDate().isBefore(tomorrow);
  }

  bool get _eventIsTodayOrPast {
    final eventDay = _eventDay();
    if (eventDay == null) return false;
    return !eventDay.isAfter(_today());
  }

  Future<void> _reschedule(FollowUpInfo info) async {
    final tomorrow = _today().add(const Duration(days: 1));
    final last = _callbackLastDate();
    if (last.isBefore(tomorrow)) return;
    final date = await showDatePicker(
      context: context,
      initialDate: tomorrow,
      firstDate: tomorrow,
      lastDate: last,
      helpText: 'Call back on',
    );
    if (date == null || !mounted) return;
    final dueAt = IstDate.startOfDay(date.year, date.month, date.day).add(const Duration(hours: 9));
    final note = await _askNote(date);
    if (note == null || !mounted) return;
    await _run(
      (userId) => ref
          .read(followUpServiceProvider)
          .reschedule(
            enquiryId: widget.enquiryId,
            userId: userId,
            dueAt: dueAt,
            previousDueAt: isCallbackOpen(widget.enquiryData) ? info.dueAt : null,
            note: note,
          ),
      'Callback set for ${DateFormat('d MMM').format(date)}',
    );
  }

  /// Returns the note ('' for none), or null when cancelled.
  Future<String?> _askNote(DateTime date) {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (context) => GlassDialog(
        icon: Icons.event_repeat_rounded,
        title: 'Callback ${DateFormat('d MMM').format(date)}',
        content: TextField(
          controller: controller,
          maxLength: FollowUpService.maxNoteLength,
          maxLines: 2,
          decoration: const InputDecoration(
            labelText: 'Note (optional)',
            hintText: 'e.g. Customer asked to call after 6 pm',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final info = FollowUpInfo.fromData(widget.enquiryData);
    final set = isCallbackOpen(widget.enquiryData);
    final due = set ? info.dueAt : null;
    String? dueLabel(String pattern) {
      if (due == null) return null;
      final ist = IstDate.calendar(due);
      return DateFormat(pattern).format(DateTime(ist.year, ist.month, ist.day));
    }

    final details = <String>[
      if (dueLabel('EEE d MMM') != null) dueLabel('EEE d MMM')!,
      if (set && info.note != null && info.note!.trim().isNotEmpty) info.note!.trim(),
    ];

    return EnquiryDetailSection(
      eyebrow: 'Follow-up',
      title: dueLabel('d MMM') != null ? 'Call back ${dueLabel('d MMM')}' : 'Call back',
      children: [
        for (final line in details)
          Padding(
            padding: const EdgeInsets.only(bottom: AppTokens.space1),
            child: Text(line, style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
          ),
        if (widget.canAct) ...[
          const SizedBox(height: AppTokens.space2),
          Wrap(
            spacing: AppTokens.space2,
            runSpacing: AppTokens.space2,
            children: [
              if (!set)
                FilledButton.tonal(
                  onPressed: _busy ? null : _logContact,
                  child: const Text('I spoke to them'),
                ),
              if (!set && !_eventIsTodayOrPast)
                OutlinedButton(
                  onPressed: _busy ? null : () => _reschedule(info),
                  child: const Text('Call back on…'),
                ),
              if (set) ...[
                FilledButton.tonal(
                  onPressed: _busy ? null : () => _complete(info),
                  child: const Text('Done'),
                ),
                if (_canPickLaterDay)
                  OutlinedButton(
                    onPressed: _busy ? null : () => _reschedule(info),
                    child: const Text('Change date'),
                  ),
              ],
            ],
          ),
        ],
      ],
    );
  }
}
