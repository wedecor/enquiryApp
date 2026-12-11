/// One row on `enquiries/{id}/checklist/{itemId}` — name + quantity only.
class ChecklistItem {
  const ChecklistItem({
    required this.id,
    required this.name,
    required this.qty,
    required this.order,
    this.fromTemplate = false,
    this.createdBy,
    this.updatedBy,
  });

  final String id;
  final String name;
  final int qty;
  final int order;
  final bool fromTemplate;
  final String? createdBy;
  final String? updatedBy;

  static const maxNameLen = 80;
  static const maxQty = 999;

  factory ChecklistItem.fromMap(String id, Map<String, dynamic> data) {
    final qtyRaw = data['qty'];
    final qty = qtyRaw is int ? qtyRaw : (qtyRaw is num ? qtyRaw.toInt() : 1);
    return ChecklistItem(
      id: id,
      name: (data['name'] as String?)?.trim() ?? '',
      qty: qty.clamp(1, maxQty),
      order: data['order'] is int
          ? data['order'] as int
          : (data['order'] is num ? (data['order'] as num).toInt() : 0),
      fromTemplate: data['fromTemplate'] == true,
      createdBy: data['createdBy'] as String?,
      updatedBy: data['updatedBy'] as String?,
    );
  }
}
