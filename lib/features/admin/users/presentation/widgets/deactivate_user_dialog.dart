import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../core/logging/logger.dart';
import '../../../../../ui/components/glass_dialog.dart';
import '../../data/users_repository.dart';
import '../../domain/user_model.dart';
import '../users_providers.dart';

/// Outcome of confirming a deactivation. [reassign] is null when the user had
/// no open enquiries (or they could not be counted), so nothing is moved.
class DeactivateDecision {
  const DeactivateDecision({this.reassign, this.openCount = 0, this.targetName});

  final DeactivationReassign? reassign;
  final int openCount;
  final String? targetName;
}

/// Asks how to deactivate [user]. With open enquiries the admin picks an
/// active user to take them over or leaves them unassigned; otherwise a plain
/// confirmation is shown (skipped when [confirmWhenNoneOpen] is false).
/// Returns null when cancelled.
Future<DeactivateDecision?> confirmDeactivateUser(
  BuildContext context,
  WidgetRef ref,
  UserModel user, {
  bool confirmWhenNoneOpen = true,
}) async {
  int openCount;
  try {
    openCount = await ref.read(usersRepositoryProvider).countOpenEnquiriesAssignedTo(user.uid);
  } catch (e) {
    Log.w('deactivate_user_open_count_failed', data: {'error': e.toString()});
    openCount = 0;
  }
  if (!context.mounted) return null;

  if (openCount == 0) {
    if (!confirmWhenNoneOpen) return const DeactivateDecision();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => _PlainDeactivateDialog(userName: user.name),
    );
    return ok == true ? const DeactivateDecision() : null;
  }

  final candidates =
      (ref.read(usersStreamProvider).valueOrNull ?? const <UserModel>[])
          .where((u) => u.isActive && u.uid != user.uid)
          .toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return showDialog<DeactivateDecision>(
    context: context,
    builder: (context) => ReassignOpenEnquiriesDialog(
      userName: user.name,
      openCount: openCount,
      candidates: candidates,
    ),
  );
}

class _PlainDeactivateDialog extends StatelessWidget {
  const _PlainDeactivateDialog({required this.userName});

  final String userName;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return GlassDialog(
      eyebrow: 'Confirm',
      title: 'Deactivate User',
      icon: Icons.warning_amber_rounded,
      iconColor: cs.error,
      content: Text('Are you sure you want to deactivate $userName?'),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          style: FilledButton.styleFrom(backgroundColor: cs.error, foregroundColor: cs.onError),
          child: const Text('Deactivate'),
        ),
      ],
    );
  }
}

/// Deactivation confirmation for a user who still owns open enquiries.
class ReassignOpenEnquiriesDialog extends StatefulWidget {
  const ReassignOpenEnquiriesDialog({
    super.key,
    required this.userName,
    required this.openCount,
    required this.candidates,
  });

  final String userName;
  final int openCount;

  /// Active users who can take over (the deactivated user excluded).
  final List<UserModel> candidates;

  @override
  State<ReassignOpenEnquiriesDialog> createState() => _ReassignOpenEnquiriesDialogState();
}

class _ReassignOpenEnquiriesDialogState extends State<ReassignOpenEnquiriesDialog> {
  static const String _unassigned = '';

  /// Picked uid, [_unassigned], or null while nothing is picked yet.
  String? _choice;

  String get _countLabel =>
      '${widget.openCount} open ${widget.openCount == 1 ? 'enquiry' : 'enquiries'}';

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return GlassDialog(
      eyebrow: 'Confirm',
      title: 'Deactivate User',
      icon: Icons.warning_amber_rounded,
      iconColor: cs.error,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${widget.userName} has $_countLabel (New, In Talks or Approved).',
            style: t.bodyMedium,
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            key: const ValueKey('reassign-to-picker'),
            initialValue: _choice,
            isExpanded: true,
            decoration: InputDecoration(labelText: 'Reassign $_countLabel to…'),
            items: [
              for (final u in widget.candidates)
                DropdownMenuItem(
                  value: u.uid,
                  child: Text(u.name.trim().isEmpty ? u.email : u.name),
                ),
              const DropdownMenuItem(value: _unassigned, child: Text('Leave unassigned')),
            ],
            onChanged: (value) => setState(() => _choice = value),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(
          onPressed: _choice == null ? null : _confirm,
          style: FilledButton.styleFrom(backgroundColor: cs.error, foregroundColor: cs.onError),
          child: const Text('Deactivate'),
        ),
      ],
    );
  }

  void _confirm() {
    final choice = _choice;
    if (choice == null) return;
    final to = choice == _unassigned ? null : choice;
    final target = to == null ? null : widget.candidates.where((u) => u.uid == to).firstOrNull;
    Navigator.of(context).pop(
      DeactivateDecision(
        reassign: DeactivationReassign(to),
        openCount: widget.openCount,
        targetName: target?.name,
      ),
    );
  }
}

/// Snackbar text after a successful deactivation.
String deactivatedMessage(DeactivateDecision decision) {
  final reassign = decision.reassign;
  if (reassign == null || decision.openCount == 0) return 'User deactivated successfully';
  final n = decision.openCount;
  final what = '$n open ${n == 1 ? 'enquiry' : 'enquiries'}';
  if (reassign.to == null) return 'User deactivated. $what left unassigned';
  return 'User deactivated. $what moved to ${decision.targetName ?? 'the new owner'}';
}
