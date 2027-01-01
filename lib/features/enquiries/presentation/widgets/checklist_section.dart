import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/status_vocabulary.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../shared/models/user_model.dart';
import '../../data/checklist_repository.dart';
import '../../data/checklist_templates_repository.dart';
import '../../domain/checklist_item.dart';
import '../../domain/checklist_template.dart';
import 'enquiry_detail_section.dart';

/// Items list on Approved/Completed bookings — name + quantity only.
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

  String get _eventTypeValue {
    final v = (widget.enquiryData['eventTypeValue'] as String?)?.trim();
    if (v != null && v.isNotEmpty) return v;
    return (widget.enquiryData['eventType'] as String?)?.trim() ?? 'default';
  }

  String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  /// Starts an empty list from this event type's template (or the default one).
  Future<void> _useTemplate() async {
    final uid = _uid;
    if (uid == null || !widget.canEdit || _starting) return;
    setState(() => _starting = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final templateItems = await ref
          .read(checklistTemplatesRepositoryProvider)
          .resolveItems(_eventTypeValue);
      final added = templateItems.isEmpty
          ? 0
          : await ref
                .read(checklistRepositoryProvider)
                .startFromTemplate(
                  enquiryId: widget.enquiryId,
                  templateItems: templateItems,
                  uid: uid,
                );
      if (added == 0) {
        messenger.showSnackBar(const SnackBar(content: Text('No item template yet')));
      }
    } catch (_) {
      messenger.showSnackBar(const SnackBar(content: Text('Could not add the template items')));
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _addOrEditItem(List<ChecklistItem> existing, {ChecklistItem? existingItem}) async {
    final uid = _uid;
    if (uid == null || !widget.canEdit) return;
    final nameController = TextEditingController(text: existingItem?.name ?? '');
    final qtyController = TextEditingController(text: '${existingItem?.qty ?? 1}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existingItem == null ? 'Add item' : 'Edit item'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              autofocus: true,
              maxLength: ChecklistItem.maxNameLen,
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            TextField(
              controller: qtyController,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: const InputDecoration(labelText: 'Quantity'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true) return;
    final name = nameController.text.trim();
    if (name.isEmpty) return;
    final qty = int.tryParse(qtyController.text.trim()) ?? 1;
    await ref
        .read(checklistRepositoryProvider)
        .upsertItem(
          enquiryId: widget.enquiryId,
          itemId: existingItem?.id,
          name: name,
          qty: qty.clamp(1, ChecklistItem.maxQty),
          order:
              existingItem?.order ??
              (existing.isEmpty
                  ? 0
                  : existing.map((e) => e.order).reduce((a, b) => a > b ? a : b) + 1),
          uid: uid,
        );
  }

  Future<void> _deleteItem(ChecklistItem item) async {
    final uid = _uid;
    if (uid == null || !widget.canEdit) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete item?'),
        content: Text(item.name),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    await ref
        .read(checklistRepositoryProvider)
        .deleteItem(enquiryId: widget.enquiryId, itemId: item.id);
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
    if (templatesAsync.asData?.value == null) {
      await ref.read(checklistTemplatesListProvider.future);
    }
    final list =
        ref.read(checklistTemplatesListProvider).asData?.value ?? const <ChecklistTemplate>[];
    if (!mounted) return;
    if (list.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('No item templates yet')));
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
        title: 'Items',
        children: [LinearProgressIndicator()],
      ),
      error: (e, _) => EnquiryDetailSection(
        eyebrow: 'Ops',
        title: 'Items',
        children: [Text('Could not load items: $e')],
      ),
      data: (items) {
        final theme = Theme.of(context);
        return EnquiryDetailSection(
          eyebrow: 'Ops',
          title: 'Items',
          trailing: widget.canEdit
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Add items from template…',
                      icon: const Icon(Icons.playlist_add),
                      onPressed: () => _addFromTemplate(items),
                    ),
                    IconButton(
                      tooltip: 'Add item',
                      icon: const Icon(Icons.add),
                      onPressed: () => _addOrEditItem(items),
                    ),
                  ],
                )
              : null,
          children: [
            if (_starting)
              const Padding(
                padding: EdgeInsets.only(bottom: AppTokens.space3),
                child: LinearProgressIndicator(),
              ),
            if (items.isEmpty) ...[
              Text('Add the items needed for this event', style: theme.textTheme.bodyMedium),
              if (widget.canEdit) ...[
                const SizedBox(height: AppTokens.space2),
                Wrap(
                  spacing: AppTokens.space2,
                  runSpacing: AppTokens.space2,
                  children: [
                    OutlinedButton(
                      onPressed: () => _addOrEditItem(items),
                      child: const Text('Add item'),
                    ),
                    OutlinedButton(
                      onPressed: _starting ? null : _useTemplate,
                      child: const Text('Use template'),
                    ),
                  ],
                ),
              ],
            ] else ...[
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
                      child: _ItemTile(
                        item: item,
                        canEdit: true,
                        onEdit: () => _addOrEditItem(items, existingItem: item),
                        onDelete: () => _deleteItem(item),
                      ),
                    );
                  },
                )
              else
                for (final item in items)
                  _ItemTile(key: ValueKey(item.id), item: item, canEdit: false),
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

class _ItemTile extends StatelessWidget {
  const _ItemTile({
    super.key,
    required this.item,
    required this.canEdit,
    this.onEdit,
    this.onDelete,
  });

  final ChecklistItem item;
  final bool canEdit;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: canEdit ? Icon(Icons.drag_handle, color: theme.colorScheme.onSurfaceVariant) : null,
      title: Text(item.name),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('× ${item.qty}', style: theme.textTheme.titleMedium),
          if (canEdit) ...[
            IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit_outlined), onPressed: onEdit),
            IconButton(
              tooltip: 'Delete',
              icon: const Icon(Icons.delete_outline),
              onPressed: onDelete,
            ),
          ],
        ],
      ),
    );
  }
}
