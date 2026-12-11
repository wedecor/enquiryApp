import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/firestore_service.dart';
import '../domain/checklist_item.dart';
import '../domain/checklist_template.dart';

final checklistTemplatesRepositoryProvider = Provider<ChecklistTemplatesRepository>((ref) {
  return ChecklistTemplatesRepository(ref.watch(firestoreServiceProvider).firestore);
});

final checklistTemplateProvider =
    StreamProvider.autoDispose.family<ChecklistTemplate?, String>((ref, eventTypeValue) {
  return ref.watch(checklistTemplatesRepositoryProvider).watch(eventTypeValue);
});

final checklistTemplatesListProvider = StreamProvider.autoDispose<List<ChecklistTemplate>>((ref) {
  return ref.watch(checklistTemplatesRepositoryProvider).watchAll();
});

class ChecklistTemplatesRepository {
  ChecklistTemplatesRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col => _db.collection('checklist_templates');

  Stream<ChecklistTemplate?> watch(String eventTypeValue) {
    final id = eventTypeValue.trim().isEmpty ? ChecklistTemplate.defaultId : eventTypeValue.trim();
    return _col.doc(id).snapshots().map((snap) {
      if (!snap.exists) return null;
      return ChecklistTemplate.fromMap(snap.id, snap.data() ?? const {});
    });
  }

  Stream<List<ChecklistTemplate>> watchAll() {
    return _col.snapshots().map((snap) {
      return snap.docs.map((d) => ChecklistTemplate.fromMap(d.id, d.data())).toList()
        ..sort((a, b) => a.eventTypeValue.compareTo(b.eventTypeValue));
    });
  }

  Future<ChecklistTemplate?> get(String eventTypeValue) async {
    final id = eventTypeValue.trim().isEmpty ? ChecklistTemplate.defaultId : eventTypeValue.trim();
    final snap = await _col.doc(id).get();
    if (!snap.exists) {
      if (id == ChecklistTemplate.defaultId) return null;
      final fallback = await _col.doc(ChecklistTemplate.defaultId).get();
      if (!fallback.exists) return null;
      return ChecklistTemplate.fromMap(fallback.id, fallback.data() ?? const {});
    }
    return ChecklistTemplate.fromMap(snap.id, snap.data() ?? const {});
  }

  /// Prefer event-type template; fall back to `default`.
  Future<List<ChecklistTemplateItem>> resolveItems(String? eventTypeValue) async {
    final primary = await get(eventTypeValue ?? ChecklistTemplate.defaultId);
    if (primary != null && primary.items.isNotEmpty) return primary.items;
    if (eventTypeValue != ChecklistTemplate.defaultId) {
      final def = await get(ChecklistTemplate.defaultId);
      return def?.items ?? const [];
    }
    return const [];
  }

  Future<void> save({
    required String eventTypeValue,
    required List<ChecklistTemplateItem> items,
    required String uid,
  }) async {
    final id = eventTypeValue.trim().isEmpty ? ChecklistTemplate.defaultId : eventTypeValue.trim();
    await _col.doc(id).set({
      'items': items
          .take(ChecklistTemplateItem.maxItems)
          .where((e) => e.name.trim().isNotEmpty)
          .map((e) => e.toMap())
          .toList(),
      'updatedAt': FieldValue.serverTimestamp(),
      'updatedBy': uid,
    });
  }

  /// Overwrite template for [eventTypeValue] from live checklist items (statuses reset).
  Future<void> saveFromChecklistItems({
    required String eventTypeValue,
    required List<ChecklistItem> items,
    required String uid,
  }) async {
    await save(
      eventTypeValue: eventTypeValue,
      items: items
          .map(
            (e) => ChecklistTemplateItem(
              name: e.name,
              qty: e.qty,
              note: e.note,
            ),
          )
          .toList(),
      uid: uid,
    );
  }
}
