import 'dart:typed_data';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';

import '../../../../core/theme/tokens.dart';
import '../../../../features/admin/dropdowns/domain/dropdown_item.dart';
import '../../../../features/admin/dropdowns/presentation/dropdown_providers.dart';
import '../../data/expenses_repository.dart';
import '../../domain/expense.dart';
import 'enquiry_detail_section.dart';
import 'enquiry_storage_image.dart';

String _contentTypeFor(String fileName) {
  final extension = fileName.split('.').last.toLowerCase();
  switch (extension) {
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'png':
      return 'image/png';
    case 'webp':
      return 'image/webp';
    default:
      return 'image/jpeg';
  }
}

/// Admin-only expenses + profit card for a booking.
class ExpensesSection extends ConsumerStatefulWidget {
  const ExpensesSection({super.key, required this.enquiryId, required this.enquiryData});

  final String enquiryId;
  final Map<String, dynamic> enquiryData;

  @override
  ConsumerState<ExpensesSection> createState() => _ExpensesSectionState();
}

class _ExpensesSectionState extends ConsumerState<ExpensesSection> {
  bool _nudgeDismissed = false;

  double? get _totalCost {
    final v = widget.enquiryData['totalCost'];
    return v is num ? v.toDouble() : null;
  }

  double get _expenseTotal {
    final v = widget.enquiryData['expenseTotal'];
    return v is num ? v.toDouble() : 0;
  }

  int get _expenseCount {
    final v = widget.enquiryData['expenseCount'];
    return v is num ? v.toInt() : 0;
  }

  bool get _expensesNotNeeded => widget.enquiryData['expensesNotNeeded'] == true;

  bool get _isCompleted {
    final s = (widget.enquiryData['statusValue'] as String?)?.toLowerCase() ?? '';
    return s == 'completed';
  }

  @override
  Widget build(BuildContext context) {
    final expensesAsync = ref.watch(enquiryExpensesProvider(widget.enquiryId));
    final summary = ExpenseProfitSummary.fromTotals(
      totalCost: _totalCost,
      expenseTotal: _expenseTotal,
      expenseCount: _expenseCount,
    );
    final showNudge = _isCompleted && _expenseCount == 0 && !_expensesNotNeeded && !_nudgeDismissed;

    return EnquiryDetailSection(
      eyebrow: 'Admin only',
      title: 'Expenses',
      trailing: TextButton.icon(
        onPressed: () => _openEditor(context),
        icon: const Icon(Icons.add, size: 18),
        label: const Text('Add'),
      ),
      children: [
        if (showNudge) ...[
          _NudgeBanner(
            onAdd: () => _openEditor(context),
            onDismiss: () async {
              setState(() => _nudgeDismissed = true);
              await ref
                  .read(expensesRepositoryProvider)
                  .setExpensesNotNeeded(enquiryId: widget.enquiryId, value: true);
            },
          ),
          const SizedBox(height: AppTokens.space3),
        ],
        _ProfitCard(summary: summary),
        const SizedBox(height: AppTokens.space3),
        expensesAsync.when(
          loading: () => const LinearProgressIndicator(minHeight: 2),
          error: (e, _) => Text(
            'Could not load expenses.',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error),
          ),
          data: (items) {
            if (items.isEmpty) {
              return Text(
                'No expenses yet.',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              );
            }
            return Column(
              children: [
                for (var i = 0; i < items.length; i++) ...[
                  if (i > 0) const Divider(height: AppTokens.space4),
                  _ExpenseRow(
                    expense: items[i],
                    onEdit: () => _openEditor(context, existing: items[i]),
                    onDelete: () => _confirmDelete(items[i]),
                  ),
                ],
              ],
            );
          },
        ),
      ],
    );
  }

  Future<void> _confirmDelete(Expense expense) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete expense?'),
        content: Text(
          'Remove ₹${expense.amount.toStringAsFixed(0)} (${expense.category})?'
          '${expense.billPath != null ? '\nThe bill photo will also be deleted.' : ''}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await ref
        .read(expensesRepositoryProvider)
        .deleteExpense(
          enquiryId: widget.enquiryId,
          expenseId: expense.id,
          billPath: expense.billPath,
        );
  }

  Future<void> _openEditor(BuildContext context, {Expense? existing}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _ExpenseEditorSheet(enquiryId: widget.enquiryId, existing: existing),
    );
  }
}

class _NudgeBanner extends StatelessWidget {
  const _NudgeBanner({required this.onAdd, required this.onDismiss});

  final VoidCallback onAdd;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.secondaryContainer.withValues(alpha: 0.5),
      borderRadius: BorderRadius.circular(AppTokens.radiusMedium),
      child: Padding(
        padding: const EdgeInsets.all(AppTokens.space3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'No expenses recorded for this event — add them',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: AppTokens.space2),
            Row(
              children: [
                TextButton(onPressed: onAdd, child: const Text('Add expense')),
                TextButton(onPressed: onDismiss, child: const Text('Not needed')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ProfitCard extends StatelessWidget {
  const _ProfitCard({required this.summary});

  final ExpenseProfitSummary summary;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final fmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 0);
    if (summary.charged == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Expenses: ${fmt.format(summary.expenseTotal)}', style: t.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Add the booking amount to see profit',
            style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Charged ${fmt.format(summary.charged)} − Expenses ${fmt.format(summary.expenseTotal)}',
          style: t.bodyMedium,
        ),
        const SizedBox(height: 4),
        Text(
          'Profit ${fmt.format(summary.profit ?? 0)}'
          '${summary.marginPercent != null ? ' · ${summary.marginPercent!.toStringAsFixed(0)}% margin' : ''}',
          style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
      ],
    );
  }
}

class _ExpenseRow extends StatelessWidget {
  const _ExpenseRow({required this.expense, required this.onEdit, required this.onDelete});

  final Expense expense;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final fmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 0);
    final dateFmt = DateFormat('d MMM yyyy');
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (expense.billPath != null && expense.billPath!.isNotEmpty) ...[
          SizedBox(
            width: 48,
            height: 48,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: EnquiryStorageImage(imageRef: expense.billPath!),
            ),
          ),
          const SizedBox(width: AppTokens.space3),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${fmt.format(expense.amount)} · ${expense.category}',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              Text(
                [
                  dateFmt.format(expense.date),
                  expense.mode.label,
                  if (expense.paidTo != null && expense.paidTo!.isNotEmpty) expense.paidTo!,
                ].join(' · '),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (expense.note != null && expense.note!.isNotEmpty)
                Text(expense.note!, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
        IconButton(icon: const Icon(Icons.edit_outlined, size: 20), onPressed: onEdit),
        IconButton(icon: const Icon(Icons.delete_outline, size: 20), onPressed: onDelete),
      ],
    );
  }
}

class _ExpenseEditorSheet extends ConsumerStatefulWidget {
  const _ExpenseEditorSheet({required this.enquiryId, this.existing});

  final String enquiryId;
  final Expense? existing;

  @override
  ConsumerState<_ExpenseEditorSheet> createState() => _ExpenseEditorSheetState();
}

class _ExpenseEditorSheetState extends ConsumerState<_ExpenseEditorSheet> {
  late final TextEditingController _amount;
  late final TextEditingController _paidTo;
  late final TextEditingController _note;
  late DateTime _date;
  late ExpenseMode _mode;
  String? _category;
  String? _billPath;
  Uint8List? _pendingBytes;
  String? _pendingName;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _amount = TextEditingController(
      text: e != null
          ? e.amount.toStringAsFixed(e.amount.truncateToDouble() == e.amount ? 0 : 2)
          : '',
    );
    _paidTo = TextEditingController(text: e?.paidTo ?? '');
    _note = TextEditingController(text: e?.note ?? '');
    _date = e?.date ?? DateTime.now();
    _mode = e?.mode ?? ExpenseMode.cash;
    _category = e?.category;
    _billPath = e?.billPath;
  }

  @override
  void dispose() {
    _amount.dispose();
    _paidTo.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pickBill() async {
    final picker = ImagePicker();
    final file = await picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 70,
      maxWidth: 1600,
    );
    if (file == null) return;
    final bytes = await file.readAsBytes();
    setState(() {
      _pendingBytes = bytes;
      _pendingName = file.name;
    });
  }

  Future<void> _save() async {
    final amount = double.tryParse(_amount.text.trim().replaceAll(',', ''));
    if (!Expense.isValidAmount(amount)) {
      setState(() => _error = 'Enter an amount between ₹1 and ₹10,00,000');
      return;
    }
    if (_category == null || _category!.trim().isEmpty) {
      setState(() => _error = 'Pick a category');
      return;
    }
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) {
      setState(() => _error = 'Not signed in');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final repo = ref.read(expensesRepositoryProvider);
      var billPath = _billPath;
      if (_pendingBytes != null && _pendingName != null) {
        billPath = await repo.uploadBillPhoto(
          enquiryId: widget.enquiryId,
          bytes: _pendingBytes!,
          fileName: _pendingName!,
          contentType: _contentTypeFor(_pendingName!),
        );
      }
      final draft = Expense(
        id: widget.existing?.id ?? '',
        amount: amount!,
        category: _category!.trim(),
        paidTo: _paidTo.text.trim().isEmpty ? null : _paidTo.text.trim(),
        date: _date,
        mode: _mode,
        note: _note.text.trim().isEmpty ? null : _note.text.trim(),
        billPath: billPath,
      );
      if (widget.existing == null) {
        await repo.createExpense(enquiryId: widget.enquiryId, draft: draft, uid: uid);
      } else {
        await repo.updateExpense(
          enquiryId: widget.enquiryId,
          expenseId: widget.existing!.id,
          draft: draft,
          uid: uid,
        );
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      setState(() => _error = 'Could not save: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final catsAsync = ref.watch(filteredDropdownsProvider(DropdownGroup.expenseCategories));
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(
        left: AppTokens.space4,
        right: AppTokens.space4,
        top: AppTokens.space4,
        bottom: bottom + AppTokens.space4,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.existing == null ? 'Add expense' : 'Edit expense',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: AppTokens.space3),
            TextField(
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Amount (₹)'),
            ),
            const SizedBox(height: AppTokens.space2),
            catsAsync.when(
              loading: () => const LinearProgressIndicator(minHeight: 2),
              error: (_, _) => TextField(
                decoration: const InputDecoration(labelText: 'Category'),
                onChanged: (v) => _category = v,
                controller: TextEditingController(text: _category ?? ''),
              ),
              data: (items) {
                final active = items.where((i) => i.active).toList();
                return DropdownButtonFormField<String>(
                  // ignore: deprecated_member_use
                  value: active.any((i) => i.value == _category) ? _category : null,
                  decoration: const InputDecoration(labelText: 'Category'),
                  items: [
                    for (final i in active) DropdownMenuItem(value: i.value, child: Text(i.label)),
                  ],
                  onChanged: (v) => setState(() => _category = v),
                );
              },
            ),
            const SizedBox(height: AppTokens.space2),
            TextField(
              controller: _paidTo,
              decoration: const InputDecoration(labelText: 'Paid to (optional)'),
              maxLength: Expense.maxPaidTo,
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Date: ${DateFormat('d MMM yyyy').format(_date)}'),
              trailing: const Icon(Icons.calendar_today_outlined),
              onTap: () async {
                final picked = await showDatePicker(
                  context: context,
                  initialDate: _date,
                  firstDate: DateTime(2020),
                  lastDate: DateTime.now().add(const Duration(days: 365)),
                );
                if (picked != null) setState(() => _date = picked);
              },
            ),
            DropdownButtonFormField<ExpenseMode>(
              // ignore: deprecated_member_use
              value: _mode,
              decoration: const InputDecoration(labelText: 'Mode'),
              items: [
                for (final m in ExpenseMode.values)
                  DropdownMenuItem(value: m, child: Text(m.label)),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _mode = v);
              },
            ),
            const SizedBox(height: AppTokens.space2),
            TextField(
              controller: _note,
              decoration: const InputDecoration(labelText: 'Note (optional)'),
              maxLength: Expense.maxNote,
              maxLines: 2,
            ),
            const SizedBox(height: AppTokens.space2),
            OutlinedButton.icon(
              onPressed: _pickBill,
              icon: const Icon(Icons.image_outlined),
              label: Text(
                _pendingBytes != null
                    ? 'Bill photo selected'
                    : (_billPath != null ? 'Replace bill photo' : 'Attach bill photo'),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: AppTokens.space2),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: AppTokens.space3),
            FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }
}
