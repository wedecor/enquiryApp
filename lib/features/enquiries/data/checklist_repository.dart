import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/firestore_service.dart';
import '../domain/checklist_item.dart';
import '../domain/checklist_template.dart';

final checklistRepositoryProvider = Provider<ChecklistRepository>((ref) {
  return ChecklistRepository(ref.watch(firestoreServiceProvider).firestore);
});

final checklistItemsProvider = StreamProvider.autoDispose.family<List<ChecklistItem>, String>((
  ref,
  enquiryId,
) {
  if (enquiryId.trim().isEmpty) return Stream.value(const []);
  return ref.watch(checklistRepositoryProvider).watchItems(enquiryId);
});

class ChecklistRepository {
  ChecklistRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> _col(String enquiryId) =>
      _db.collection('enquiries').doc(enquiryId).collection('checklist');

  Stream<List<ChecklistItem>> watchItems(String enquiryId) {
    return _col(enquiryId).orderBy('order').snapshots().map((snap) {
      return snap.docs.map((d) => ChecklistItem.fromMap(d.id, d.data())).toList();
    });
  }

  Future<void> setStatus({
    required String enquiryId,
    required String itemId,
    required ChecklistItemStatus status,
    required String uid,
  }) async {
    await _col(enquiryId).doc(itemId).update({
      'status': status.value,
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedBy': uid,
    });
  }

  Future<void> upsertItem({
    required String enquiryId,
    String? itemId,
    required String name,
    required int qty,
    String? note,
    required int order,
    required String uid,
    bool fromTemplate = false,
    ChecklistItemStatus status = ChecklistItemStatus.todo,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw ArgumentError('name required');
    final data = <String, Object?>{
      'name': trimmed.length > ChecklistItem.maxNameLen
          ? trimmed.substring(0, ChecklistItem.maxNameLen)
          : trimmed,
      'qty': qty.clamp(1, ChecklistItem.maxQty),
      'note': (note ?? '').trim().isEmpty
          ? null
          : (note!.trim().length > ChecklistItem.maxNoteLen
                ? note.trim().substring(0, ChecklistItem.maxNoteLen)
                : note.trim()),
      'status': status.value,
      'order': order,
      'fromTemplate': fromTemplate,
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedBy': uid,
    };
    if (itemId == null) {
      data['createdAt'] = FieldValue.serverTimestamp();
      data['createdBy'] = uid;
      await _col(enquiryId).doc().set(data);
    } else {
      await _col(enquiryId).doc(itemId).update(data);
    }
  }

  Future<void> deleteItem({required String enquiryId, required String itemId}) async {
    await _col(enquiryId).doc(itemId).delete();
  }

  Future<void> reorder({
    required String enquiryId,
    required List<String> orderedIds,
    required String uid,
  }) async {
    final batch = _db.batch();
    for (var i = 0; i < orderedIds.length; i++) {
      batch.update(_col(enquiryId).doc(orderedIds[i]), {
        'order': i,
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedBy': uid,
      });
    }
    await batch.commit();
  }

  Future<void> markAllReturned({
    required String enquiryId,
    required Iterable<ChecklistItem> items,
    required String uid,
  }) async {
    final batch = _db.batch();
    var writes = 0;
    for (final item in items) {
      if (!item.status.isUnreturned) continue;
      batch.update(_col(enquiryId).doc(item.id), {
        'status': ChecklistItemStatus.returned.value,
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedBy': uid,
      });
      writes++;
    }
    if (writes > 0) await batch.commit();
  }

  /// Prefill from template items when the checklist subcollection is empty.
  Future<int> startFromTemplate({
    required String enquiryId,
    required List<ChecklistTemplateItem> templateItems,
    required String uid,
  }) async {
    final existing = await _col(enquiryId).limit(1).get();
    if (existing.docs.isNotEmpty) return 0;
    final batch = _db.batch();
    var order = 0;
    for (final t in templateItems.take(ChecklistTemplateItem.maxItems)) {
      if (t.name.trim().isEmpty) continue;
      final ref = _col(enquiryId).doc();
      batch.set(ref, {
        'name': t.name.trim().length > ChecklistItem.maxNameLen
            ? t.name.trim().substring(0, ChecklistItem.maxNameLen)
            : t.name.trim(),
        'qty': t.qty.clamp(1, ChecklistItem.maxQty),
        if (t.note != null && t.note!.trim().isNotEmpty) 'note': t.note!.trim(),
        'status': ChecklistItemStatus.todo.value,
        'order': order++,
        'fromTemplate': true,
        'createdAt': FieldValue.serverTimestamp(),
        'createdBy': uid,
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedBy': uid,
      });
    }
    if (order == 0) return 0;
    await batch.commit();
    return order;
  }

  /// Append template items whose names are not already on the list (case-insensitive).
  Future<int> appendFromTemplate({
    required String enquiryId,
    required List<ChecklistTemplateItem> templateItems,
    required Iterable<ChecklistItem> existing,
    required String uid,
  }) async {
    final toAdd = templateItemsMissingFrom(existing, templateItems);
    if (toAdd.isEmpty) return 0;
    final startOrder = existing.isEmpty
        ? 0
        : existing.map((e) => e.order).reduce((a, b) => a > b ? a : b) + 1;
    final batch = _db.batch();
    var order = startOrder;
    for (final t in toAdd) {
      batch.set(_col(enquiryId).doc(), {
        'name': t.name.trim(),
        'qty': t.qty.clamp(1, ChecklistItem.maxQty),
        if (t.note != null && t.note!.trim().isNotEmpty) 'note': t.note!.trim(),
        'status': ChecklistItemStatus.todo.value,
        'order': order++,
        'fromTemplate': true,
        'createdAt': FieldValue.serverTimestamp(),
        'createdBy': uid,
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedBy': uid,
      });
    }
    await batch.commit();
    return toAdd.length;
  }
}

/// Template items not already present on [existing] (name match, case-insensitive).
List<ChecklistTemplateItem> templateItemsMissingFrom(
  Iterable<ChecklistItem> existing,
  Iterable<ChecklistTemplateItem> templateItems,
) {
  final have = {for (final e in existing) e.name.trim().toLowerCase()}
    ..removeWhere((s) => s.isEmpty);
  final out = <ChecklistTemplateItem>[];
  final seen = <String>{};
  for (final t in templateItems.take(ChecklistTemplateItem.maxItems)) {
    final key = t.name.trim().toLowerCase();
    if (key.isEmpty || have.contains(key) || seen.contains(key)) continue;
    seen.add(key);
    out.add(t);
  }
  return out;
}
