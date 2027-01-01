import 'package:flutter/material.dart';

import '../../core/constants/status_vocabulary.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/tokens.dart';
import '../primitives/primitives.dart';

/// Quick action for an enquiry list row (long-press).
class EnquiryRowAction {
  const EnquiryRowAction({
    required this.label,
    required this.icon,
    required this.onSelected,
    this.tint,
    this.primary = false,
  });

  final String label;
  final IconData icon;
  final Future<void> Function() onSelected;
  final Color? tint;

  /// Call / WhatsApp: shown as buttons above the status list.
  final bool primary;
}

/// Long-press sheet: who it is, Call / WhatsApp, the status as full-height rows
/// ([statusBuilder]), then the remaining actions.
///
/// [statusBuilder] gets a callback that closes the sheet once a status was saved.
Future<void> showEnquiryRowActionsSheet(
  BuildContext context, {
  required String customerName,
  required List<EnquiryRowAction> actions,
  String? subtitle,
  Widget Function(VoidCallback close)? statusBuilder,
}) async {
  if (actions.isEmpty && statusBuilder == null) return;

  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: false,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    elevation: 0,
    builder: (ctx) => _ActionsSheet(
      customerName: customerName,
      subtitle: subtitle,
      actions: actions,
      status: statusBuilder?.call(() => Navigator.of(ctx).pop()),
    ),
  );
}

class _ActionsSheet extends StatelessWidget {
  const _ActionsSheet({
    required this.customerName,
    required this.actions,
    this.subtitle,
    this.status,
  });

  final String customerName;
  final String? subtitle;
  final List<EnquiryRowAction> actions;
  final Widget? status;

  Future<void> _run(BuildContext context, EnquiryRowAction action) async {
    Navigator.pop(context);
    await action.onSelected();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final s = AppSurfaces.of(context);
    final primary = [
      for (final a in actions)
        if (a.primary) a,
    ];
    final others = [
      for (final a in actions)
        if (!a.primary) a,
    ];
    final line = subtitle?.trim() ?? '';

    return Padding(
      padding: const EdgeInsets.fromLTRB(AppTokens.space2, 0, AppTokens.space2, AppTokens.space2),
      child: GlassPanel(
        blur: true,
        strong: true,
        shadow: true,
        borderRadius: AppRadius.large,
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              AppTokens.space5,
              AppTokens.space3,
              AppTokens.space5,
              AppTokens.space4,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: cs.onSurfaceVariant.withValues(alpha: 0.3),
                      borderRadius: AppRadius.full,
                    ),
                  ),
                ),
                const SizedBox(height: AppTokens.space4),
                Text(
                  customerName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                ),
                if (line.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    line,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ],
                if (primary.isNotEmpty) ...[
                  const SizedBox(height: AppTokens.space4),
                  Row(
                    children: [
                      for (var i = 0; i < primary.length; i++) ...[
                        if (i > 0) const SizedBox(width: AppTokens.space2),
                        Expanded(
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(AppTokens.minTapTarget),
                            ),
                            onPressed: () => _run(context, primary[i]),
                            icon: Icon(primary[i].icon, size: 20, color: primary[i].tint),
                            label: Text(
                              primary[i].label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
                if (status != null) ...[const _SheetLabel('Status'), status!],
                if (others.isNotEmpty) ...[
                  const _SheetLabel('More'),
                  for (final action in others)
                    InkWell(
                      onTap: () => _run(context, action),
                      child: Container(
                        constraints: const BoxConstraints(minHeight: AppTokens.minTapTarget),
                        decoration: BoxDecoration(
                          border: Border(top: BorderSide(color: s.microBorder)),
                        ),
                        child: Row(
                          children: [
                            Icon(action.icon, size: 20, color: action.tint ?? cs.onSurfaceVariant),
                            const SizedBox(width: AppTokens.space3),
                            Expanded(
                              child: Text(
                                action.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyLarge,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SheetLabel extends StatelessWidget {
  const _SheetLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: AppTokens.space4, bottom: AppTokens.space1),
      child: Text(
        text,
        style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
      ),
    );
  }
}

List<EnquiryRowAction> contactEnquiryRowActions({
  required String customerName,
  String? phone,
  String? whatsapp,
  required String enquiryId,
  required Future<void> Function(String phone) onCall,
  required Future<void> Function(String phone) onWhatsApp,
  Future<void> Function(String phone)? onSaveContact,
  String? statusValue,
  Future<void> Function()? onAddNote,
  Future<void> Function()? onShare,
  Future<void> Function(String phone)? onRequestReview,
}) {
  final status = EnquiryStatus.fromValue(statusValue);
  final actions = <EnquiryRowAction>[];

  final callNumber = phone?.trim();
  if (callNumber != null && callNumber.isNotEmpty) {
    actions.add(
      EnquiryRowAction(
        label: 'Call',
        icon: Icons.call_outlined,
        tint: AppColorScheme.phoneCall,
        primary: true,
        onSelected: () => onCall(callNumber),
      ),
    );
  }

  final waNumber = (whatsapp ?? phone)?.trim();
  if (onSaveContact != null && waNumber != null && waNumber.isNotEmpty) {
    actions.add(
      EnquiryRowAction(
        label: 'Save contact',
        icon: Icons.person_add_alt_1_outlined,
        onSelected: () => onSaveContact(waNumber),
      ),
    );
  }
  if (waNumber != null && waNumber.isNotEmpty) {
    actions.add(
      EnquiryRowAction(
        label: 'WhatsApp',
        icon: Icons.chat_bubble_outline,
        tint: AppColorScheme.whatsApp,
        primary: true,
        onSelected: () => onWhatsApp(waNumber),
      ),
    );
  }

  if (onAddNote != null) {
    actions.add(
      EnquiryRowAction(label: 'Add note', icon: Icons.note_add_outlined, onSelected: onAddNote),
    );
  }

  if (onShare != null) {
    actions.add(
      EnquiryRowAction(label: 'Copy details', icon: Icons.copy_rounded, onSelected: onShare),
    );
  }

  // Use the WhatsApp number (same as the WhatsApp action), not the call number —
  // otherwise Android opens WhatsApp without a chat jid match and asks which
  // contact/number to send to. Require ≥10 digits so junk numbers never appear.
  final waDigits = waNumber?.replaceAll(RegExp(r'\D'), '') ?? '';
  if (onRequestReview != null && status == EnquiryStatus.completed && waDigits.length >= 10) {
    actions.add(
      EnquiryRowAction(
        label: 'Thank & ask for review',
        icon: Icons.star_outline_rounded,
        onSelected: () => onRequestReview(waNumber!),
      ),
    );
  }

  return actions;
}
