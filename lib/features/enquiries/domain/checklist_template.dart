/// One row inside `checklist_templates/{eventTypeValue}.items`.
class ChecklistTemplateItem {
  const ChecklistTemplateItem({
    required this.name,
    this.qty = 1,
    this.note,
  });

  final String name;
  final int qty;
  final String? note;

  static const maxItems = 150;

  factory ChecklistTemplateItem.fromMap(Map<String, dynamic> data) {
    final qtyRaw = data['qty'];
    final qty = qtyRaw is int ? qtyRaw : (qtyRaw is num ? qtyRaw.toInt() : 1);
    return ChecklistTemplateItem(
      name: (data['name'] as String?)?.trim() ?? '',
      qty: qty.clamp(1, 999),
      note: (data['note'] as String?)?.trim(),
    );
  }

  Map<String, Object?> toMap() => {
        'name': name.trim(),
        'qty': qty.clamp(1, 999),
        if (note != null && note!.trim().isNotEmpty) 'note': note!.trim(),
      };
}

/// Doc at `checklist_templates/{eventTypeValue}` (or `default`).
class ChecklistTemplate {
  const ChecklistTemplate({
    required this.eventTypeValue,
    required this.items,
    this.updatedBy,
  });

  final String eventTypeValue;
  final List<ChecklistTemplateItem> items;
  final String? updatedBy;

  static const defaultId = 'default';

  factory ChecklistTemplate.fromMap(String id, Map<String, dynamic> data) {
    final raw = data['items'];
    final items = <ChecklistTemplateItem>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map) {
          items.add(ChecklistTemplateItem.fromMap(Map<String, dynamic>.from(e)));
        }
      }
    }
    return ChecklistTemplate(
      eventTypeValue: id,
      items: items.take(ChecklistTemplateItem.maxItems).toList(),
      updatedBy: data['updatedBy'] as String?,
    );
  }

  Map<String, Object?> toWriteMap({required String uid}) => {
        'items': items.map((e) => e.toMap()).toList(),
        'updatedAt': null, // serverTimestamp by caller
        'updatedBy': uid,
      };
}
