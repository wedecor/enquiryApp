import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/status_vocabulary.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../shared/models/user_model.dart';
import '../../data/checklist_repository.dart';
import '../../data/checklist_templates_repository.dart';
import '../../domain/checklist_item.dart';
import '../../domain/checklist_template.dart';
import 'enquiry_detail_section.dart';

/// Checklist on Approved/Completed bookings — carry, set up, return.
class ChecklistSection extends ConsumerStatefulWidget {
  const ChecklistSection({
    super.key,
    required this.enquiryId,
    required this.enquiryData,
    required this.userRole,
    required this.canEdit,
  });

  final String enquiryId;
  final Map<String, dynamic> enquiryData;
  final UserRole? userRole;
  final bool canEdit;

  @override
  ConsumerState<ChecklistSection> createState() => _ChecklistSectionState();
}

class _ChecklistSectionState extends ConsumerState<ChecklistSection> {
  bool _starting = false;

  bool get _isBooking {
    final s = EnquiryStatus.fromValue(widget.enquiryData['statusValue'] as String?);
    return s == EnquiryStatus.approved || s == EnquiryStatus.completed;
  }

  DateTime? get _eventDate {
    final raw = widget.enquiryData['eventDate'] ?? widget.enquiryData['eventStartDate'];
    if (raw is DateTime) return raw;
    if (raw is Timestamp) return raw.toDate();
    return null;
  }

  bool get _eventDayPassed {
    final event = _eventDate;
    if (event == null) return false;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(event.year, event.month, event.day);
    return today.isAfter(day);
  }

  String get _eventTypeValue {
    final v = (widget.enquiryData['eventTypeValue'] as String?)?.trim();
    if (v != null && v.isNotEmpty) return v;
    return (widget.enquiryData['eventType'] as String?)?.trim() ?? 'default';
  }

  String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  Future<void> _startChecklist() async {
    final uid = _uid;
    if (uid == null || _starting) return;
    setState(() => _starting = true);
    try {
      final items = await ref
          .read(checklistTemplatesRepositoryProvider)
          .resolveItems(_eventTypeValue);
      final n = await ref
          .read(checklistRepositoryProvider)
          .startFromTemplate(enquiryId: widget.enquiryId, templateItems: items, uid: uid);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(n == 0 ? 'Checklist already started or template empty' : 'Added $n items'),
        ),
      );
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _cycle(ChecklistItem item) async {
    final uid = _uid;
    if (uid == null || !widget.canEdit) return;
    await ref
        .read(checklistRepositoryProvider)
        .setStatus(
          enquiryId: widget.enquiryId,
          itemId: item.id,
          status: item.status.nextForward,
          uid: uid,
        );
  }

  Future<void> _pickStatus(ChecklistItem item) async {
    final uid = _uid;
    if (uid == null || !widget.canEdit) return;
    final chosen = await showModalBottomSheet<ChecklistItemStatus>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final s in ChecklistItemStatus.values)
              ListTile(
                title: Text(_labelFor(s)),
                trailing: item.status == s ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(ctx, s),
              ),
          ],
        ),
      ),
    );
    if (chosen == null) return;
    await ref
        .read(checklistRepositoryProvider)
        .setStatus(enquiryId: widget.enquiryId, itemId: item.id, status: chosen, uid: uid);
  }

  String _labelFor(ChecklistItemStatus s) {
    switch (s) {
      case ChecklistItemStatus.todo:
        return 'To do';
      case ChecklistItemStatus.packed:
        return 'Packed';
      case ChecklistItemStatus.loaded:
        return 'Loaded';
      case ChecklistItemStatus.setup:
        return 'Set up';
      case ChecklistItemStatus.returned:
        return 'Returned';
      case ChecklistItemStatus.skipped:
        return 'Not needed';
    }
  }

  Future<void> _addItem(List<ChecklistItem> existing) async {
    final uid = _uid;
    if (uid == null || !widget.canEdit) return;
    final controller = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add checklist item'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: ChecklistItem.maxNameLen,
          decoration: const InputDecoration(hintText: 'Item name'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add')),
        ],
      ),
    );
    if (ok != true || controller.text.trim().isEmpty) return;
    await ref
        .read(checklistRepositoryProvider)
        .upsertItem(
          enquiryId: widget.enquiryId,
          name: controller.text.trim(),
          qty: 1,
          order: existing.isEmpty
              ? 0
              : existing.map((e) => e.order).reduce((a, b) => a > b ? a : b) + 1,
          uid: uid,
        );
  }

  Future<void> _saveAsTemplate(List<ChecklistItem> items) async {
    final uid = _uid;
    if (uid == null || widget.userRole != UserRole.admin) return;
    await ref
        .read(checklistTemplatesRepositoryProvider)
        .saveFromChecklistItems(eventTypeValue: _eventTypeValue, items: items, uid: uid);
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('Saved as template for $_eventTypeValue')));
  }

  Future<void> _addFromTemplate(List<ChecklistItem> existing) async {
    final uid = _uid;
    if (uid == null || !widget.canEdit) return;
    final templatesAsync = ref.read(checklistTemplatesListProvider);
    final templates = templatesAsync.asData?.value;
    if (templates == null) {
      // Force a load once if the stream hasn't emitted yet.
      await ref.read(checklistTemplatesListProvider.future);
    }
    final list =
        ref.read(checklistTemplatesListProvider).asData?.value ?? const <ChecklistTemplate>[];
    if (!mounted) return;
    if (list.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('No checklist templates yet')));
      return;
    }
    final chosen = await showModalBottomSheet<ChecklistTemplate>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text('Add items from template…', style: Theme.of(ctx).textTheme.titleMedium),
            ),
            for (final t in list)
              ListTile(
                title: Text(
                  t.eventTypeValue == ChecklistTemplate.defaultId ? 'Default' : t.eventTypeValue,
                ),
                subtitle: Text('${t.items.length} items'),
                onTap: () => Navigator.pop(ctx, t),
              ),
          ],
        ),
      ),
    );
    if (chosen == null) return;
    final n = await ref
        .read(checklistRepositoryProvider)
        .appendFromTemplate(
          enquiryId: widget.enquiryId,
          templateItems: chosen.items,
          existing: existing,
          uid: uid,
        );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(n == 0 ? 'No new items (all names already on the list)' : 'Added $n items'),
      ),
    );
  }

  Future<void> _onReorder(List<ChecklistItem> items, int oldIndex, int newIndex) async {
    final uid = _uid;
    if (uid == null || !widget.canEdit) return;
    if (newIndex > oldIndex) newIndex -= 1;
    final reordered = [...items];
    final moved = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, moved);
    await ref
        .read(checklistRepositoryProvider)
        .reorder(
          enquiryId: widget.enquiryId,
          orderedIds: reordered.map((e) => e.id).toList(),
          uid: uid,
        );
  }

  @override
  Widget build(BuildContext context) {
    if (!_isBooking) return const SizedBox.shrink();
    final asyncItems = ref.watch(checklistItemsProvider(widget.enquiryId));
    return asyncItems.when(
      loading: () => const EnquiryDetailSection(
        eyebrow: 'Ops',
        title: 'Checklist',
        children: [LinearProgressIndicator()],
      ),
      error: (e, _) => EnquiryDetailSection(
        eyebrow: 'Ops',
        title: 'Checklist',
        children: [Text('Could not load checklist: $e')],
      ),
      data: (items) {
        final progress = ChecklistProgress.fromItems(items, eventDayPassed: _eventDayPassed);
        final theme = Theme.of(context);
        return EnquiryDetailSection(
          eyebrow: 'Ops',
          title: 'Checklist',
          trailing: widget.canEdit
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (items.isNotEmpty)
                      IconButton(
                        tooltip: 'Add items from template…',
                        icon: const Icon(Icons.playlist_add),
                        onPressed: () => _addFromTemplate(items),
                      ),
                    IconButton(
                      tooltip: 'Add item',
                      icon: const Icon(Icons.add),
                      onPressed: () => _addItem(items),
                    ),
                  ],
                )
              : null,
          children: [
            if (items.isEmpty) ...[
              Text('No checklist yet for this booking.', style: theme.textTheme.bodyMedium),
              if (widget.canEdit) ...[
                const SizedBox(height: AppTokens.space3),
                FilledButton.tonal(
                  onPressed: _starting ? null : _startChecklist,
                  child: Text(_starting ? 'Starting…' : 'Start checklist'),
                ),
              ],
            ] else ...[
              Text(
                '${progress.packed} / ${progress.total} packed · ${progress.done} done',
                style: theme.textTheme.labelLarge,
              ),
              const SizedBox(height: AppTokens.space2),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: progress.total == 0 ? 0 : progress.packed / progress.total,
                  minHeight: 6,
                ),
              ),
              if (progress.unreturned > 0) ...[
                const SizedBox(height: AppTokens.space3),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(AppTokens.space3),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.errorContainer.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(AppTokens.space2),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.warning_amber_rounded, color: theme.colorScheme.error),
                      const SizedBox(width: AppTokens.space2),
                      Expanded(
                        child: Text(
                          '${progress.unreturned} items not returned',
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                      ),
                      if (widget.canEdit)
                        TextButton(
                          onPressed: () async {
                            final uid = _uid;
                            if (uid == null) return;
                            await ref
                                .read(checklistRepositoryProvider)
                                .markAllReturned(
                                  enquiryId: widget.enquiryId,
                                  items: items,
                                  uid: uid,
                                );
                          },
                          child: const Text('Mark all returned'),
                        ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: AppTokens.space3),
              if (widget.canEdit)
                ReorderableListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  buildDefaultDragHandles: false,
                  itemCount: items.length,
                  onReorder: (oldIndex, newIndex) => _onReorder(items, oldIndex, newIndex),
                  itemBuilder: (context, index) {
                    final item = items[index];
                    return ReorderableDelayedDragStartListener(
                      key: ValueKey(item.id),
                      index: index,
                      child: _ChecklistTile(
                        item: item,
                        statusLabel: _labelFor(item.status),
                        highlightUnreturned: item.status.isUnreturned && _eventDayPassed,
                        onTap: () => _cycle(item),
                        onLongPress: () => _pickStatus(item),
                        dragHandle: true,
                      ),
                    );
                  },
                )
              else
                for (final item in items)
                  _ChecklistTile(
                    key: ValueKey(item.id),
                    item: item,
                    statusLabel: _labelFor(item.status),
                    highlightUnreturned: item.status.isUnreturned && _eventDayPassed,
                  ),
              if (widget.userRole == UserRole.admin) ...[
                const SizedBox(height: AppTokens.space2),
                TextButton.icon(
                  onPressed: () => _saveAsTemplate(items),
                  icon: const Icon(Icons.save_outlined),
                  label: const Text('Save as template'),
                ),
              ],
            ],
          ],
        );
      },
    );
  }
}

class _ChecklistTile extends StatelessWidget {
  const _ChecklistTile({
    super.key,
    required this.item,
    required this.statusLabel,
    this.highlightUnreturned = false,
    this.onTap,
    this.onLongPress,
    this.dragHandle = false,
  });

  final ChecklistItem item;
  final String statusLabel;
  final bool highlightUnreturned;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool dragHandle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: dragHandle
          ? Icon(Icons.drag_handle, color: theme.colorScheme.onSurfaceVariant)
          : null,
      title: Text('${item.name}${item.qty > 1 ? ' ×${item.qty}' : ''}'),
      subtitle: item.note != null && item.note!.isNotEmpty ? Text(item.note!) : null,
      trailing: Chip(
        label: Text(statusLabel),
        visualDensity: VisualDensity.compact,
        backgroundColor: highlightUnreturned ? theme.colorScheme.errorContainer : null,
      ),
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}
