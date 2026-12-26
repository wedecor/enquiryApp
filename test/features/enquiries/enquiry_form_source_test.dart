import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:we_decor_enquiries/core/providers/role_provider.dart';
import 'package:we_decor_enquiries/core/services/firestore_service.dart';
import 'package:we_decor_enquiries/features/enquiries/domain/enquiry_prefill.dart';
import 'package:we_decor_enquiries/features/enquiries/presentation/screens/enquiry_form_screen.dart';
import 'package:we_decor_enquiries/services/dropdown_lookup.dart';
import 'package:we_decor_enquiries/shared/models/user_model.dart';
import 'package:we_decor_enquiries/shared/widgets/status_dropdown.dart';

class MockFirestoreService extends Mock implements FirestoreService {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockFirestoreService mockFirestore;

  setUp(() {
    mockFirestore = MockFirestoreService();
    registerFallbackValue('');
  });

  Future<void> pumpForm(
    WidgetTester tester, {
    String mode = 'create',
    String? enquiryId,
    EnquiryPrefill? prefill,
  }) async {
    final lookup = DropdownLookup(mockFirestore);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          firestoreServiceProvider.overrideWithValue(mockFirestore),
          dropdownLookupProvider.overrideWith((ref) async => lookup),
          isAdminProvider.overrideWith((ref) => true),
          currentUserWithFirestoreProvider.overrideWith(
            (ref) => Stream.value(
              const UserModel(
                uid: 'admin1',
                name: 'Admin',
                email: 'admin@test.com',
                phone: '',
                role: UserRole.admin,
              ),
            ),
          ),
        ],
        child: MaterialApp(
          home: EnquiryFormScreen(enquiryId: enquiryId, mode: mode, prefill: prefill),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  StatusDropdown sourceDropdown(WidgetTester tester) {
    return tester
        .widgetList<StatusDropdown>(find.byType(StatusDropdown))
        .firstWhere((d) => d.collectionName == 'sources');
  }

  testWidgets('a new form has no source and will not save until one is picked', (tester) async {
    await pumpForm(tester);

    expect(sourceDropdown(tester).value, isNull);
    expect(find.text('Instagram'), findsNothing);

    await tester.ensureVisible(find.text('Create enquiry'));
    await tester.tap(find.text('Create enquiry'));
    await tester.pumpAndSettle();

    expect(find.text('Please select a lead source'), findsOneWidget);
  });

  testWidgets('prefill keeps its source', (tester) async {
    await pumpForm(
      tester,
      prefill: const EnquiryPrefill(customerName: 'Asha', source: 'facebook'),
    );

    expect(sourceDropdown(tester).value, 'facebook');
    expect(find.text('Facebook'), findsWidgets);
  });

  testWidgets('edit hydrates the stored source', (tester) async {
    when(() => mockFirestore.getEnquiryWithFinancials(any())).thenAnswer(
      (_) async => {
        'customerName': 'Jane Doe',
        'customerPhone': '9876543210',
        'statusValue': 'new',
        'eventTypeValue': 'wedding',
        'priorityValue': 'medium',
        'paymentStatusValue': 'pending',
        'sourceValue': 'whatsapp',
      },
    );

    await pumpForm(tester, mode: 'edit', enquiryId: 'enq123');

    expect(sourceDropdown(tester).value, 'whatsapp');
    expect(find.text('WhatsApp'), findsWidgets);
  });

  testWidgets('edit with no stored source is empty', (tester) async {
    when(() => mockFirestore.getEnquiryWithFinancials(any())).thenAnswer(
      (_) async => {
        'customerName': 'Jane Doe',
        'customerPhone': '9876543210',
        'statusValue': 'new',
        'eventTypeValue': 'wedding',
        'priorityValue': 'medium',
        'paymentStatusValue': 'pending',
      },
    );

    await pumpForm(tester, mode: 'edit', enquiryId: 'enq123');

    expect(sourceDropdown(tester).value, isNull);
    expect(find.text('Instagram'), findsNothing);

    await tester.ensureVisible(find.text('Update enquiry'));
    await tester.tap(find.text('Update enquiry'));
    await tester.pumpAndSettle();

    expect(find.text('Please select a lead source'), findsOneWidget);
  });
}
