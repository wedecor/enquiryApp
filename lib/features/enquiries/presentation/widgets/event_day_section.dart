import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

import '../../../../core/constants/status_vocabulary.dart';
import '../../../../core/services/firestore_service.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../shared/models/user_model.dart';
import '../../data/checklist_repository.dart';
import '../../domain/enquiry_location.dart';
import '../../domain/event_day.dart';
import '../../domain/event_functions.dart';
import 'enquiry_detail_section.dart';
import 'enquiry_display_labels.dart';

/// Event-day ops sheet + Share to crew (no money).
class EventDaySection extends ConsumerStatefulWidget {
  const EventDaySection({
    super.key,
    required this.enquiryId,
    required this.enquiryData,
    required this.labels,
    required this.userRole,
    required this.canEdit,
  });

  final String enquiryId;
  final Map<String, dynamic> enquiryData;
  final EnquiryDisplayLabels labels;
  final UserRole? userRole;
  final bool canEdit;

  @override
  ConsumerState<EventDaySection> createState() => _EventDaySectionState();
}

class _EventDaySectionState extends ConsumerState<EventDaySection> {
  late final TextEditingController _vehicle;
  late final TextEditingController _venueName;
  late final TextEditingController _venuePhone;
  late final TextEditingController _access;
  late final TextEditingController _crewFree;
  TimeOfDay? _setup;
  TimeOfDay? _ready;
  bool _saving = false;

  /// Multi-function booking: the function whose times and venue are shown, and the
  /// (unsaved) details of every function.
  String? _functionId;
  Map<String, EventDayFunctionDetails> _byFunction = const {};

  bool get _isBooking {
    final s = EnquiryStatus.fromValue(widget.enquiryData['statusValue'] as String?);
    return s == EnquiryStatus.approved || s == EnquiryStatus.completed;
  }

  @override
  void initState() {
    super.initState();
    final sheet = EventDaySheet.fromEnquiry(widget.enquiryData);
    _vehicle = TextEditingController(text: sheet.vehicle ?? '');
    _venueName = TextEditingController();
    _venuePhone = TextEditingController();
    _access = TextEditingController();
    _crewFree = TextEditingController(
      text: sheet.crew.where((c) => c.uid == null || c.uid!.isEmpty).map((c) => c.name).join(', '),
    );
    final functions = functionsOf(widget.enquiryData);
    if (functions.length > 1) {
      _byFunction = {for (final f in functions) f.id: sheet.detailsFor(f.id)};
      _functionId = nextFunctionOf(functions, DateTime.now())?.id;
    }
    _show(
      _byFunction[_functionId] ?? sheet.detailsFor(functions.isEmpty ? null : functions.first.id),
    );
  }

  void _show(EventDayFunctionDetails details) {
    _venueName.text = details.venueContactName ?? '';
    _venuePhone.text = details.venueContactPhone ?? '';
    _access.text = details.accessNotes ?? '';
    _setup = _parseTime(details.times.setupStart);
    _ready = _parseTime(details.times.readyBy);
  }

  EventDayFunctionDetails _draftDetails() => EventDayFunctionDetails(
    times: EventDayTimes(setupStart: _formatTime(_setup), readyBy: _formatTime(_ready)),
    venueContactName: _venueName.text.trim(),
    venueContactPhone: normalizeEventDayPhone(_venuePhone.text) ?? _venuePhone.text.trim(),
    accessNotes: _access.text.trim(),
  );

  void _selectFunction(String? id) {
    if (id == null || id == _functionId) return;
    setState(() {
      _byFunction = {..._byFunction, ?_functionId: _draftDetails()};
      _functionId = id;
      _show(_byFunction[id] ?? const EventDayFunctionDetails());
    });
  }

  @override
  void didUpdateWidget(EventDaySection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final functions = functionsOf(widget.enquiryData);
    final ids = functions.length > 1 ? [for (final f in functions) f.id] : const <String>[];
    if (ids.length == _byFunction.length && ids.every(_byFunction.containsKey)) return;
    // Functions were added or removed elsewhere on this screen.
    final sheet = EventDaySheet.fromEnquiry(widget.enquiryData);
    final drafts = {..._byFunction, ?_functionId: _draftDetails()};
    _byFunction = {for (final id in ids) id: drafts[id] ?? sheet.detailsFor(id)};
    if (ids.isEmpty || !ids.contains(_functionId)) {
      _functionId = ids.isEmpty ? null : nextFunctionOf(functions, DateTime.now())?.id;
      if (_functionId != null) _show(_byFunction[_functionId]!);
    }
  }

  @override
  void dispose() {
    _vehicle.dispose();
    _venueName.dispose();
    _venuePhone.dispose();
    _access.dispose();
    _crewFree.dispose();
    super.dispose();
  }

  TimeOfDay? _parseTime(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final p = raw.split(':');
    if (p.length < 2) return null;
    final h = int.tryParse(p[0]);
    final m = int.tryParse(p[1]);
    if (h == null || m == null) return null;
    return TimeOfDay(hour: h, minute: m);
  }

  String? _formatTime(TimeOfDay? t) {
    if (t == null) return null;
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _pickTime({required bool setup}) async {
    if (!widget.canEdit) return;
    final initial = setup
        ? (_setup ?? const TimeOfDay(hour: 14, minute: 0))
        : (_ready ?? const TimeOfDay(hour: 16, minute: 0));
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked == null) return;
    setState(() {
      if (setup) {
        _setup = picked;
      } else {
        _ready = picked;
      }
    });
  }

  EventDaySheet _draftSheet() {
    final free = _crewFree.text
        .split(RegExp(r'[,;\n]'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .map((n) => EventDayCrewMember(name: n))
        .take(EventDaySheet.maxCrew)
        .toList();
    final details = _draftDetails();
    final functionId = _functionId;
    if (functionId != null) {
      return EventDaySheet(
        byFunction: {..._byFunction, functionId: details},
        crew: free,
        vehicle: _vehicle.text.trim(),
      );
    }
    return EventDaySheet(
      times: details.times,
      crew: free,
      vehicle: _vehicle.text.trim(),
      venueContactName: details.venueContactName,
      venueContactPhone: details.venueContactPhone,
      accessNotes: details.accessNotes,
    );
  }

  Future<void> _save() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null || !widget.canEdit || _saving) return;
    setState(() => _saving = true);
    try {
      await ref.read(firestoreServiceProvider).updateEnquiry(widget.enquiryId, {
        'eventDay': _draftSheet().toMap(),
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Event day saved')));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Could not save the event day')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _share() async {
    final sheet = _draftSheet();
    final items = ref.read(checklistItemsProvider(widget.enquiryId)).valueOrNull ?? const [];
    final functions = functionsOf(widget.enquiryData);
    // A multi-function booking shares the function picked above, with its own date,
    // type and venue: the top-level fields describe the main function only.
    final function = functions.where((f) => f.id == _functionId).firstOrNull;
    DateTime? date;
    final raw = function?.day ?? widget.enquiryData['eventDate'];
    if (raw is DateTime) date = raw;
    if (raw is Timestamp) date = raw.toDate();
    final dateLabel = date == null ? '—' : DateFormat('d MMM yyyy').format(date);
    final ownVenue = function != null && functions.any((f) => (f.place ?? '').trim().isNotEmpty);
    final place = ownVenue ? null : EnquiryPlace.fromData(widget.enquiryData);
    final loc = ownVenue
        ? (function.hasLocation ? function.location : function.locationArea)
        : (widget.enquiryData['eventLocation'] as String?) ??
              (widget.enquiryData['location'] as String?) ??
              place?.area;
    final maps = mapsSearchUri(
      eventLocation: loc,
      address: ownVenue ? function.locationAddress : place?.address,
      placeId: ownVenue ? function.locationPlaceId : place?.placeId,
    );
    final text = buildEventDayShareText(
      eventTypeLabel: function?.label ?? widget.labels.eventTypeLabel,
      customerName: (widget.enquiryData['customerName'] as String?)?.trim() ?? 'Customer',
      dateLabel: dateLabel,
      times: sheet.timesFor(_functionId),
      venue: sheet.detailsFor(_functionId),
      locationLabel: (loc ?? '').trim().isEmpty ? 'Venue not added yet' : loc,
      mapsUrl: maps?.toString(),
      sheet: sheet,
      checklist: items.map((i) => (name: i.name, qty: i.qty)).toList(),
    );
    if (!mounted) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(
          left: AppTokens.space4,
          right: AppTokens.space4,
          top: AppTokens.space4,
          bottom: MediaQuery.paddingOf(ctx).bottom + AppTokens.space4,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Share to crew', style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: AppTokens.space3),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: SingleChildScrollView(child: SelectableText(text)),
            ),
            const SizedBox(height: AppTokens.space3),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(ctx, 'copy'),
                    child: const Text('Copy'),
                  ),
                ),
                const SizedBox(width: AppTokens.space2),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.pop(ctx, 'share'),
                    child: const Text('Share'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Copied')));
      }
    } else if (action == 'share') {
      await Share.share(text);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_isBooking) return const SizedBox.shrink();
    final t = Theme.of(context).textTheme;
    final functions = functionsOf(widget.enquiryData);
    return EnquiryDetailSection(
      eyebrow: 'Ops',
      title: 'Event day',
      trailing: IconButton(
        tooltip: 'Share to crew',
        icon: const Icon(Icons.ios_share),
        onPressed: _share,
      ),
      children: [
        if (functions.length > 1 && _functionId != null)
          DropdownButtonFormField<String>(
            key: ValueKey('eventDayFunction-$_functionId'),
            initialValue: _functionId,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Function',
              helperText: 'Times and venue are kept for each function',
            ),
            items: [
              for (final f in functions)
                DropdownMenuItem(
                  value: f.id,
                  child: Text('${f.label} · ${DateFormat('EEE, d MMM').format(f.day)}'),
                ),
            ],
            onChanged: _selectFunction,
          ),
        Row(
          children: [
            Expanded(
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Setup'),
                subtitle: Text(_setup?.format(context) ?? 'Not set'),
                onTap: () => _pickTime(setup: true),
              ),
            ),
            Expanded(
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Ready by'),
                subtitle: Text(_ready?.format(context) ?? 'Not set'),
                onTap: () => _pickTime(setup: false),
              ),
            ),
          ],
        ),
        TextField(
          controller: _crewFree,
          enabled: widget.canEdit,
          decoration: InputDecoration(
            labelText: functions.length > 1
                ? 'Crew, all functions (comma-separated)'
                : 'Crew (comma-separated helpers)',
          ),
        ),
        TextField(
          controller: _vehicle,
          enabled: widget.canEdit,
          maxLength: EventDaySheet.maxVehicle,
          decoration: const InputDecoration(labelText: 'Vehicle'),
        ),
        TextField(
          controller: _venueName,
          enabled: widget.canEdit,
          maxLength: EventDaySheet.maxVenueName,
          decoration: const InputDecoration(labelText: 'Venue contact name'),
        ),
        TextField(
          controller: _venuePhone,
          enabled: widget.canEdit,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(labelText: 'Venue contact phone'),
        ),
        TextField(
          controller: _access,
          enabled: widget.canEdit,
          maxLength: EventDaySheet.maxAccessNotes,
          maxLines: 3,
          decoration: const InputDecoration(labelText: 'Access notes'),
        ),
        if (widget.canEdit) ...[
          const SizedBox(height: AppTokens.space2),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.tonal(
              onPressed: _saving ? null : _save,
              child: Text(_saving ? 'Saving…' : 'Save event day'),
            ),
          ),
        ] else
          Text('View only', style: t.labelMedium),
      ],
    );
  }
}
