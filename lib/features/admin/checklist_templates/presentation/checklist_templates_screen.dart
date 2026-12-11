import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/tokens.dart';
import '../../../enquiries/data/checklist_templates_repository.dart';
import '../../../enquiries/domain/checklist_template.dart';

/// Settings → Checklist templates (admin). One template per event type + default.
class ChecklistTemplatesScreen extends ConsumerWidget {
  const ChecklistTemplatesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(checklistTemplatesListProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Checklist templates')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(context, ref, ChecklistTemplate.defaultId, const []),
        icon: const Icon(Icons.add),
        label: const Text('Default / new'),
      ),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('$e')),
        data: (templates) {
          if (templates.isEmpty) {
            return const Center(child: Text('No templates yet. Create a Default template.'));
          }
          return ListView.separated(
            padding: const EdgeInsets.all(AppTokens.space4),
            itemCount: templates.length,
            separatorBuilder: (context, index) => const SizedBox(height: AppTokens.space2),
            itemBuilder: (context, i) {
              final t = templates[i];
              return ListTile(
                title: Text(t.eventTypeValue),
                subtitle: Text('${t.items.length} items'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _edit(context, ref, t.eventTypeValue, t.items),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _edit(
    BuildContext context,
    WidgetRef ref,
    String eventTypeValue,
    List<ChecklistTemplateItem> existing,
  ) async {
    final idController = TextEditingController(text: eventTypeValue);
    final linesController = TextEditingController(
      text: existing.map((e) => e.qty > 1 ? '${e.name} ×${e.qty}' : e.name).join('\n'),
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Edit template'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: idController,
                decoration: const InputDecoration(
                  labelText: 'Event type value (or default)',
                ),
              ),
              const SizedBox(height: AppTokens.space3),
              TextField(
                controller: linesController,
                maxLines: 12,
                decoration: const InputDecoration(
                  labelText: 'Items (one per line, optional ×qty)',
                  alignLabelWithHint: true,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    if (ok != true) return;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final items = <ChecklistTemplateItem>[];
    for (final line in linesController.text.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final m = RegExp(r'^(.*?)(?:\s*[×x]\s*(\d+))?$').firstMatch(trimmed);
      final name = (m?.group(1) ?? trimmed).trim();
      final qty = int.tryParse(m?.group(2) ?? '') ?? 1;
      if (name.isEmpty) continue;
      items.add(ChecklistTemplateItem(name: name, qty: qty));
    }
    await ref.read(checklistTemplatesRepositoryProvider).save(
          eventTypeValue: idController.text.trim().isEmpty
              ? ChecklistTemplate.defaultId
              : idController.text.trim(),
          items: items,
          uid: uid,
        );
  }
}
