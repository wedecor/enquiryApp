import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/status_vocabulary.dart';
import '../../../../core/services/firestore_service.dart' show EnquiryScope;
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../ui/components/glass_page_scaffold.dart';
import '../../../../ui/components/glass_state_message.dart';
import '../../../enquiries/data/enquiry_repository.dart';
import '../../../enquiries/domain/event_functions.dart';
import '../../../enquiries/presentation/widgets/lost_reason_sheet.dart';
import '../dashboard_providers.dart';
import '../widgets/dashboard_enquiry_utils.dart';

/// One past-dated open enquiry: document id + data.
typedef PastDatedEnquiry = ({String id, Map<String, dynamic> data});

/// Admin viewer uid + optional assignee filter (the dashboard's "Mine").
typedef PastDatedEnquiriesKey = ({String? viewerUid, String? assigneeId});

/// Open enquiries (New / In Talks) whose dates have all passed, oldest first,
/// from the admin's live active feed.
final pastDatedOpenEnquiriesProvider = Provider.autoDispose
    .family<AsyncValue<List<PastDatedEnquiry>>, PastDatedEnquiriesKey>((ref, key) {
      final feed = ref.watch(
        roleScopedEnquiriesProvider((
          isAdmin: true,
          uid: key.viewerUid,
          scope: EnquiryScope.active,
        )),
      );
      return feed.whenData(
        (docs) => pastDatedOpenEnquiries(docs, now: DateTime.now(), assigneeId: key.assigneeId),
      );
    });

/// [docs] that are past-dated and open (optionally only [assigneeId]'s), oldest event first.
List<PastDatedEnquiry> pastDatedOpenEnquiries(
  Iterable<QueryDocumentSnapshot<Object?>> docs, {
  required DateTime now,
  String? assigneeId,
}) {
  final rows = <PastDatedEnquiry>[
    for (final doc in docs)
      if (doc.data() case final Map<String, dynamic> data
          when isPastDatedOpenEnquiry(data, now) &&
              (assigneeId == null || data['assignedTo'] == assigneeId))
        (id: doc.id, data: data),
  ];
  rows.sort((a, b) => (_lastDay(a.data) ?? DateTime(0)).compareTo(_lastDay(b.data) ?? DateTime(0)));
  return rows;
}

DateTime? _lastDay(Map<String, dynamic> data) {
  final functions = functionsOf(data);
  return functions.isEmpty ? null : functions.last.day;
}

String _countLabel(int n) => '$n open ${n == 1 ? 'enquiry' : 'enquiries'}';

/// Banner on the admin Follow Up tab leading to [PastDatedEnquiriesScreen].
class PastDatedEnquiriesBanner extends StatelessWidget {
  const PastDatedEnquiriesBanner({super.key, required this.count, required this.onReview});

  final int count;
  final VoidCallback onReview;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppTokens.space4,
        AppTokens.space2,
        AppTokens.space4,
        AppTokens.space1,
      ),
      child: Material(
        color: cs.errorContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          key: const ValueKey('past-dated-banner'),
          borderRadius: BorderRadius.circular(12),
          onTap: onReview,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppTokens.space3,
              vertical: AppTokens.space2,
            ),
            child: Row(
              children: [
                Icon(Icons.event_busy_outlined, color: cs.error, size: 20),
                const SizedBox(width: AppTokens.space2),
                Expanded(
                  child: Text(
                    '${_countLabel(count)} with past dates',
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ),
                Text(
                  'Review',
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(color: cs.primary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Admin screen: pick past-dated open enquiries and close them as lost with
/// one reason.
class PastDatedEnquiriesScreen extends ConsumerStatefulWidget {
  const PastDatedEnquiriesScreen({super.key, required this.viewerUid, this.assigneeId});

  /// Signed-in admin (also recorded as the status changer).
  final String viewerUid;

  /// Only this assignee's enquiries (dashboard "Mine"); null = everyone's.
  final String? assigneeId;

  @override
  ConsumerState<PastDatedEnquiriesScreen> createState() => _PastDatedEnquiriesScreenState();
}

class _PastDatedEnquiriesScreenState extends ConsumerState<PastDatedEnquiriesScreen> {
  static const String _closeStatus = 'closed_lost';

  final Set<String> _selected = {};
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final rowsAsync = ref.watch(
      pastDatedOpenEnquiriesProvider((viewerUid: widget.viewerUid, assigneeId: widget.assigneeId)),
    );
    return GlassPageScaffold(
      eyebrow: 'Follow Up',
      title: 'Past dates',
      body: rowsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => GlassStateMessage(
          icon: Icons.error_outline_rounded,
          title: 'Could not load enquiries',
          message: error.toString(),
          color: Theme.of(context).colorScheme.error,
        ),
        data: (rows) => rows.isEmpty
            ? const GlassStateMessage(
                icon: Icons.check_circle_outline_rounded,
                title: 'No open enquiries with past dates',
              )
            : _buildList(context, rows),
      ),
    );
  }

  Widget _buildList(BuildContext context, List<PastDatedEnquiry> rows) {
    final ids = {for (final r in rows) r.id};
    _selected.retainAll(ids);
    final allSelected = _selected.length == rows.length;
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppTokens.space4,
            AppTokens.space2,
            AppTokens.space2,
            0,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text('${_countLabel(rows.length)} with past dates', style: t.titleSmall),
              ),
              TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                        if (allSelected) {
                          _selected.clear();
                        } else {
                          _selected.addAll(ids);
                        }
                      }),
                child: Text(allSelected ? 'Select none' : 'Select all'),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final row = rows[index];
              final data = row.data;
              final name = (data['customerName'] as String?)?.trim();
              final status = EnquiryStatus.fromValue(data['statusValue'] as String?)?.label;
              final assignee = (data['assigneeName'] as String?)?.trim();
              final subtitle = [
                'Event ${formatDateLabel(_lastDay(data))}',
                ?status,
                (assignee == null || assignee.isEmpty) ? 'Unassigned' : assignee,
              ].join(' · ');
              return CheckboxListTile(
                key: ValueKey('past-dated-${row.id}'),
                value: _selected.contains(row.id),
                onChanged: _busy
                    ? null
                    : (checked) => setState(() {
                        if (checked ?? false) {
                          _selected.add(row.id);
                        } else {
                          _selected.remove(row.id);
                        }
                      }),
                title: Text((name == null || name.isEmpty) ? 'Unnamed' : name),
                subtitle: Text(subtitle, style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                controlAffinity: ListTileControlAffinity.leading,
              );
            },
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(AppTokens.space4),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey('past-dated-close'),
                onPressed: _selected.isEmpty || _busy ? null : () => _closeSelected(rows),
                icon: _busy
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.archive_outlined),
                label: Text(
                  _selected.isEmpty
                      ? 'Select enquiries to close'
                      : 'Close ${_selected.length} as lost',
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _closeSelected(List<PastDatedEnquiry> rows) async {
    final ids = [
      for (final r in rows)
        if (_selected.contains(r.id)) r.id,
    ];
    if (ids.isEmpty) return;

    final prompt = await promptLostReasonIfNeeded(context, _closeStatus);
    if (!prompt.proceed || !mounted) return;

    setState(() => _busy = true);
    final failed = await ref
        .read(enquiryRepositoryProvider)
        .updateStatusForMany(
          ids: ids,
          nextStatus: _closeStatus,
          userId: widget.viewerUid,
          lostReason: prompt.choice,
        );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _selected
        ..clear()
        ..addAll(failed);
    });

    final closed = ids.length - failed.length;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          failed.isEmpty
              ? 'Closed $closed ${closed == 1 ? 'enquiry' : 'enquiries'} as lost'
              : 'Closed $closed of ${ids.length}. ${failed.length} could not be closed — '
                    'they are still selected, try again.',
        ),
        backgroundColor: failed.isEmpty ? AppColorScheme.snackSuccess : AppColorScheme.snackError,
      ),
    );
  }
}
