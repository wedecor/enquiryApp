import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:we_decor_enquiries/core/providers/role_provider.dart';
import 'package:we_decor_enquiries/core/services/firestore_service.dart';
import 'package:we_decor_enquiries/core/theme/app_theme.dart';
import 'package:we_decor_enquiries/features/dashboard/presentation/dashboard_providers.dart';
import 'package:we_decor_enquiries/features/dashboard/presentation/widgets/dashboard_enquiries_tab.dart';
import 'package:we_decor_enquiries/features/enquiries/data/checklist_repository.dart';
import 'package:we_decor_enquiries/features/enquiries/data/enquiry_search_service.dart';
import 'package:we_decor_enquiries/features/enquiries/domain/enquiry.dart';
import 'package:we_decor_enquiries/features/enquiries/presentation/screens/enquiry_form_screen.dart';
import 'package:we_decor_enquiries/features/enquiries/presentation/widgets/checklist_section.dart';
import 'package:we_decor_enquiries/features/enquiries/presentation/widgets/enquiry_display_labels.dart';
import 'package:we_decor_enquiries/features/enquiries/presentation/widgets/enquiry_list_item.dart';
import 'package:we_decor_enquiries/features/enquiries/presentation/widgets/event_day_section.dart';
import 'package:we_decor_enquiries/features/enquiries/presentation/widgets/list/older_search_results.dart';
import 'package:we_decor_enquiries/services/dropdown_lookup.dart';
import 'package:we_decor_enquiries/shared/models/user_model.dart';

class MockFirestoreService extends Mock implements FirestoreService {}

QuerySnapshot<Map<String, dynamic>> _emptyStatusQuerySnapshot() => _FakeQuerySnapshot([]);

class _FakeQuerySnapshot implements QuerySnapshot<Map<String, dynamic>> {
  _FakeQuerySnapshot(this._docs);
  final List<QueryDocumentSnapshot<Map<String, dynamic>>> _docs;

  @override
  List<QueryDocumentSnapshot<Map<String, dynamic>>> get docs => _docs;

  @override
  List<DocumentChange<Map<String, dynamic>>> get docChanges => [];

  @override
  SnapshotMetadata get metadata => throw UnimplementedError();

  @override
  int get size => _docs.length;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const phone = Size(360, 740);
  final variants = <({bool dark, double scale})>[
    (dark: false, scale: 1),
    (dark: false, scale: 1.3),
    (dark: true, scale: 1),
    (dark: true, scale: 1.3),
  ];

  late MockFirestoreService firestore;
  late FakeFirebaseFirestore fakeDb;

  setUp(() {
    firestore = MockFirestoreService();
    fakeDb = FakeFirebaseFirestore();
    when(() => firestore.firestore).thenReturn(fakeDb);
    when(
      () => firestore.watchActiveStatusDropdownItems(),
    ).thenAnswer((_) => Stream.value(_emptyStatusQuerySnapshot()));
    when(() => firestore.fetchDropdownValueLabelMap(any())).thenAnswer((_) async => {});
    when(
      () => firestore.fetchActiveDropdownItems(any()),
    ).thenAnswer((_) async => _emptyStatusQuerySnapshot());
    when(() => firestore.fetchActiveDropdownOptions(any())).thenAnswer((_) async => []);
    registerFallbackValue('');
  });

  Future<void> setPhone(WidgetTester tester) async {
    tester.view.physicalSize = phone;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Widget app({
    required Widget home,
    required bool dark,
    required double scale,
    required List<Override> overrides,
  }) {
    return ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale), disableAnimations: true),
          child: child!,
        ),
        home: home,
      ),
    );
  }

  List<Override> roleOverrides({required bool admin}) => [
    firestoreServiceProvider.overrideWithValue(firestore),
    dropdownLookupProvider.overrideWith((ref) async => DropdownLookup(firestore)),
    isAdminProvider.overrideWith((ref) => admin),
    roleProvider.overrideWith((ref) => Stream.value(admin ? UserRole.admin : UserRole.staff)),
    currentUserWithFirestoreProvider.overrideWith(
      (ref) => Stream.value(
        UserModel(
          uid: admin ? 'admin1' : 'staff1',
          name: admin ? 'Admin' : 'Staff',
          email: 'user@test.com',
          phone: '',
          role: admin ? UserRole.admin : UserRole.staff,
        ),
      ),
    ),
  ];

  DashboardEnquiryTabActions tabActions() => DashboardEnquiryTabActions(
    onView: (_) {},
    onCall: (phone, name, id) async {},
    onWhatsApp: (phone, name, id) async {},
    onReminderWhatsApp: (phone, name, id, type, created, date) async {},
    onShare: (Enquiry enquiry) async {},
    onAddNote: (Enquiry enquiry) async {},
    onReviewRequest: (phone, name, id, {eventTypeLabel, phoneNormalized = ''}) async {},
  );

  Map<String, dynamic> enquiry({
    required String name,
    required String status,
    required String assignedTo,
    DateTime? eventDate,
    String location = 'Whitefield',
  }) => {
    'customerName': name,
    'customerPhone': '9000000001',
    'statusValue': status,
    'assignedTo': assignedTo,
    'eventType': 'wedding',
    'eventTypeLabel': 'Wedding',
    'eventDate': eventDate ?? DateTime(2027, 2, 14),
    'eventLocation': location,
    'createdAt': DateTime(2027, 1, 1),
  };

  Future<void> expectLongPressSheet(WidgetTester tester) async {
    expect(find.text('Call'), findsOneWidget);
    expect(find.text('WhatsApp'), findsOneWidget);
    expect(find.text('Other status'), findsOneWidget);
    await tester.ensureVisible(find.text('Other status'));
    await tester.tap(find.text('Other status'));
    await tester.pumpAndSettle();
    expect(find.text('Other status'), findsNothing);
    expect(tester.takeException(), isNull);
  }

  Future<void> openDashboardLongPress(
    WidgetTester tester, {
    required bool admin,
    required bool dark,
    required double scale,
  }) async {
    await setPhone(tester);
    final uid = admin ? 'admin1' : 'staff1';
    await fakeDb
        .collection('enquiries')
        .doc('e1')
        .set(enquiry(name: 'Priya Sharma', status: 'new', assignedTo: uid));
    final docs = (await fakeDb.collection('enquiries').get()).docs;

    await tester.pumpWidget(
      app(
        dark: dark,
        scale: scale,
        overrides: [
          ...roleOverrides(admin: admin),
          roleScopedEnquiriesProvider.overrideWith((ref, key) => Stream.value(docs)),
          serverEnquirySearchProvider.overrideWith((ref, query) async => const []),
        ],
        home: Scaffold(
          body: DashboardEnquiriesTab(
            status: 'new',
            isAdmin: admin,
            userId: uid,
            searchQuery: '',
            onClearSearch: () {},
            actions: tabActions(),
            errorBuilder: (_, error) => Text('$error'),
            headerSlivers: const [],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Priya Sharma'));
    await tester.pumpAndSettle();
    await expectLongPressSheet(tester);
  }

  Future<void> openEnquiriesLongPress(
    WidgetTester tester, {
    required bool admin,
    required bool dark,
    required double scale,
  }) async {
    await setPhone(tester);
    final uid = admin ? 'admin1' : 'staff1';
    await tester.pumpWidget(
      app(
        dark: dark,
        scale: scale,
        overrides: roleOverrides(admin: admin),
        home: Scaffold(
          body: EnquiryListItem(
            enquiryId: 'e1',
            data: enquiry(name: 'Priya Sharma', status: 'new', assignedTo: uid),
            dropdownLookup: null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Priya Sharma'));
    await tester.pumpAndSettle();
    await expectLongPressSheet(tester);
  }

  for (final variant in variants) {
    for (final admin in [true, false]) {
      final role = admin ? 'admin' : 'staff';
      testWidgets(
        'dashboard long-press sheet fits ${variant.dark ? 'dark' : 'light'} ${variant.scale}x $role',
        (tester) async {
          await openDashboardLongPress(
            tester,
            admin: admin,
            dark: variant.dark,
            scale: variant.scale,
          );
        },
      );

      testWidgets(
        'enquiries long-press sheet fits ${variant.dark ? 'dark' : 'light'} ${variant.scale}x $role',
        (tester) async {
          await openEnquiriesLongPress(
            tester,
            admin: admin,
            dark: variant.dark,
            scale: variant.scale,
          );
        },
      );
    }

    testWidgets(
      'new enquiry form fits ${variant.dark ? 'dark' : 'light'} ${variant.scale}x admin',
      (tester) async {
        await setPhone(tester);
        await tester.pumpWidget(
          app(
            dark: variant.dark,
            scale: variant.scale,
            overrides: roleOverrides(admin: true),
            home: const EnquiryFormScreen(),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Status'), findsWidgets);
        expect(find.text('Date not decided yet'), findsOneWidget);
        expect(find.text('Call back on (optional)'), findsOneWidget);
        expect(find.text('WhatsApp number (only if different)'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('newEnquiryStatus')),
          240,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('newEnquiryStatus')));
        await tester.pumpAndSettle();
        expect(find.text('In Talks'), findsWidgets);
        expect(find.text('Approved'), findsWidgets);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'new enquiry form fits ${variant.dark ? 'dark' : 'light'} ${variant.scale}x staff',
      (tester) async {
        await setPhone(tester);
        await tester.pumpWidget(
          app(
            dark: variant.dark,
            scale: variant.scale,
            overrides: roleOverrides(admin: false),
            home: const EnquiryFormScreen(),
          ),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('newEnquiryStatus')),
          240,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('newEnquiryStatus')));
        await tester.pumpAndSettle();
        expect(find.text('In Talks'), findsWidgets);
        expect(find.text('Approved'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'event-day two functions keep drafts ${variant.dark ? 'dark' : 'light'} ${variant.scale}x',
      (tester) async {
        await setPhone(tester);
        final data = {
          'customerName': 'Priya Sharma',
          'statusValue': 'approved',
          'eventType': 'wedding',
          'eventTypeLabel': 'Wedding',
          'eventDate': DateTime(2027, 2, 15),
          'eventLocation': 'Whitefield',
          'functions': [
            {
              'id': 'haldi',
              'eventType': 'haldi',
              'eventTypeLabel': 'Haldi',
              'date': DateTime(2027, 2, 14),
              'location': 'JP Nagar',
            },
            {
              'id': 'wedding',
              'eventType': 'wedding',
              'eventTypeLabel': 'Wedding',
              'date': DateTime(2027, 2, 15),
              'location': 'Whitefield',
            },
          ],
        };
        await tester.pumpWidget(
          app(
            dark: variant.dark,
            scale: variant.scale,
            overrides: [
              ...roleOverrides(admin: true),
              checklistItemsProvider.overrideWith((ref, id) => Stream.value(const [])),
            ],
            home: Scaffold(
              body: SingleChildScrollView(
                child: EventDaySection(
                  enquiryId: 'e1',
                  enquiryData: data,
                  labels: EnquiryDisplayLabels.from(data, null),
                  userRole: UserRole.admin,
                  canEdit: true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Function'), findsOneWidget);

        final venue = find.widgetWithText(TextField, 'Venue contact name');
        await tester.ensureVisible(venue);
        await tester.enterText(venue, 'Haldi contact');
        await tester.tap(find.byType(DropdownButtonFormField<String>));
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('Wedding').last);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Venue contact name'),
          'Wedding contact',
        );
        await tester.tap(find.byType(DropdownButtonFormField<String>));
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('Haldi').last);
        await tester.pumpAndSettle();
        expect(find.text('Haldi contact'), findsOneWidget);

        await tester.tap(find.byTooltip('Share to crew'));
        await tester.pumpAndSettle();
        expect(find.text('Share to crew'), findsOneWidget);
        expect(find.textContaining('Haldi'), findsWidgets);
        expect(find.textContaining('JP Nagar'), findsWidgets);
        expect(find.textContaining('14 Feb 2027'), findsWidgets);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'dashboard search finds a name from another tab ${variant.dark ? 'dark' : 'light'} ${variant.scale}x',
      (tester) async {
        await setPhone(tester);
        await fakeDb
            .collection('enquiries')
            .doc('approved-1')
            .set(
              enquiry(
                name: 'Meera Sharma',
                status: 'approved',
                assignedTo: 'staff1',
                eventDate: DateTime(2027, 3, 1),
                location: 'Indiranagar',
              ),
            );
        final docs = (await fakeDb.collection('enquiries').get()).docs;

        await tester.pumpWidget(
          app(
            dark: variant.dark,
            scale: variant.scale,
            overrides: [
              ...roleOverrides(admin: false),
              roleScopedEnquiriesProvider.overrideWith((ref, key) => Stream.value(docs)),
              serverEnquirySearchProvider.overrideWith((ref, query) async => const []),
            ],
            home: Scaffold(
              body: DashboardEnquiriesTab(
                status: 'new',
                isAdmin: false,
                userId: 'staff1',
                searchQuery: 'Sharma',
                onClearSearch: () {},
                actions: tabActions(),
                errorBuilder: (_, error) => Text('$error'),
                headerSlivers: const [],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('IN OTHER TABS'), findsOneWidget);
        expect(find.text('Meera Sharma'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'empty item list shows Add item and Use template ${variant.dark ? 'dark' : 'light'} ${variant.scale}x',
      (tester) async {
        await setPhone(tester);
        await tester.pumpWidget(
          app(
            dark: variant.dark,
            scale: variant.scale,
            overrides: [
              ...roleOverrides(admin: true),
              checklistItemsProvider.overrideWith((ref, id) => Stream.value(const [])),
            ],
            home: const Scaffold(
              body: ChecklistSection(
                enquiryId: 'e1',
                enquiryData: {'statusValue': 'approved', 'eventTypeValue': 'wedding'},
                userRole: UserRole.admin,
                canEdit: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Add item'), findsOneWidget);
        expect(find.text('Use template'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('older search results render a second-name hit', (tester) async {
    await setPhone(tester);
    await tester.pumpWidget(
      app(
        dark: false,
        scale: 1,
        overrides: [
          ...roleOverrides(admin: true),
          serverEnquirySearchProvider.overrideWith(
            (ref, query) async => [
              const EnquirySearchHit(
                id: 'old-1',
                data: {
                  'customerName': 'Kiran Rao',
                  'statusValue': 'completed',
                  'eventType': 'wedding',
                  'eventDate': null,
                },
              ),
            ],
          ),
        ],
        home: const Scaffold(
          body: OlderSearchResults(
            query: 'Rao',
            shownIds: {},
            dropdownLookup: null,
            title: 'Other results',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Kiran Rao'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
