/// Per-booking checklist item status (carry → set up → return).
enum ChecklistItemStatus {
  todo('todo'),
  packed('packed'),
  loaded('loaded'),
  setup('setup'),
  returned('returned'),
  skipped('skipped');

  const ChecklistItemStatus(this.value);
  final String value;

  static const forward = [
    ChecklistItemStatus.todo,
    ChecklistItemStatus.packed,
    ChecklistItemStatus.loaded,
    ChecklistItemStatus.setup,
    ChecklistItemStatus.returned,
  ];

  static ChecklistItemStatus? fromValue(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    for (final s in ChecklistItemStatus.values) {
      if (s.value == raw) return s;
    }
    return null;
  }

  /// Tap cycles along [forward]; skipped stays until long-press changes it.
  ChecklistItemStatus get nextForward {
    if (this == ChecklistItemStatus.skipped) return ChecklistItemStatus.todo;
    final i = forward.indexOf(this);
    if (i < 0 || i >= forward.length - 1) return ChecklistItemStatus.returned;
    return forward[i + 1];
  }

  bool get countsAsDone =>
      this == ChecklistItemStatus.returned || this == ChecklistItemStatus.skipped;

  /// After event day: still out in the field (not returned / skipped).
  bool get isUnreturned =>
      this == ChecklistItemStatus.setup || this == ChecklistItemStatus.loaded;

  bool get countsAsPackedOrFurther {
    const packedOn = {
      ChecklistItemStatus.packed,
      ChecklistItemStatus.loaded,
      ChecklistItemStatus.setup,
      ChecklistItemStatus.returned,
    };
    return packedOn.contains(this);
  }
}

/// One row on `enquiries/{id}/checklist/{itemId}`.
class ChecklistItem {
  const ChecklistItem({
    required this.id,
    required this.name,
    required this.qty,
    required this.status,
    required this.order,
    this.note,
    this.fromTemplate = false,
    this.createdBy,
    this.updatedBy,
  });

  final String id;
  final String name;
  final int qty;
  final String? note;
  final ChecklistItemStatus status;
  final int order;
  final bool fromTemplate;
  final String? createdBy;
  final String? updatedBy;

  static const maxNameLen = 80;
  static const maxNoteLen = 200;
  static const maxQty = 999;

  factory ChecklistItem.fromMap(String id, Map<String, dynamic> data) {
    final qtyRaw = data['qty'];
    final qty = qtyRaw is int ? qtyRaw : (qtyRaw is num ? qtyRaw.toInt() : 1);
    return ChecklistItem(
      id: id,
      name: (data['name'] as String?)?.trim() ?? '',
      qty: qty.clamp(1, maxQty),
      note: (data['note'] as String?)?.trim(),
      status: ChecklistItemStatus.fromValue(data['status'] as String?) ?? ChecklistItemStatus.todo,
      order: data['order'] is int
          ? data['order'] as int
          : (data['order'] is num ? (data['order'] as num).toInt() : 0),
      fromTemplate: data['fromTemplate'] == true,
      createdBy: data['createdBy'] as String?,
      updatedBy: data['updatedBy'] as String?,
    );
  }

  Map<String, Object?> toCreateMap({required String uid, required int order}) => {
        'name': name.trim().substring(0, name.trim().length.clamp(0, maxNameLen)),
        'qty': qty.clamp(1, maxQty),
        if (note != null && note!.trim().isNotEmpty)
          'note': note!.trim().substring(0, note!.trim().length.clamp(0, maxNoteLen)),
        'status': status.value,
        'order': order,
        'fromTemplate': fromTemplate,
        'createdAt': null, // filled by caller with serverTimestamp
        'createdBy': uid,
        'updatedAt': null,
        'updatedBy': uid,
      };
}

/// Progress counts for the checklist section / list badges.
class ChecklistProgress {
  const ChecklistProgress({
    required this.total,
    required this.done,
    required this.packed,
    required this.unreturned,
  });

  final int total;
  final int done;
  final int packed;
  final int unreturned;

  static ChecklistProgress fromItems(
    Iterable<ChecklistItem> items, {
    required bool eventDayPassed,
  }) {
    var total = 0;
    var done = 0;
    var packed = 0;
    var unreturned = 0;
    for (final item in items) {
      total++;
      if (item.status.countsAsDone) done++;
      if (item.status.countsAsPackedOrFurther) packed++;
      if (eventDayPassed && item.status.isUnreturned) unreturned++;
    }
    return ChecklistProgress(total: total, done: done, packed: packed, unreturned: unreturned);
  }
}
