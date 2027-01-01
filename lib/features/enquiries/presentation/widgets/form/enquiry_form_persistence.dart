part of '../../screens/enquiry_form_screen.dart';

/// Form state, hydration (edit mode) and create/update persistence for
/// [EnquiryFormScreen]. Kept apart from the layout in the screen file.
mixin _EnquiryFormPersistence on ConsumerState<EnquiryFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();
  final _locationController = TextEditingController();
  final _notesController = TextEditingController();
  final _guestCountController = TextEditingController();
  final _budgetController = TextEditingController();
  final _totalCostController = TextEditingController();
  final _advancePaidController = TextEditingController();
  final _quotedAmountController = TextEditingController();
  final _whatsappController = TextEditingController();

  DateTime? _selectedDate;

  /// The customer hasn't fixed a date yet; saved with no event date.
  bool _dateUndecided = false;

  /// Create mode: when to call the customer back (none = the usual follow-ups).
  DateTime? _callBackOn;
  DateTime? _quotedAt;
  String? _selectedEventType;
  String? _selectedStatus;
  String? _selectedPriority;
  String? _selectedAssignedTo;

  /// Set when phone lookup suggests a prior handler (create mode).
  String? _handledBeforeHint;

  /// Once the admin picks an assignee manually, lookup won't overwrite it.
  bool _assigneeTouchedByUser = false;
  String? _selectedSource;

  final List<XFile> _selectedImages = [];

  /// Stored images: Storage paths or legacy URLs (see `enquiryImageRefs`).
  final List<String> _existingImages = [];
  final List<String> _pendingRemovedImages = [];
  bool _isLoading = false;
  bool _hydrated = false;
  String? _pendingCreateEnquiryId;

  /// Google Maps place picked for the location text; null for free text.
  EnquiryPlace? _locationPlace;

  /// Functions editor (2+ functions: Haldi, Mehendi, Wedding…); null = single event.
  List<EventFunctionDraft>? _functionDrafts;

  /// A single function's id / time / notes, kept while the simple form shows it
  /// (stored 1-function array, or the editor collapsed back to one function).
  EventFunction? _soloFunction;

  /// The loaded enquiry had a `functions` array (cleared if the save no longer needs it).
  bool _hadFunctionArray = false;

  bool get _functionsMode => _functionDrafts != null;

  // Values as loaded when the edit form opened. Status / assignee / images are only
  // written back if the user changed them, so a save can't undo a change someone else
  // made while this form was open.
  String? _initialStatus;
  String? _initialAssignedTo;
  List<String> _initialImages = const [];

  /// Snapshot of the editable fields as loaded, and the doc's `updatedAt` then. The
  /// save writes only fields that differ from this and detects edits made by someone
  /// else in the meantime (see `enquiryEditDiff` / `enquiryEditConflicts`).
  EnquiryEditValues? _initialValues;
  Object? _initialUpdatedAt;

  // Customer lookup (create mode): existing customer + open-enquiry duplicate warning.
  Timer? _lookupDebounce;
  String? _filledWhatsapp; // WhatsApp number filled in from prefill / "Use details"
  String? _filledWhatsappForPhone; // normalized phone [_filledWhatsapp] belongs to
  String? _lookupPhone; // normalized phone of the last lookup
  CustomerLookupResult? _customerLookup; // non-null only for a known customer
  String? _duplicateDismissedForPhone;

  @override
  void initState() {
    super.initState();
    Log.d(
      'EnquiryFormScreen initState',
      data: {'mode': widget.mode, 'hasEnquiryId': widget.enquiryId != null},
    );

    if (widget.mode != 'edit') {
      // Set default values for dropdowns (create mode only)
      _selectedStatus = 'new';
      _selectedPriority = 'medium';
      _applyPrefill(widget.prefill);
      _hydrated = true;
      _phoneController.addListener(_onPhoneChanged);
      _onPhoneChanged();
      Log.d('EnquiryFormScreen skip load (create mode)');
    } else if (widget.enquiryId != null) {
      Log.d(
        'EnquiryFormScreen scheduled load',
        data: {'enquiryId': widget.enquiryId?.substring(0, 6)},
      );
      _loadEnquiryData();
    }
  }

  Future<void> _loadEnquiryData() async {
    Log.d('EnquiryFormScreen load start', data: {'enquiryId': widget.enquiryId?.substring(0, 6)});
    try {
      final firestoreService = ref.read(firestoreServiceProvider);
      // Money comes from the admin-only financial summary (legacy parent fallback).
      final data = await firestoreService.getEnquiryWithFinancials(widget.enquiryId!);

      if (!mounted) return;
      if (data != null) {
        setState(() {
          _nameController.text = (data['customerName'] as String?) ?? '';
          _phoneController.text = (data['customerPhone'] as String?) ?? '';
          _emailController.text = (data['customerEmail'] as String?) ?? '';
          _whatsappController.text = (data['whatsappNumber'] as String?) ?? '';
          _locationController.text = (data['eventLocation'] as String?) ?? '';
          _locationPlace = EnquiryPlace.fromData(data);
          _notesController.text = enquiryNotesFrom(data) ?? '';

          if (data['totalCost'] != null) {
            _totalCostController.text = amountText(data['totalCost']);
          }
          if (data['advancePaid'] != null) {
            _advancePaidController.text = amountText(data['advancePaid']);
          }
          if (data['quotedAmount'] != null) {
            _quotedAmountController.text = amountText(data['quotedAmount']);
          }
          final quotedAtRaw = data['quotedAt'];
          _quotedAt = parseEnquiryDateTime(quotedAtRaw);

          // Set dropdown values from database
          _selectedEventType = (data['eventTypeValue'] ?? data['eventType']) as String?;
          Log.d('EnquiryFormScreen loaded event type', data: {'eventType': _selectedEventType});

          // Safely set dropdown values - ensure they exist in valid options
          final statusValue = data['statusValue'] as String?;
          _selectedStatus = EnquiryStatus.canonicalValue(statusValue) ?? statusValue;
          _initialStatus = _selectedStatus;

          final priority = (data['priorityValue'] ?? data['priority']) as String?;
          _selectedPriority = priority;

          _selectedAssignedTo = data['assignedTo'] as String?;
          _initialAssignedTo = _selectedAssignedTo;

          final sourceValue = (data['sourceValue'] ?? data['source']) as String?;
          _selectedSource = sourceValue != null && sourceValue.trim().isNotEmpty
              ? sourceValue.trim()
              : null;

          final guestCount = data['guestCount'];
          if (guestCount != null) {
            _guestCountController.text = guestCount.toString();
          }
          final budget = data['budgetRange'] as String?;
          if (budget != null && budget.trim().isNotEmpty) {
            _budgetController.text = budget;
          }

          _selectedDate = parseEnquiryDateTime(data['eventDate']);
          _dateUndecided = _selectedDate == null;

          // Multi-function booking: open the Functions editor.
          final rawFunctions = data['functions'];
          _hadFunctionArray = rawFunctions is List && rawFunctions.isNotEmpty;
          final storedFunctions = _hadFunctionArray ? functionsOf(data) : const <EventFunction>[];
          if (storedFunctions.length > 1) {
            _functionDrafts = [for (final f in storedFunctions) EventFunctionDraft.fromFunction(f)];
          } else if (storedFunctions.length == 1) {
            _soloFunction = storedFunctions.first;
          }

          // Existing images: imagePaths, plus legacy URLs not migrated yet.
          _existingImages
            ..clear()
            ..addAll(enquiryImageRefs(data));
          _initialImages = List.unmodifiable(_existingImages);
          _initialValues = enquiryEditValuesFromData(data);
          _initialUpdatedAt = data['updatedAt'];

          _hydrated = true;
        });
      } else if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Enquiry not found')));
        unawaited(Navigator.of(context).maybePop());
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error loading enquiry data: $e')));
        unawaited(Navigator.of(context).maybePop());
      }
    }
  }

  void _applyPrefill(EnquiryPrefill? prefill) {
    if (prefill == null) return;
    _nameController.text = prefill.customerName ?? '';
    _phoneController.text = prefill.customerPhone ?? '';
    _emailController.text = prefill.customerEmail ?? '';
    _locationController.text = prefill.eventLocation ?? '';
    _whatsappController.text = prefill.whatsappNumber ?? '';
    _filledWhatsapp = prefill.whatsappNumber?.trim();
    _filledWhatsappForPhone = normalizePhone(prefill.customerPhone);
    final source = prefill.source?.trim();
    if (source != null && source.isNotEmpty) _selectedSource = source;
    // "Add another event": the user already said this is a different event.
    if (prefill.fromEnquiryId != null) {
      _duplicateDismissedForPhone = normalizePhone(prefill.customerPhone);
    }
  }

  bool get _isCreateMode => widget.mode != 'edit';

  /// Separate WhatsApp number to save; null when empty or the same as the phone.
  String? get _currentWhatsapp {
    final text = _whatsappController.text.trim();
    if (text.isEmpty || normalizePhone(text) == normalizePhone(_phoneController.text)) return null;
    return text;
  }

  /// A filled-in WhatsApp number belongs to the customer it came from: typing another
  /// phone number clears it, so messages can't go to the previous customer.
  void _dropWhatsappOfPreviousPhone(String normalizedPhone) {
    final filled = _filledWhatsapp;
    if (filled == null || normalizedPhone == _filledWhatsappForPhone) return;
    if (_whatsappController.text.trim() == filled) _whatsappController.clear();
    _filledWhatsapp = null;
    _filledWhatsappForPhone = null;
  }

  /// Debounced lookup once the phone has enough digits (create mode only).
  void _onPhoneChanged() {
    if (!_isCreateMode) return;
    final text = _phoneController.text;
    final normalized = normalizePhone(text);
    _dropWhatsappOfPreviousPhone(normalized);
    if (phoneDigitCount(text) < CustomerLookupService.minDigits) {
      _lookupDebounce?.cancel();
      _lookupPhone = null;
      if (_customerLookup != null || _handledBeforeHint != null) {
        setState(() {
          _customerLookup = null;
          _clearPriorAssigneeSuggestion();
        });
      }
      return;
    }
    if (normalized == _lookupPhone) return;
    _lookupDebounce?.cancel();
    // A different number: drop the previous customer's cards straight away.
    if (_customerLookup != null || _handledBeforeHint != null) {
      setState(() {
        _customerLookup = null;
        _clearPriorAssigneeSuggestion();
      });
    }
    _lookupDebounce = Timer(
      const Duration(milliseconds: 500),
      () => _runCustomerLookup(normalized),
    );
  }

  /// Never throws: a failed lookup just shows no cards.
  Future<void> _runCustomerLookup(String normalized) async {
    _lookupPhone = normalized;
    final result = await ref
        .read(customerLookupServiceProvider)
        .lookupOrNull(_phoneController.text.trim());
    if (!mounted) return;
    if (normalizePhone(_phoneController.text) != normalized) return; // phone changed meanwhile
    if (result == null) {
      // Allow a retry on the next edit.
      _lookupPhone = null;
    }
    setState(() {
      _customerLookup = (result?.isKnownCustomer ?? false) ? result : null;
      _applyPriorAssigneeSuggestion(_customerLookup);
    });
  }

  void _clearPriorAssigneeSuggestion() {
    if (_assigneeTouchedByUser) {
      _handledBeforeHint = null;
      return;
    }
    if (_handledBeforeHint != null) {
      _selectedAssignedTo = null;
    }
    _handledBeforeHint = null;
  }

  /// Create mode: pre-select the most recent active prior assignee.
  void _applyPriorAssigneeSuggestion(CustomerLookupResult? lookup) {
    if (!_isCreateMode || _assigneeTouchedByUser) return;
    final prior = lookup == null ? null : priorActiveAssigneeEvent(lookup.events);
    if (prior == null) {
      _handledBeforeHint = null;
      return;
    }
    _selectedAssignedTo = prior.assignedTo;
    final name = prior.assignedToName?.trim();
    _handledBeforeHint = (name != null && name.isNotEmpty) ? name : null;
  }

  void _onAssignedToChanged(String? value) {
    setState(() {
      _assigneeTouchedByUser = true;
      _selectedAssignedTo = value;
      _handledBeforeHint = null;
    });
  }

  /// The lookup result for the phone currently typed, if any.
  CustomerLookupResult? get _currentCustomerLookup {
    final lookup = _customerLookup;
    if (lookup == null) return null;
    if (normalizePhone(_phoneController.text) != _lookupPhone) return null;
    return lookup;
  }

  bool get _duplicateWarningDismissed =>
      _duplicateDismissedForPhone != null && _duplicateDismissedForPhone == _lookupPhone;

  void _dismissDuplicateWarning() {
    setState(() => _duplicateDismissedForPhone = _lookupPhone);
  }

  /// Fields "Use details" would change: empty ones are filled, typed ones differ.
  ({bool fillsEmpty, List<String> conflicts}) _customerDetailsDiff(CustomerSummary customer) {
    var fillsEmpty = false;
    final conflicts = <String>[];
    void check(String label, String current, String? incoming) {
      final value = incoming?.trim() ?? '';
      if (value.isEmpty) return;
      if (current.trim().isEmpty) {
        fillsEmpty = true;
      } else if (current.trim().toLowerCase() != value.toLowerCase()) {
        conflicts.add(label);
      }
    }

    check('Name', _nameController.text, customer.name);
    check('Email', _emailController.text, customer.email);
    check('WhatsApp', _currentWhatsapp ?? '', customer.whatsappNumber);
    return (fillsEmpty: fillsEmpty, conflicts: conflicts);
  }

  bool _canUseCustomerDetails(CustomerSummary customer) {
    final diff = _customerDetailsDiff(customer);
    return diff.fillsEmpty || diff.conflicts.isNotEmpty;
  }

  /// Fills empty name / email / WhatsApp; asks before replacing typed values.
  Future<void> _useCustomerDetails(CustomerSummary customer) async {
    final diff = _customerDetailsDiff(customer);
    var overwrite = false;
    if (diff.conflicts.isNotEmpty) {
      overwrite = await ConfirmationDialog.show(
        context: context,
        title: 'Replace typed details?',
        message:
            '${diff.conflicts.join(', ')} already filled in differently. Replace with the '
            'details from ${customer.name}\'s earlier enquiry?',
        confirmText: 'Replace',
        cancelText: 'Keep mine',
        icon: Icons.person_search_outlined,
      );
      if (!mounted) return;
    }
    String pick(String current, String? incoming) {
      final value = incoming?.trim() ?? '';
      if (value.isEmpty) return current;
      if (current.trim().isEmpty || overwrite) return value;
      return current;
    }

    setState(() {
      _nameController.text = pick(_nameController.text, customer.name);
      _emailController.text = pick(_emailController.text, customer.email);
      final whatsapp = pick(_currentWhatsapp ?? '', customer.whatsappNumber);
      _whatsappController.text = whatsapp;
      _filledWhatsapp = whatsapp.isEmpty ? null : whatsapp;
      _filledWhatsappForPhone = _lookupPhone;
    });
  }

  /// Opens an existing enquiry if the user may read it (admin or assignee).
  void _openExistingEnquiry(CustomerEvent event) {
    final isAdmin = ref.read(isAdminProvider);
    if (!event.canOpen(isAdmin: isAdmin)) {
      final who = event.assignedToName;
      final message = who == null
          ? 'Ask an admin — it\'s unassigned'
          : 'Ask an admin — it\'s assigned to $who';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(builder: (_) => EnquiryDetailsScreen(enquiryId: event.id)),
    );
  }

  /// In create mode, confirms before saving when the customer has an open enquiry
  /// and the warning wasn't dismissed. Lookup problems never block the save.
  Future<bool> _confirmPossibleDuplicate() async {
    if (!_isCreateMode) return true;
    if (_lookupDebounce?.isActive ?? false) {
      // Saved before the debounced lookup ran: check now, but never wait long.
      _lookupDebounce!.cancel();
      try {
        await _runCustomerLookup(
          normalizePhone(_phoneController.text),
        ).timeout(const Duration(seconds: 4));
      } catch (e) {
        Log.w('EnquiryFormScreen: duplicate check skipped', data: {'error': e.toString()});
      }
      if (!mounted) return false;
    }
    final lookup = _currentCustomerLookup;
    if (lookup == null || _duplicateWarningDismissed) return true;
    final open = lookup.openEventList;
    if (open.isEmpty) return true;
    final first = open.first;
    final assignee = first.assignedToName;
    final confirmed = await ConfirmationDialog.show(
      context: context,
      title: 'Possible duplicate — create anyway?',
      message:
          '${lookup.customer?.name ?? 'This customer'} already has an open enquiry: '
          '${customerEventSummary(first)}${assignee != null ? ' (assigned to $assignee)' : ''}.',
      confirmText: 'Create anyway',
      cancelText: 'Cancel',
      icon: Icons.warning_amber_rounded,
    );
    return confirmed && mounted;
  }

  /// Existing-customer / open-enquiry cards under the phone field (create mode).
  Widget? _customerMatchCards() {
    if (!_isCreateMode) return null;
    final lookup = _currentCustomerLookup;
    final customer = lookup?.customer;
    if (lookup == null || customer == null) return null;
    final open = lookup.openEventList;
    final showWarning = open.isNotEmpty && !_duplicateWarningDismissed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExistingCustomerCard(
          result: lookup,
          onUseDetails: _canUseCustomerDetails(customer)
              ? () => _useCustomerDetails(customer)
              : null,
        ),
        if (showWarning) ...[
          const SizedBox(height: AppTokens.space2),
          OpenEnquiryWarningCard(
            customerName: customer.name,
            openEvents: open,
            onOpen: _openExistingEnquiry,
            onDismiss: _dismissDuplicateWarning,
          ),
        ],
      ],
    );
  }

  /// "+ Add another function": the first card is pre-filled from the event type /
  /// date / location already entered; later presses add an empty card.
  void _addFunction() {
    setState(() {
      _dateUndecided = false;
      final drafts = _functionDrafts;
      if (drafts == null) {
        final solo = _soloFunction;
        _functionDrafts = [
          EventFunctionDraft(
            id: solo?.id ?? newEventFunctionId(),
            eventType: _selectedEventType,
            date: _selectedDate,
            time: solo?.time,
            location: _locationController.text,
            place: _locationPlace,
            notes: solo?.notes,
          ),
          EventFunctionDraft.blank(),
        ];
      } else {
        drafts.add(EventFunctionDraft.blank());
      }
    });
  }

  /// Removes a card; down to one function the form returns to the simple fields.
  void _removeFunction(EventFunctionDraft draft) {
    final drafts = _functionDrafts;
    if (drafts == null) return;
    final retired = <EventFunctionDraft>[draft];
    setState(() {
      drafts.remove(draft);
      if (drafts.length <= 1) {
        final last = drafts.isEmpty ? null : drafts.first;
        if (last != null) {
          _selectedEventType = last.eventType;
          _selectedDate = last.date;
          _locationController.text = last.locationController.text;
          _locationPlace = last.place;
          final notes = last.notesController.text.trim();
          _soloFunction = last.isComplete
              ? EventFunction(
                  id: last.id,
                  eventType: last.eventType!,
                  date: last.date!,
                  time: last.time,
                  notes: notes.isEmpty ? null : notes,
                )
              : null;
          retired.add(last);
        }
        _functionDrafts = null;
      }
    });
    // The removed cards' fields still hold the controllers until this frame is built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final d in retired) {
        d.dispose();
      }
    });
  }

  /// A card changed: rebuild and keep the cards ordered by date.
  void _onFunctionChanged() {
    final drafts = _functionDrafts;
    if (drafts == null) return;
    setState(() => _functionDrafts = sortFunctionDrafts(drafts));
  }

  /// Functions to save, or null for a plain single event (legacy shape).
  List<EventFunction>? _functionsToSave(DropdownLookup lookup) {
    final drafts = _functionDrafts;
    if (drafts != null) {
      return [for (final d in drafts) d.toFunction(labelFor: lookup.labelForEventType)];
    }
    final solo = _soloFunction;
    final type = _selectedEventType;
    final date = _selectedDate;
    if (solo == null || type == null || date == null) return null;
    final text = _locationController.text.trim();
    final single = EventFunction(
      id: solo.id,
      eventType: type,
      eventTypeLabel: lookup.labelForEventType(type),
      date: DateTime(date.year, date.month, date.day),
      time: solo.time,
      notes: solo.notes,
      location: text.isEmpty ? null : text,
      locationArea: text.isEmpty ? null : _locationPlace?.area,
      locationPlaceId: text.isEmpty ? null : _locationPlace?.placeId,
      locationAddress: text.isEmpty ? null : _locationPlace?.address,
    );
    return needsFunctionArray([single]) ? [single] : null;
  }

  @override
  void dispose() {
    for (final d in _functionDrafts ?? const <EventFunctionDraft>[]) {
      d.dispose();
    }
    _lookupDebounce?.cancel();
    _phoneController.removeListener(_onPhoneChanged);
    _nameController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _locationController.dispose();
    _notesController.dispose();
    _guestCountController.dispose();
    _budgetController.dispose();
    _totalCostController.dispose();
    _advancePaidController.dispose();
    _quotedAmountController.dispose();
    _whatsappController.dispose();
    super.dispose();
  }

  /// `quotedAmount` / `quotedAt` to write. `quotedAt` defaults to now the first
  /// time an amount is entered. Returns only fields that differ from [oldData].
  Map<String, Object?> _quoteFields(Map<String, dynamic> oldData) {
    final amount = _parseDouble(_quotedAmountController.text);
    final oldAmount = (oldData['quotedAmount'] as num?)?.toDouble();
    final oldAtRaw = oldData['quotedAt'];
    final oldAt = oldAtRaw is Timestamp ? oldAtRaw.toDate() : null;
    if (amount == null) {
      if (oldAmount == null) return const {};
      return {'quotedAmount': null, 'quotedAt': null};
    }
    final at = _quotedAt ?? oldAt ?? DateTime.now();
    return {
      if (amount != oldAmount) 'quotedAmount': amount,
      if (oldAt == null || at != oldAt) 'quotedAt': Timestamp.fromDate(at),
    };
  }

  /// Maps place fields to write on edit: the picked place (absent parts deleted),
  /// or deletes for all of them when the place was removed. Nothing when the
  /// enquiry never had a place and still has none.
  ///
  /// Free text (no place) on an approved enquiry also stores the text as
  /// `locationArea` (same as the approve sheet) so area analytics groups it.
  Map<String, Object> _locationPlaceFields(
    Map<String, dynamic> oldData, {
    required String locationText,
    required bool approved,
    required EnquiryPlace? place,
  }) {
    if (place == null) {
      final typedArea = approved && !isVagueLocation(locationText) ? locationText.trim() : null;
      final hadPlace = EnquiryPlace.fieldKeys.any(oldData.containsKey);
      if (typedArea != null) {
        return {
          for (final key in EnquiryPlace.fieldKeys)
            if (key == EnquiryPlace.areaField)
              key: typedArea
            else if (oldData.containsKey(key))
              key: FieldValue.delete(),
        };
      }
      if (!hadPlace) return const {};
      // A typed area (no place id) stays while the text it came from is unchanged.
      final oldText = ((oldData['eventLocation'] as String?) ?? '').trim();
      if (!oldData.containsKey(EnquiryPlace.placeIdField) && oldText == locationText.trim()) {
        return const {};
      }
      return {for (final key in EnquiryPlace.fieldKeys) key: FieldValue.delete()};
    }
    final fields = place.toFields();
    return {for (final key in EnquiryPlace.fieldKeys) key: fields[key] ?? FieldValue.delete()};
  }

  double? _parseDouble(String? value) {
    if (value == null || value.trim().isEmpty) return null;
    return double.tryParse(value.trim());
  }

  Future<void> _submitForm() async {
    if (!_formKey.currentState!.validate()) return;
    final drafts = _functionDrafts;
    if (drafts != null) {
      final incomplete = drafts.indexWhere((d) => !d.isComplete);
      if (incomplete >= 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Function ${incomplete + 1} needs a type and a date')),
        );
        return;
      }
    } else if (_selectedDate == null && !_dateUndecided) {
      _snack('Please select an event date, or tick "Date not decided yet"');
      return;
    } else if (_selectedDate == null && _isBookingStatus(_selectedStatus)) {
      _snack('A booking needs an event date');
      return;
    } else if (_selectedEventType == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Please select an event type')));
      return;
    }

    if (_selectedSource == null || _selectedSource!.trim().isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Please select a lead source')));
      return;
    }

    if (!await _confirmPossibleDuplicate()) return;
    if (!mounted) return;

    setState(() {
      _isLoading = true;
    });

    try {
      final currentUser = ref.read(currentUserWithFirestoreProvider).value;
      if (currentUser == null) {
        throw Exception('User not authenticated');
      }

      if (widget.mode == 'edit' && widget.enquiryId != null) {
        // Update existing enquiry
        await _updateEnquiry(currentUser);
      } else {
        // Create new enquiry
        await _createEnquiry(currentUser);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error ${widget.mode == 'edit' ? 'updating' : 'creating'} enquiry: $e'),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  void _snack(String message) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));

  static bool _isBookingStatus(String? status) =>
      EnquiryStatus.isApproved(status) ||
      EnquiryStatus.fromValue(status) == EnquiryStatus.completed;

  /// Runs the normal approval steps (Confirm booking sheet, date clash) on an enquiry
  /// that was just saved as In Talks. False = cancelled; it stays In Talks.
  Future<bool> _approveAfterCreate(
    String enquiryId, {
    required UserModel currentUser,
    required List<DateTime> days,
  }) async {
    final booking = await ensureApprovalBooking(
      context,
      ref,
      enquiryId: enquiryId,
      data: const {},
      isAdmin: ref.read(isAdminProvider),
    );
    if (!booking.proceed || !mounted) return false;
    final proceed = await confirmApprovedDateClash(
      context,
      ref,
      eventDates: days,
      excludeEnquiryId: enquiryId,
      isDateChange: false,
    );
    if (!proceed || !mounted) return false;
    await ref
        .read(enquiryRepositoryProvider)
        .updateStatus(
          id: enquiryId,
          nextStatus: EnquiryStatus.approved.value,
          userId: currentUser.uid,
          extraFields: booking.fields,
        );
    return true;
  }

  Future<void> _createEnquiry(UserModel currentUser) async {
    final firestoreService = ref.read(firestoreServiceProvider);
    final dropdownLookup = await ref.read(dropdownLookupProvider.future);
    final isAdmin = ref.read(isAdminProvider);

    // Approved goes through the normal approval steps once the enquiry exists.
    final wantsApproval = isAdmin && EnquiryStatus.isApproved(_selectedStatus);
    final statusValue = (wantsApproval || EnquiryStatus.isInTalks(_selectedStatus))
        ? EnquiryStatus.inTalks.value
        : EnquiryStatus.newEnquiry.value;
    final statusLabel = dropdownLookup.labelForStatus(statusValue);

    // Multi-function booking: top-level type / date / location follow the functions
    // (main function, last date) — see functionSyncFields.
    final functions = _functionsToSave(dropdownLookup);
    final multi = _functionsMode && functions != null;
    final main = multi ? mainFunctionOf(functions) : null;
    final syncLocation = multi ? functionSyncFields(functions)['eventLocation'] as String? : null;
    final eventTypeValue = main?.eventType ?? _selectedEventType!;
    final eventTypeLabel = main?.label ?? dropdownLookup.labelForEventType(eventTypeValue);
    final eventDate = multi ? sortEventFunctions(functions).last.day : _selectedDate;
    final place = multi ? null : _locationPlace;

    final priorityValue = _selectedPriority ?? 'medium';
    final priorityLabel = dropdownLookup.labelForPriority(priorityValue);

    // Staff creates are always self-assigned New with no money / quotes.
    final assignedTo = isAdmin ? _selectedAssignedTo : currentUser.uid;
    final totalCost = isAdmin ? _parseDouble(_totalCostController.text) : null;
    final advancePaid = isAdmin ? _parseDouble(_advancePaidController.text) : null;
    final paymentStatusValue = isAdmin
        ? derivePaymentStatus(total: totalCost, advance: advancePaid)
        : null;
    final paymentStatusLabel = paymentStatusValue == null
        ? null
        : dropdownLookup.labelForPaymentStatus(paymentStatusValue);

    final sourceValue = _selectedSource!;
    final sourceLabel = dropdownLookup.labelForSource(sourceValue);

    final quoteFields = isAdmin ? _quoteFields(const {}) : const <String, Object?>{};
    final pendingId = _pendingCreateEnquiryId ??= firestoreService.newEnquiryId();

    final enquiryId = await firestoreService.createEnquiry(
      enquiryId: pendingId,
      extraFinancialFields: quoteFields.isNotEmpty ? quoteFields : null,
      customerName: tidyPersonName(_nameController.text),
      customerEmail: _emailController.text.trim(),
      customerPhone: _phoneController.text.trim(),
      eventType: eventTypeValue,
      eventDate: eventDate,
      eventLocation: multi ? (syncLocation ?? '') : _locationController.text.trim(),
      guestCount: int.tryParse(_guestCountController.text.trim()) ?? 0,
      budgetRange: _budgetController.text.trim(),
      description: _notesController.text.trim(),
      createdBy: currentUser.uid,
      priority: priorityValue,
      source: sourceValue,
      totalCost: totalCost,
      advancePaid: advancePaid,
      paymentStatus: paymentStatusValue,
      assignedTo: assignedTo,
      statusValue: statusValue,
      statusLabel: statusLabel,
      eventTypeLabel: eventTypeLabel,
      priorityLabel: priorityLabel,
      sourceLabel: sourceLabel,
      paymentStatusLabel: paymentStatusLabel,
      whatsappNumber: _currentWhatsapp,
      locationPlaceId: place?.placeId,
      locationAddress: place?.address,
      locationLat: place?.lat,
      locationLng: place?.lng,
      locationArea: place?.area,
      locationCity: place?.city,
      functions: functions,
      callBackAt: wantsApproval ? null : _callBackOn,
    );

    // Upload reference images if any and save their Storage paths
    if (_selectedImages.isNotEmpty) {
      try {
        final paths = await _uploadImages(enquiryId);
        if (paths.isNotEmpty) {
          await firestoreService.updateEnquiry(enquiryId, {
            kImagePathsField: FieldValue.arrayUnion(paths),
            'updatedBy': currentUser.uid,
          });
          // Clear selected images after successful upload
          if (mounted) {
            setState(() {
              _selectedImages.clear();
            });
          }
        }
      } catch (e) {
        Log.e('Error uploading images', error: e);
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('Error uploading images: $e')));
        }
      }
    }

    // Record audit trail for assignment if assigned
    if (assignedTo != null) {
      final auditService = ref.read(auditServiceProvider);
      await auditService.recordChange(
        enquiryId: enquiryId,
        fieldChanged: 'assignedTo',
        oldValue: null,
        newValue: assignedTo,
      );
    }

    // Best-effort: save customer to this phone's contacts (does not block save).
    if (mounted) {
      await WhatsAppContacts.saveCustomerIfNeeded(
        context: context,
        customerName: tidyPersonName(_nameController.text),
        customerPhone: _phoneController.text.trim(),
        whatsappPhone: _currentWhatsapp,
        eventDate: eventDate,
      );
    }

    var approved = false;
    if (wantsApproval && eventDate != null && mounted) {
      try {
        approved = await _approveAfterCreate(
          enquiryId,
          currentUser: currentUser,
          days: distinctBookingDays(multi ? [for (final f in functions) f.day] : [eventDate]),
        );
      } catch (e) {
        Log.e('EnquiryFormScreen: approve after create failed', error: e);
      }
    }

    if (mounted) {
      _snack(switch ((wantsApproval, approved)) {
        (true, true) => 'Booking saved as Approved',
        (true, false) => 'Saved as In Talks — not approved yet',
        _ => 'Enquiry created',
      });
      Navigator.of(context).pop();
    }
  }

  /// Event type labels for the search index; an enquiry without a date has no functions.
  static List<String> _storedTypeLabels(Map<String, dynamic> data) {
    final labels = functionTypeLabels(functionsOf(data));
    if (labels.isNotEmpty) return labels;
    final label = (data['eventTypeLabel'] ?? data['eventTypeValue'] ?? data['eventType']);
    return [if (label is String) label];
  }

  static String _canonicalOldStatus(Map<String, dynamic> data) {
    final raw = data['statusValue'] as String?;
    return EnquiryStatus.canonicalValue(raw) ?? raw ?? 'new';
  }

  /// Current form values as a comparable snapshot (see [enquiryEditValues]).
  ///
  /// A multi-function booking derives type / date / location from its functions,
  /// so those keep their loaded values here and the `functions` field carries the change.
  EnquiryEditValues _currentEditValues({required List<EventFunction>? functions}) {
    final initial = _initialValues;
    final guestText = _guestCountController.text.trim();
    final values = enquiryEditValues(
      name: _nameController.text,
      email: _emailController.text,
      phone: _phoneController.text,
      whatsapp: _currentWhatsapp,
      eventType: _selectedEventType,
      eventDate: _selectedDate,
      functions: functions,
      location: _locationController.text,
      place: _locationPlace,
      guests: int.tryParse(guestText),
      budget: _budgetController.text,
      notes: _notesController.text,
      source: _selectedSource,
      priority: _selectedPriority,
      images: [..._existingImages, for (final x in _selectedImages) 'local:${x.path}'],
      totalCost: _parseDouble(_totalCostController.text),
      advancePaid: _parseDouble(_advancePaidController.text),
      quotedAmount: _parseDouble(_quotedAmountController.text),
      quotedAt: _quotedAt,
    );
    if (initial != null) {
      if (_functionsMode && functions != null) {
        for (final key in enquiryEventFieldKeys) {
          if (key != EnquiryEditField.functions) values[key] = initial[key];
        }
      }
    }
    return values;
  }

  /// Asks which version to keep when [fields] changed on the server too. Dismissing
  /// the dialog keeps theirs. True = overwrite with the user's values.
  Future<bool> _confirmOverwriteConflicts(List<String> fields) {
    final labels = enquiryEditFieldLabels(fields).join(', ');
    return ConfirmationDialog.show(
      context: context,
      title: 'Edited by someone else',
      message:
          'Someone else updated $labels while you were editing. Keep their version, or '
          'overwrite it with yours? Your other changes are saved either way.',
      confirmText: 'Overwrite with mine',
      cancelText: 'Keep theirs',
      icon: Icons.sync_problem_outlined,
    );
  }

  /// The phone changed but the separate WhatsApp number didn't: messages would keep
  /// going to the old one, so ask. False = the user wants to go back to the form.
  Future<bool> _checkWhatsappAfterPhoneChange() async {
    final initial = _initialValues;
    final whatsapp = _currentWhatsapp;
    if (initial == null || whatsapp == null) return true;
    final phone = _phoneController.text.trim();
    final oldPhone = initial[EnquiryEditField.phone] as String?;
    if (normalizePhone(phone) == normalizePhone(oldPhone)) return true;
    if (initial[EnquiryEditField.whatsapp] != whatsapp) return true;
    final useNew = await ConfirmationDialog.show(
      context: context,
      title: 'Use the new number on WhatsApp too?',
      message: 'WhatsApp messages still go to $whatsapp.',
      confirmText: 'Use $phone',
      cancelText: 'Keep $whatsapp',
      icon: Icons.chat_outlined,
    );
    if (!mounted) return false;
    if (useNew) _whatsappController.clear();
    return true;
  }

  Future<void> _updateEnquiry(UserModel currentUser) async {
    if (!await _checkWhatsappAfterPhoneChange()) return;
    final firestoreService = ref.read(firestoreServiceProvider);
    final dropdownLookup = await ref.read(dropdownLookupProvider.future);

    // Fetch the current server data: what we compare against and merge into.
    final oldEnquiryData = await firestoreService.getEnquiryWithFinancials(widget.enquiryId!) ?? {};
    if (!mounted) return;

    // Status: only the user's own change is written. If they didn't touch the status
    // control, keep whatever is stored now (it may have been changed elsewhere since the
    // form opened) and don't log history or send a status push.
    final oldStatusValue = _canonicalOldStatus(oldEnquiryData);
    final initialStatus = EnquiryStatus.canonicalValue(_initialStatus) ?? _initialStatus ?? 'new';
    final selectedStatus =
        EnquiryStatus.canonicalValue(_selectedStatus) ?? _selectedStatus ?? 'new';
    final userChangedStatus = selectedStatus != initialStatus;
    final statusValue = userChangedStatus ? selectedStatus : oldStatusValue;
    final statusDidChange = userChangedStatus && oldStatusValue != statusValue;
    final statusLabel = dropdownLookup.labelForStatus(statusValue);
    final reopening = statusDidChange && EnquiryStageFields.clearsLostFields(statusValue);

    // Assignee: same rule as status.
    final previousAssignee = oldEnquiryData['assignedTo'] as String?;
    final userChangedAssignee = _selectedAssignedTo != _initialAssignedTo;
    final assigneeWrite = userChangedAssignee && _selectedAssignedTo != previousAssignee;
    final assignedTo = userChangedAssignee ? _selectedAssignedTo : previousAssignee;

    // Functions: a multi-function booking writes `functions` + synced top-level
    // fields (type = main function, eventDate = last function, location = main's).
    final functions = _functionsToSave(dropdownLookup);
    final multi = _functionsMode && functions != null;

    // What the user changed vs the loaded snapshot, minus what is already on the
    // server. If someone else changed one of the same fields meanwhile, ask.
    final server = enquiryEditValuesFromData(oldEnquiryData);
    final initial = _initialValues ?? server;
    final current = _currentEditValues(functions: functions);
    final serverMoved = enquiryServerMovedSince(_initialUpdatedAt, oldEnquiryData['updatedAt']);
    final conflicts = enquiryEditConflicts(
      initial: initial,
      current: current,
      server: server,
      serverMoved: serverMoved,
    );
    var keepTheirs = true;
    if (conflicts.isNotEmpty) {
      final overwrite = await _confirmOverwriteConflicts(conflicts);
      if (!mounted) return;
      keepTheirs = !overwrite;
    }
    final write = enquiryEditWriteFields(
      initial: initial,
      current: current,
      server: server,
      serverMoved: serverMoved,
      keepTheirs: keepTheirs,
    );
    bool w(String field) => write.contains(field);

    if (write.isEmpty && !statusDidChange && !assigneeWrite) {
      _closeWithoutChanges();
      return;
    }

    final syncFields = functions == null
        ? null
        : functionSyncFields(functions, existing: oldEnquiryData);
    final eventTypeValue = multi
        ? syncFields!['eventTypeValue']! as String
        : (_selectedEventType ?? 'event');
    final eventTypeLabel = multi
        ? syncFields!['eventTypeLabel']! as String
        : dropdownLookup.labelForEventType(eventTypeValue);
    final newEventDate = multi ? sortEventFunctions(functions).last.day : _selectedDate;

    final priorityValue = _selectedPriority;
    final priorityLabel = priorityValue != null
        ? dropdownLookup.labelForPriority(priorityValue)
        : null;

    final sourceValue = _selectedSource!;
    final sourceLabel = dropdownLookup.labelForSource(sourceValue);

    final newCustomerName = tidyPersonName(_nameController.text);
    final newCustomerEmail = _emailController.text.trim();
    final guestCountText = _guestCountController.text.trim();
    final newGuestCount = int.tryParse(guestCountText);
    final newBudgetRange = _budgetController.text.trim();
    final newCustomerPhone = _phoneController.text.trim();
    final newDescription = _notesController.text.trim();
    final serverLocation = ((oldEnquiryData['eventLocation'] as String?) ?? '').trim();
    final newEventLocation = multi
        ? ((syncFields!['eventLocation'] as String?) ?? serverLocation)
        : _locationController.text.trim();
    final newLocationArea = multi && syncFields!.containsKey(EnquiryPlace.areaField)
        ? syncFields[EnquiryPlace.areaField] as String?
        : (multi ? oldEnquiryData[EnquiryPlace.areaField] as String? : _locationPlace?.area);

    // Event fields as they will be after this save (server values for what isn't written).
    final functionsWritten = multi && w(EnquiryEditField.functions);
    final locationWritten = w(EnquiryEditField.location) || functionsWritten;
    final placeWritten = w(EnquiryEditField.place);
    final dateWritten = w(EnquiryEditField.eventDate) || functionsWritten;
    final effectiveLocation = locationWritten ? newEventLocation : serverLocation;
    final effectiveArea = functionsWritten
        ? newLocationArea
        : (locationWritten || placeWritten)
        ? _locationPlace?.area
        : oldEnquiryData[EnquiryPlace.areaField] as String?;
    final effectiveEventDate = dateWritten
        ? newEventDate
        : (parseEnquiryDateTime(oldEnquiryData['eventDate']) ?? newEventDate);

    if (_isBookingStatus(statusValue) && effectiveEventDate == null) {
      _snack('A booking needs an event date');
      return;
    }
    // A reopened enquiry whose date has passed would be closed again by the daily job.
    if (statusDidChange &&
        effectiveEventDate != null &&
        isReopening(oldStatusValue, statusValue) &&
        DateUtils.dateOnly(effectiveEventDate).isBefore(DateUtils.dateOnly(DateTime.now()))) {
      _snack('Choose a new event date to reopen this enquiry');
      return;
    }

    // Money (admin only): derived payment status travels with the amounts.
    final oldTotalCost = oldEnquiryData['totalCost'] as num?;
    final oldAdvancePaid = oldEnquiryData['advancePaid'] as num?;
    final totalWritten = w(EnquiryEditField.totalCost);
    final advanceWritten = w(EnquiryEditField.advancePaid);
    final amountFields = (totalWritten || advanceWritten)
        ? bookingAmountFields(
            oldData: oldEnquiryData,
            totalText: totalWritten
                ? _totalCostController.text
                : amountText(oldEnquiryData['totalCost']),
            advanceText: advanceWritten
                ? _advancePaidController.text
                : amountText(oldEnquiryData['advancePaid']),
            paymentStatusLabel: dropdownLookup.labelForPaymentStatus,
          )
        : const <String, Object?>{};
    final newTotalCost = amountFields.containsKey('totalCost')
        ? amountFields['totalCost'] as double?
        : oldTotalCost?.toDouble();
    final newAdvancePaid = amountFields.containsKey('advancePaid')
        ? amountFields['advancePaid'] as double?
        : oldAdvancePaid?.toDouble();
    final paymentStatusValue = amountFields.containsKey('paymentStatusValue')
        ? amountFields['paymentStatusValue'] as String?
        : (oldEnquiryData['paymentStatusValue'] ?? oldEnquiryData['paymentStatus']) as String?;

    // Show confirmation for financial changes (admin only)
    final isFinancialChange =
        amountFields.containsKey('totalCost') || amountFields.containsKey('advancePaid');
    if (isFinancialChange) {
      final roleAsync = ref.read(roleProvider);
      final isAdmin = roleAsync.valueOrNull == UserRole.admin;

      if (isAdmin) {
        final message = buildFinancialChangeMessage(
          oldTotalCost: oldTotalCost,
          newTotalCost: newTotalCost,
          oldAdvancePaid: oldAdvancePaid,
          newAdvancePaid: newAdvancePaid,
        );

        final confirmed = await ConfirmationDialog.show(
          context: context,
          title: 'Update Financial Information',
          message: message,
          confirmText: 'Update',
          cancelText: 'Cancel',
          isDestructive: false,
          icon: Icons.attach_money,
        );

        if (!confirmed || !mounted) {
          return; // User cancelled, don't save
        }
      }
    }

    // Approving needs a known location (area at minimum), matching the rules, which
    // only check the move into Approved. Checked before the date-clash warning.
    if (statusDidChange &&
        EnquiryStatus.isApproved(statusValue) &&
        !isLocationKnown(area: effectiveArea, eventLocation: effectiveLocation)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            multi
                ? 'Location is required to approve — add the area to the main function'
                : EnquiryLocationField.approvalRequiredMessage,
          ),
        ),
      );
      return;
    }

    // Approved bookings: warn about other approved events on the booking's days when
    // this save approves it (every function day), or moves an approved booking to new
    // days (only function days that weren't there before).
    if (EnquiryStatus.isApproved(statusValue)) {
      final approving = statusDidChange;
      final oldDays = functionDaysOf(oldEnquiryData).toSet();
      final newDays = (dateWritten || w(EnquiryEditField.functions))
          ? distinctBookingDays(multi ? [for (final f in functions) f.day] : [?newEventDate])
          : oldDays.toList();
      final daysToCheck = approving ? newDays : newDays.where((d) => !oldDays.contains(d)).toList();
      if (daysToCheck.isNotEmpty) {
        final proceed = await confirmApprovedDateClash(
          context,
          ref,
          eventDates: daysToCheck,
          excludeEnquiryId: widget.enquiryId,
          isDateChange: !approving,
        );
        if (!proceed || !mounted) return;
      }
    }

    // Moving to a lost status asks why (same rule as every other status path).
    LostReasonChoice? lostChoice;
    if (statusDidChange && EnquiryStatus.isLost(statusValue)) {
      if (!mounted) return;
      final prompt = await promptLostReasonIfNeeded(context, statusValue);
      if (!prompt.proceed || !mounted) return;
      lostChoice = prompt.choice;
    }

    // Images: upload only when the user changed them. Removals are applied to the
    // server's current lists, so images someone else added meanwhile are kept.
    // New uploads are stored as Storage paths (imagePaths), never as URLs.
    final imagesWritten = w(EnquiryEditField.images);
    final serverImageCount = enquiryImageRefs(oldEnquiryData).length;
    final removedImages = _initialImages.where((r) => !_existingImages.contains(r)).toSet();
    List<String> newImagePaths = [];
    if (imagesWritten && _selectedImages.isNotEmpty) {
      try {
        final paths = await _uploadImages(widget.enquiryId!);
        if (paths.isNotEmpty) {
          Log.d(
            'EnquiryFormScreen uploaded new images',
            data: {'enquiryId': widget.enquiryId, 'count': paths.length},
          );
          newImagePaths = paths;
          // Clear selected images after successful upload
          if (mounted) {
            setState(() {
              _selectedImages.clear();
            });
          }
        }
      } catch (e) {
        Log.e('Error uploading images', error: e);
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('Error uploading images: $e')));
        }
        // Continue with update even if image upload fails
      }
    }
    final imagesEditedLocally = imagesWritten && removedImages.isNotEmpty;
    final imageLists = imagesEditedLocally
        ? enquiryImageListsAfterEdit(
            oldEnquiryData,
            removedRefs: removedImages,
            addedPaths: newImagePaths,
          )
        : const <String, List<String>>{};
    final newImageCount = !imagesWritten
        ? serverImageCount
        : imagesEditedLocally
        ? enquiryImageRefs({...oldEnquiryData, ...imageLists}).length
        : serverImageCount + newImagePaths.length;

    // Update UI state to include new images for immediate display
    if (newImagePaths.isNotEmpty && mounted) {
      setState(() {
        _existingImages.addAll(newImagePaths);
      });
    }

    Log.d(
      'EnquiryFormScreen updating images field',
      data: {
        'enquiryId': widget.enquiryId,
        'written': imagesWritten,
        'editedLocally': imagesEditedLocally,
        'newCount': newImagePaths.length,
        'totalCount': newImageCount,
      },
    );

    final isAdminSave = ref.read(isAdminProvider);
    final quoteFields = isAdminSave && w(EnquiryEditField.quote)
        ? _quoteFields(oldEnquiryData)
        : const <String, Object?>{};

    final Map<String, Object?> eventFields;
    if (multi) {
      eventFields = functionsWritten
          ? {for (final e in syncFields!.entries) e.key: e.value ?? FieldValue.delete()}
          : const {};
    } else {
      final anyEventWritten = write.any(enquiryEventFieldKeys.contains);
      final approvedNow = EnquiryStatus.isApproved(statusValue);
      final placeTouched =
          w(EnquiryEditField.location) || placeWritten || (statusDidChange && approvedNow);
      eventFields = {
        if (w(EnquiryEditField.location)) 'eventLocation': newEventLocation,
        if (placeTouched)
          ..._locationPlaceFields(
            oldEnquiryData,
            locationText: effectiveLocation,
            approved: approvedNow,
            place: (w(EnquiryEditField.location) || placeWritten)
                ? _locationPlace
                : EnquiryPlace.fromData(oldEnquiryData),
          ),
        if (w(EnquiryEditField.eventType)) ...{
          'eventType': eventTypeValue,
          'eventTypeValue': eventTypeValue,
          'eventTypeLabel': eventTypeLabel,
        },
        if (w(EnquiryEditField.eventDate))
          'eventDate': newEventDate == null ? null : Timestamp.fromDate(newEventDate),
        // One function with a time / notes keeps its array; otherwise a former
        // multi-function booking goes back to the single-event shape.
        if (anyEventWritten)
          if (syncFields != null)
            for (final key in clearFunctionFields.keys) key: syncFields[key]
          else if (_hadFunctionArray)
            for (final key in clearFunctionFields.keys) key: FieldValue.delete(),
      };
    }

    // Fields to write: only what the user changed (status / assignee / images only when
    // they changed them); cleared optional fields are deleted rather than left stale.
    // Money fields go to the admin-only financial summary, never the parent.
    final updates = <String, Object?>{
      if (w(EnquiryEditField.name)) 'customerName': newCustomerName,
      if (w(EnquiryEditField.phone)) 'customerPhone': newCustomerPhone,
      if (w(EnquiryEditField.email))
        if (newCustomerEmail.isNotEmpty)
          'customerEmail': newCustomerEmail.toLowerCase()
        else
          'customerEmail': FieldValue.delete(),
      if (w(EnquiryEditField.whatsapp)) 'whatsappNumber': _currentWhatsapp ?? FieldValue.delete(),
      ...eventFields,
      if (w(EnquiryEditField.notes))
        if (newDescription.isNotEmpty)
          ...enquiryNotesFields(newDescription)
        else ...{
          'notes': FieldValue.delete(),
          'description': FieldValue.delete(),
        },
      if (w(EnquiryEditField.guests))
        if (guestCountText.isEmpty)
          'guestCount': FieldValue.delete()
        else if (newGuestCount != null && newGuestCount >= 0)
          'guestCount': newGuestCount,
      if (w(EnquiryEditField.budget))
        if (newBudgetRange.isNotEmpty)
          'budgetRange': newBudgetRange
        else
          'budgetRange': FieldValue.delete(),
      if (w(EnquiryEditField.source)) ...{
        'source': sourceValue,
        'sourceValue': sourceValue,
        'sourceLabel': sourceLabel,
      },
      if (w(EnquiryEditField.priority)) ...{
        'priority': priorityValue,
        'priorityValue': priorityValue,
        'priorityLabel': priorityLabel,
      },
      // Keep statusUpdatedAt / statusUpdatedBy in sync when status changes via form
      if (statusDidChange) ...{
        'statusValue': statusValue,
        'statusLabel': statusLabel,
        'statusUpdatedAt': FieldValue.serverTimestamp(),
        'statusUpdatedBy': currentUser.uid,
        for (final field in EnquiryStageFields.fieldsToStamp(oldEnquiryData, statusValue))
          field: FieldValue.serverTimestamp(),
      },
      if (reopening)
        for (final field in EnquiryStageFields.lostOnlyFields) field: FieldValue.delete(),
      if (lostChoice != null) ...lostChoice.toFields(),
      if (isAdminSave) ...quoteFields,
      // Financial / assignee are admin-only; staff edit form never writes them.
      if (isAdminSave) ...amountFields,
      if (isAdminSave && assigneeWrite) 'assignedTo': _selectedAssignedTo,
      if (imagesWritten)
        if (imagesEditedLocally)
          ...imageLists
        else if (newImagePaths.isNotEmpty)
          kImagePathsField: FieldValue.arrayUnion(newImagePaths),
    };

    if (updates.isEmpty) {
      // e.g. the only change was images and the upload failed.
      _closeWithoutChanges();
      return;
    }

    updates['updatedBy'] = currentUser.uid;
    final searchChanged =
        w(EnquiryEditField.name) ||
        w(EnquiryEditField.phone) ||
        w(EnquiryEditField.email) ||
        w(EnquiryEditField.notes) ||
        w(EnquiryEditField.eventType) ||
        w(EnquiryEditField.functions);
    if (searchChanged) {
      final effectiveName = w(EnquiryEditField.name)
          ? newCustomerName
          : (oldEnquiryData['customerName'] as String? ?? '');
      final effectiveEmail = w(EnquiryEditField.email)
          ? newCustomerEmail
          : (oldEnquiryData['customerEmail'] as String? ?? '');
      final effectiveNotes = w(EnquiryEditField.notes)
          ? newDescription
          : (enquiryNotesFrom(oldEnquiryData) ?? '');
      final eventTypesChanged = w(EnquiryEditField.eventType) || w(EnquiryEditField.functions);
      updates.addAll(
        FirestoreService.searchIndexFieldsFor(
          customerName: effectiveName,
          customerPhone: w(EnquiryEditField.phone)
              ? newCustomerPhone
              : oldEnquiryData['customerPhone'] as String?,
          customerEmail: effectiveEmail.isNotEmpty ? effectiveEmail : null,
          description: effectiveNotes,
          notes: effectiveNotes,
          eventTypes: !eventTypesChanged
              ? _storedTypeLabels(oldEnquiryData)
              : functions != null
              ? functionTypeLabels(functions)
              : [eventTypeLabel],
        ),
      );
    }

    await firestoreService.updateEnquiryWithFinancials(widget.enquiryId!, updates);

    Log.d('EnquiryFormScreen enquiry updated successfully (${write.length} fields)');

    // Record audit trail for the fields that were written
    final auditService = ref.read(auditServiceProvider);
    final changes = filterEnquiryAuditChanges(
      buildEnquiryAuditChanges(
        oldEnquiryData: oldEnquiryData,
        statusValue: statusValue,
        assignedTo: assignedTo,
        priorityValue: priorityValue,
        paymentStatusValue: paymentStatusValue,
        newCustomerName: newCustomerName,
        newCustomerPhone: newCustomerPhone,
        newEventLocation: newEventLocation,
        oldTotalCost: oldTotalCost,
        newTotalCost: newTotalCost,
        oldAdvancePaid: oldAdvancePaid,
        newAdvancePaid: newAdvancePaid,
        newEventDate: newEventDate,
        eventTypeValue: eventTypeValue,
        newGuestCount: guestCountText.isEmpty ? null : newGuestCount,
        newBudgetRange: newBudgetRange,
        newCustomerEmail: newCustomerEmail.toLowerCase(),
        newNotes: newDescription,
        sourceValue: sourceValue,
        quoteFields: quoteFields,
        oldImageCount: serverImageCount,
        newImageCount: newImageCount,
      ),
      {
        ...write,
        // A multi-function save moves the derived top-level event fields.
        if (functionsWritten) ...[
          EnquiryEditField.eventType,
          EnquiryEditField.eventDate,
          EnquiryEditField.location,
        ],
      },
    );

    if (w(EnquiryEditField.eventDate) && !multi && newEventDate == null) {
      changes['eventDate'] = {
        'old_value': oldEnquiryData['eventDate'] ?? 'Not Set',
        'new_value': 'Not decided yet',
      };
    }
    if (w(EnquiryEditField.whatsapp)) {
      changes['whatsappNumber'] = {
        'old_value': server[EnquiryEditField.whatsapp] ?? 'Same as phone',
        'new_value': _currentWhatsapp ?? 'Same as phone',
      };
    }

    // Functions added / changed / removed: one readable "Functions" entry.
    if (w(EnquiryEditField.functions)) {
      final oldFunctions = functionsOf(oldEnquiryData);
      final newFunctions =
          functions ??
          [
            if (newEventDate != null)
              EventFunction(
                id: EventFunction.legacyId,
                eventType: eventTypeValue,
                eventTypeLabel: eventTypeLabel,
                date: newEventDate,
              ),
          ];
      if (oldFunctions.length > 1 || newFunctions.length > 1) {
        final oldSummary = functionsSummary(oldFunctions);
        final newSummary = functionsSummary(newFunctions);
        if (oldSummary != newSummary) {
          changes['functions'] = {
            'old_value': oldSummary.isEmpty ? 'Not Set' : oldSummary,
            'new_value': newSummary.isEmpty ? 'Not Set' : newSummary,
          };
        }
      }
    }

    if (lostChoice != null) {
      changes['lostReason'] = {
        'old_value': oldEnquiryData['lostReason'],
        'new_value': lostChoice.reason.value,
      };
    } else if (reopening && oldEnquiryData['lostReason'] != null) {
      changes['lostReason'] = {'old_value': oldEnquiryData['lostReason'], 'new_value': null};
    }

    // Record all changes at once
    if (changes.isNotEmpty) {
      await auditService.recordMultipleChanges(enquiryId: widget.enquiryId!, changes: changes);
    }

    // Delete removed images from Storage only after the enquiry save succeeds,
    // and only for admins (staff do not have Storage delete permissions).
    if (_pendingRemovedImages.isNotEmpty) {
      if (imagesWritten && ref.read(isAdminProvider)) {
        final storage = FirebaseStorage.instance;
        final deleted = <String>{};
        for (final image in List<String>.of(_pendingRemovedImages)) {
          if (!deleted.add(imageRefKey(image))) continue;
          try {
            await (isImageUrl(image) ? storage.refFromURL(image) : storage.ref(image)).delete();
          } catch (e) {
            Log.w('Could not delete image from storage', data: {'error': e.toString()});
          }
        }
      }
      _pendingRemovedImages.clear();
    }

    // Best-effort device-contact rename, only when name / phone / event date changed.
    final contactChanged =
        w(EnquiryEditField.name) ||
        w(EnquiryEditField.phone) ||
        w(EnquiryEditField.eventDate) ||
        functionsWritten;
    if (mounted && contactChanged) {
      final contactPhone = w(EnquiryEditField.phone)
          ? newCustomerPhone
          : ((oldEnquiryData['customerPhone'] as String?) ?? '');
      final lookupService = ref.read(customerLookupServiceProvider);
      await WhatsAppContacts.saveCustomerIfNeeded(
        context: context,
        customerName: w(EnquiryEditField.name)
            ? newCustomerName
            : tidyPersonName((oldEnquiryData['customerName'] as String?) ?? ''),
        customerPhone: contactPhone,
        whatsappPhone: _currentWhatsapp,
        resolveEventDate: () async {
          final others = await lookupService.lookupOrNull(
            contactPhone,
            excludeEnquiryId: widget.enquiryId,
          );
          return nextUpcomingContactDate(
            thisEnquiryDate: effectiveEventDate,
            otherEvents: others?.events ?? const [],
            now: DateTime.now(),
          );
        },
        updateExisting: true,
      );
    }

    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Enquiry updated successfully!')));
      Navigator.of(context).pop();
    }
  }

  /// Nothing to write: close the form without touching the document.
  void _closeWithoutChanges() {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No changes to save')));
    Navigator.of(context).pop();
  }

  Future<List<String>> _uploadImages(String enquiryId) {
    return const EnquiryImageUploader().upload(
      enquiryId,
      _selectedImages,
      onError: (xfile, e) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('Error uploading ${xfile.name}: $e')));
        }
      },
    );
  }

  void _removeExistingImage(int index) {
    if (index < 0 || index >= _existingImages.length) return;
    setState(() {
      final removed = _existingImages.removeAt(index);
      if (!_pendingRemovedImages.contains(removed)) {
        _pendingRemovedImages.add(removed);
      }
    });
  }
}
