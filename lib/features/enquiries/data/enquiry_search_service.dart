import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/logging/logger.dart';
import '../../../core/utils/callable_errors.dart';

/// Minimum query length before the server search runs (the local filter covers shorter ones).
const int kServerSearchMinChars = 3;

/// Wait after the last keystroke before calling `searchEnquiries`.
const Duration kServerSearchDebounce = Duration(milliseconds: 400);

/// Max rows the callable returns.
const int kServerSearchLimit = 30;

/// One `searchEnquiries` row: list-row fields only (never money).
class EnquirySearchHit {
  const EnquirySearchHit({required this.id, required this.data});

  final String id;

  /// Shaped like an enquiry document (dates as [DateTime]) so list rows can render it.
  final Map<String, dynamic> data;

  static const _dateFields = ['eventDate', 'createdAt'];

  /// Android returns `Map<Object?, Object?>`; ISO date strings become [DateTime].
  static EnquirySearchHit? fromRow(Object? raw) {
    if (raw is! Map) return null;
    final map = raw.map((key, value) => MapEntry(key.toString(), value));
    final id = map['id'];
    if (id is! String || id.isEmpty) return null;
    final data = <String, dynamic>{};
    map.forEach((key, value) {
      if (key == 'id' || value == null) return;
      if (_dateFields.contains(key)) {
        final parsed = value is String ? DateTime.tryParse(value)?.toLocal() : null;
        if (parsed != null) data[key] = parsed;
      } else {
        data[key] = value;
      }
    });
    return EnquirySearchHit(id: id, data: data);
  }

  static List<EnquirySearchHit> listFromResponse(Object? response) {
    if (response is! Map) return const [];
    final rows = response['results'];
    if (rows is! List) return const [];
    return [for (final row in rows) ?EnquirySearchHit.fromRow(row)];
  }
}

/// True when [query] is long enough for the server search.
bool shouldSearchServer(String? query) => (query?.trim().length ?? 0) >= kServerSearchMinChars;

/// Server hits not already on screen ([shownIds]) that pass [include], in server order.
List<EnquirySearchHit> olderSearchResults(
  List<EnquirySearchHit> hits, {
  required Set<String> shownIds,
  bool Function(Map<String, dynamic> data)? include,
}) {
  return [
    for (final hit in hits)
      if (!shownIds.contains(hit.id) && (include == null || include(hit.data))) hit,
  ];
}

/// Calls the `searchEnquiries` callable (asia-south1). Admins search everything;
/// staff only their assigned enquiries (enforced server-side).
class EnquirySearchService {
  const EnquirySearchService();

  Future<List<EnquirySearchHit>> search(String query, {int limit = kServerSearchLimit}) async {
    final callable = FirebaseFunctions.instanceFor(
      region: 'asia-south1',
    ).httpsCallable('searchEnquiries');
    final response = await callable.call<dynamic>(<String, dynamic>{
      'query': query.trim(),
      'limit': limit,
    });
    return EnquirySearchHit.listFromResponse(response.data);
  }
}

final enquirySearchServiceProvider = Provider<EnquirySearchService>(
  (ref) => const EnquirySearchService(),
);

/// Debounced server search for [query]. Each keystroke is a new family key, so a
/// query that is replaced within [kServerSearchDebounce] is disposed before it calls.
/// Failures resolve to an empty list (the local results still show).
final serverEnquirySearchProvider = FutureProvider.autoDispose
    .family<List<EnquirySearchHit>, String>((ref, query) async {
      if (!shouldSearchServer(query)) return const [];
      var disposed = false;
      ref.onDispose(() => disposed = true);
      await Future<void>.delayed(kServerSearchDebounce);
      if (disposed) return const [];
      try {
        return await ref.read(enquirySearchServiceProvider).search(query);
      } catch (e) {
        Log.w('EnquirySearchService: search failed', data: {'error': e.toString()});
        showRateLimitSnackBar(e);
        return const [];
      }
    });
