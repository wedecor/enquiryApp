import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/status_vocabulary.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../services/dropdown_lookup.dart';
import '../../../../ui/primitives/primitives.dart';
import '../../../enquiries/filters/filters_controller.dart';
import '../../../enquiries/presentation/widgets/list/older_search_results.dart';
import '../dashboard_providers.dart';
import '../dashboard_scope.dart';
import 'dashboard_empty_enquiries.dart';
import 'dashboard_enquiry_list_row.dart';
import 'dashboard_enquiry_tab_actions.dart';
import 'dashboard_enquiry_utils.dart';
import 'dashboard_sort_bar.dart';

export 'dashboard_enquiry_tab_actions.dart';

/// Filtered enquiries list for a single dashboard status tab.
class DashboardEnquiriesTab extends ConsumerStatefulWidget {
  const DashboardEnquiriesTab({
    super.key,
    required this.status,
    required this.isAdmin,
    required this.userId,
    required this.searchQuery,
    required this.onClearSearch,
    required this.actions,
    required this.errorBuilder,
    required this.headerSlivers,
  });

  final String status;
  final bool isAdmin;
  final String? userId;
  final String searchQuery;
  final VoidCallback onClearSearch;
  final DashboardEnquiryTabActions actions;
  final Widget Function(BuildContext context, Object error) errorBuilder;
  final List<Widget> headerSlivers;

  @override
  ConsumerState<DashboardEnquiriesTab> createState() => _DashboardEnquiriesTabState();
}

class _DashboardEnquiriesTabState extends ConsumerState<DashboardEnquiriesTab> {
  /// Space kept free under the last row for the floating nav pill and FAB.
  static const double _bottomClearance = 96;
  static const int _staggeredRows = 10;

  DashboardSortMode _sortMode = DashboardSortMode.eventDateAsc;

  String get status => widget.status;
  String get searchQuery => widget.searchQuery;
  String? get userId => widget.userId;
  bool get isAdmin => widget.isAdmin;
  DashboardEnquiryTabActions get actions => widget.actions;
  VoidCallback get onClearSearch => widget.onClearSearch;
  Widget Function(BuildContext, Object) get errorBuilder => widget.errorBuilder;

  @override
  Widget build(BuildContext context) {
    // Shared role-scoped listener (dashboard_providers.dart): re-keying this tab
    // on every switch reuses the same Firestore subscription.
    final enquiriesAsync = watchRoleScopedEnquiries(
      ref,
      isAdmin: isAdmin,
      uid: userId,
      scopes: enquiryScopesForDashboardTab(status),
    );
    final contentSlivers = _buildContentSlivers(context, enquiriesAsync);

    return CustomScrollView(
      key: PageStorageKey<String>('dashboard-tab-$status'),
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [...widget.headerSlivers, ...contentSlivers],
    );
  }

  List<Widget> _buildContentSlivers(
    BuildContext context,
    AsyncValue<List<QueryDocumentSnapshot<Object?>>> enquiriesAsync,
  ) {
    if (enquiriesAsync.hasError) {
      return [_centeredContentSliver(errorBuilder(context, enquiriesAsync.error!))];
    }

    final loadedEnquiries = enquiriesAsync.valueOrNull;
    if (loadedEnquiries == null) {
      return [_centeredContentSliver(const CircularProgressIndicator())];
    }

    final mineUid = isAdmin ? ref.watch(enquiryFiltersProvider).assigneeId : null;
    final showUnassigned = isAdmin && status == 'new' && ref.watch(dashboardShowUnassignedProvider);
    final allForTab = loadedEnquiries.toList();
    final now = DateTime.now();

    // Unassigned count for the New-tab line (Mine mode only) uses the full admin feed.
    final unassignedNewCount = (isAdmin && mineUid != null && status == 'new')
        ? allForTab.where((doc) {
            final data = doc.data() as Map<String, dynamic>;
            return enquiryIsUnassigned(data) &&
                EnquiryStatus.fromValue(data['statusValue'] as String?) == EnquiryStatus.newEnquiry;
          }).length
        : 0;

    var rawEnquiries = allForTab;
    if (showUnassigned) {
      rawEnquiries = rawEnquiries
          .where((doc) => enquiryIsUnassigned(doc.data() as Map<String, dynamic>))
          .toList();
    } else if (mineUid != null) {
      rawEnquiries = rawEnquiries
          .where((doc) => (doc.data() as Map<String, dynamic>)['assignedTo'] == mineUid)
          .toList();
    }

    final dropdownLookup = ref
        .watch(dropdownLookupProvider)
        .maybeWhen(data: (value) => value, orElse: () => null);
    if (rawEnquiries.isEmpty && unassignedNewCount == 0 && searchQuery.isEmpty) {
      return [_centeredContentSliver(DashboardEmptyEnquiries(status: status))];
    }

    final preFilteredEnquiries = _filterByTab(rawEnquiries, now);
    _applySort(preFilteredEnquiries, now);

    final filteredEnquiries = searchQuery.isEmpty
        ? preFilteredEnquiries
        : preFilteredEnquiries
              .where(
                (doc) => matchesEnquirySearchQuery(doc.data() as Map<String, dynamic>, searchQuery),
              )
              .toList(growable: false);

    // A search covers every status: matches that belong to another tab come next, then
    // the server's hits for enquiries this feed doesn't hold.
    final shownIds = {for (final doc in filteredEnquiries) doc.id};
    final inOtherTabs = searchQuery.isEmpty
        ? <QueryDocumentSnapshot<Object?>>[]
        : rawEnquiries
              .where(
                (doc) =>
                    !shownIds.contains(doc.id) &&
                    matchesEnquirySearchQuery(doc.data() as Map<String, dynamic>, searchQuery),
              )
              .toList();
    _applySort(inOtherTabs, now);
    final otherResults = [
      if (inOtherTabs.isNotEmpty) ...[
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              AppTokens.space5,
              AppTokens.space4,
              AppTokens.space5,
              AppTokens.space2,
            ),
            child: Eyebrow('In other tabs'),
          ),
        ),
        SliverList.builder(
          itemCount: inOtherTabs.length,
          itemBuilder: (context, index) => DashboardEnquiryListRow(
            enquiry: inOtherTabs[index],
            actions: actions,
            dropdownLookup: dropdownLookup,
          ),
        ),
      ],
      SliverToBoxAdapter(
        child: OlderSearchResults(
          query: searchQuery,
          shownIds: {...shownIds, for (final doc in inOtherTabs) doc.id},
          dropdownLookup: dropdownLookup,
          showAssignee: isAdmin,
          title: 'Other results',
          include: (data) {
            if (showUnassigned) return enquiryIsUnassigned(data);
            return mineUid == null || data['assignedTo'] == mineUid;
          },
        ),
      ),
    ];

    if (searchQuery.isNotEmpty && filteredEnquiries.isEmpty && unassignedNewCount == 0) {
      return [
        if (inOtherTabs.isEmpty)
          _centeredContentSliver(
            DashboardEmptyEnquiries(
              status: status,
              searchQuery: searchQuery,
              onClearSearch: onClearSearch,
            ),
          ),
        ...otherResults,
        const SliverToBoxAdapter(child: SizedBox(height: _bottomClearance)),
      ];
    }

    final isReminderTab = status == 'reminders';

    if (filteredEnquiries.isEmpty && unassignedNewCount == 0) {
      return [_centeredContentSliver(DashboardEmptyEnquiries(status: status))];
    }

    return [
      if (unassignedNewCount > 0)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppTokens.space4,
              AppTokens.space2,
              AppTokens.space4,
              AppTokens.space1,
            ),
            child: InkWell(
              onTap: () {
                ref.read(dashboardShowUnassignedProvider.notifier).state = !showUnassigned;
              },
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: AppTokens.space2),
                child: Text(
                  showUnassigned
                      ? 'Showing unassigned — back to Mine'
                      : 'Unassigned ($unassignedNewCount) — show',
                  style: Theme.of(
                    context,
                  ).textTheme.labelLarge?.copyWith(color: Theme.of(context).colorScheme.primary),
                ),
              ),
            ),
          ),
        ),
      if (filteredEnquiries.isNotEmpty)
        SliverToBoxAdapter(
          child: DashboardSortBar(
            count: filteredEnquiries.length,
            current: _sortMode,
            onSortSelected: (mode) => setState(() => _sortMode = mode),
          ),
        ),
      if (filteredEnquiries.isEmpty)
        _centeredContentSliver(DashboardEmptyEnquiries(status: status))
      else
        SliverList(
          delegate: SliverChildBuilderDelegate((context, index) {
            final row = DashboardEnquiryListRow(
              enquiry: filteredEnquiries[index],
              actions: actions,
              dropdownLookup: dropdownLookup,
              isReminderTab: isReminderTab,
              showStatus: isReminderTab || status == 'closed' || status == 'All',
            );
            // Only the first screenful cascades in; rows built later while
            // scrolling appear immediately.
            return index < _staggeredRows ? StaggerIn(index: index, child: row) : row;
          }, childCount: filteredEnquiries.length),
        ),
      ...otherResults,
      const SliverToBoxAdapter(child: SizedBox(height: _bottomClearance)),
    ];
  }

  Widget _centeredContentSliver(Widget child) {
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.only(top: AppTokens.space6, bottom: _bottomClearance),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 240),
          child: Center(child: child),
        ),
      ),
    );
  }

  List<QueryDocumentSnapshot<Object?>> _filterByTab(
    List<QueryDocumentSnapshot<Object?>> raw,
    DateTime now,
  ) {
    if (status == 'All') return raw;
    if (status == 'closed') {
      return raw
          .where((doc) {
            final data = doc.data() as Map<String, dynamic>;
            return EnquiryStatus.isLost(data['statusValue'] as String?);
          })
          .toList(growable: false);
    }
    if (status == 'reminders') {
      return raw
          .where((doc) => isFollowUpDue(doc.data() as Map<String, dynamic>, now))
          .toList(growable: false);
    }
    if (status == 'in_talks') {
      return raw
          .where((doc) => shouldShowInTalks(doc.data() as Map<String, dynamic>))
          .toList(growable: false);
    }
    if (status == 'approved') {
      return raw
          .where((doc) {
            final data = doc.data() as Map<String, dynamic>;
            final statusValueRaw = data['statusValue'] as String?;
            final canonical =
                EnquiryStatus.fromValue(statusValueRaw)?.value ??
                (statusValueRaw?.trim().toLowerCase() ?? 'new');
            return canonical == 'approved';
          })
          .toList(growable: false);
    }
    return raw
        .where((doc) {
          final data = doc.data() as Map<String, dynamic>;
          final statusValueRaw = data['statusValue'] as String?;
          final canonical =
              EnquiryStatus.fromValue(statusValueRaw)?.value ??
              (statusValueRaw?.trim().isNotEmpty ?? false
                  ? statusValueRaw!.trim().toLowerCase()
                  : 'new');
          return canonical == status.toLowerCase();
        })
        .toList(growable: false);
  }

  void _applySort(List<QueryDocumentSnapshot<Object?>> list, DateTime now) {
    switch (_sortMode) {
      case DashboardSortMode.eventDateAsc:
        list.sort((a, b) => compareByNearestEventDate(a, b, now));
      case DashboardSortMode.eventDateDesc:
        list.sort((a, b) => compareByEventDate(b, a));
      case DashboardSortMode.createdDesc:
        list.sort((a, b) => compareByCreatedDate(b, a));
      case DashboardSortMode.nameAz:
        list.sort((a, b) {
          final aName = ((a.data() as Map<String, dynamic>)['customerName'] as String? ?? '')
              .toLowerCase();
          final bName = ((b.data() as Map<String, dynamic>)['customerName'] as String? ?? '')
              .toLowerCase();
          return aName.compareTo(bName);
        });
    }
  }
}
