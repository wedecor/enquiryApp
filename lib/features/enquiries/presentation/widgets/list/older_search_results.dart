import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../core/theme/tokens.dart';
import '../../../../../services/dropdown_lookup.dart';
import '../../../../../ui/primitives/primitives.dart';
import '../../../data/enquiry_search_service.dart';
import '../enquiry_list_item.dart';

/// Server search hits that the live list doesn't show, under a small
/// [title] header. Renders nothing for short queries, while loading,
/// or when every hit is already on screen.
class OlderSearchResults extends ConsumerWidget {
  const OlderSearchResults({
    super.key,
    required this.query,
    required this.shownIds,
    required this.dropdownLookup,
    this.include,
    this.showAssignee = false,
    this.title = 'Older results',
  });

  final String query;

  /// Ids already listed above (never repeated here).
  final Set<String> shownIds;
  final DropdownLookup? dropdownLookup;

  /// Extra scope applied to hits (e.g. the dashboard's Mine switch).
  final bool Function(Map<String, dynamic> data)? include;
  final bool showAssignee;
  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final trimmed = query.trim();
    if (!shouldSearchServer(trimmed)) return const SizedBox.shrink();
    final hits = ref.watch(serverEnquirySearchProvider(trimmed)).valueOrNull ?? const [];
    final older = olderSearchResults(hits, shownIds: shownIds, include: include);
    if (older.isEmpty) return const SizedBox.shrink();

    return Column(
      key: const ValueKey('older-search-results'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppTokens.space5,
            AppTokens.space4,
            AppTokens.space5,
            AppTokens.space2,
          ),
          child: Eyebrow(title),
        ),
        for (final hit in older)
          EnquiryListItem(
            enquiryId: hit.id,
            data: hit.data,
            dropdownLookup: dropdownLookup,
            showAssignee: showAssignee && hit.data['assignedTo'] != null,
            assigneeLabel: hit.data['assigneeName'] as String?,
          ),
      ],
    );
  }
}
