import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/admin/users/data/users_repository.dart';
import 'package:we_decor_enquiries/features/admin/users/domain/user_model.dart';
import 'package:we_decor_enquiries/features/admin/users/presentation/users_providers.dart';
import 'package:we_decor_enquiries/features/admin/users/presentation/widgets/deactivate_user_dialog.dart';

final _now = DateTime(2026, 12, 1);

UserModel _user(String uid, String name, {bool active = true}) => UserModel(
  uid: uid,
  name: name,
  email: '$uid@example.com',
  role: 'staff',
  isActive: active,
  createdAt: _now,
  updatedAt: _now,
);

class _FakeUsersRepository extends UsersRepository {
  _FakeUsersRepository({this.openCount = 0}) : super(FakeFirebaseFirestore());

  final int openCount;
  final List<Map<String, dynamic>> calls = [];

  @override
  Future<int> countOpenEnquiriesAssignedTo(String uid) async => openCount;

  @override
  Future<void> adminUpdateUser(String uid, Map<String, dynamic> changes) async {
    calls.add({...changes, 'uid': uid});
  }
}

void main() {
  group('UsersRepository', () {
    test('countOpenEnquiriesAssignedTo counts only open statuses of that user', () async {
      final db = FakeFirebaseFirestore();
      final rows = <Map<String, dynamic>>[
        {'assignedTo': 'u1', 'statusValue': 'new'},
        {'assignedTo': 'u1', 'statusValue': 'in_talks'},
        {'assignedTo': 'u1', 'statusValue': 'approved'},
        {'assignedTo': 'u1', 'statusValue': 'completed'},
        {'assignedTo': 'u1', 'statusValue': 'closed_lost'},
        {'assignedTo': 'u2', 'statusValue': 'new'},
      ];
      for (final row in rows) {
        await db.collection('enquiries').add(row);
      }
      expect(await UsersRepository(db).countOpenEnquiriesAssignedTo('u1'), 3);
    });

    test('toggleActive sends reassignTo only when deactivating with a choice', () async {
      final repo = _FakeUsersRepository();
      await repo.toggleActive('u1', false);
      await repo.toggleActive('u1', false, reassign: const DeactivationReassign('u2'));
      await repo.toggleActive('u1', false, reassign: const DeactivationReassign(null));
      await repo.toggleActive('u1', true, reassign: const DeactivationReassign('u2'));
      expect(repo.calls, [
        {'isActive': false, 'uid': 'u1'},
        {'isActive': false, 'reassignTo': 'u2', 'uid': 'u1'},
        {'isActive': false, 'reassignTo': null, 'uid': 'u1'},
        {'isActive': true, 'uid': 'u1'},
      ]);
    });
  });

  group('confirmDeactivateUser', () {
    final target = _user('u1', 'Asha');
    final team = [target, _user('u2', 'Bilal'), _user('u3', 'Chitra', active: false)];

    Future<Future<DeactivateDecision?> Function()> start(
      WidgetTester tester, {
      required int openCount,
      bool confirmWhenNoneOpen = true,
    }) async {
      Future<DeactivateDecision?>? result;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            usersRepositoryProvider.overrideWithValue(_FakeUsersRepository(openCount: openCount)),
            usersStreamProvider.overrideWith((ref) => Stream.value(team)),
          ],
          child: MaterialApp(
            home: Consumer(
              builder: (context, ref, _) {
                ref.watch(usersStreamProvider);
                return Scaffold(
                  body: TextButton(
                    onPressed: () => result = confirmDeactivateUser(
                      context,
                      ref,
                      target,
                      confirmWhenNoneOpen: confirmWhenNoneOpen,
                    ),
                    child: const Text('go'),
                  ),
                );
              },
            ),
          ),
        ),
      );
      return () => result!;
    }

    testWidgets('open enquiries: pick an active user to take them over', (tester) async {
      final result = await start(tester, openCount: 3);
      await tester.pumpAndSettle();
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();

      expect(find.text('Reassign 3 open enquiries to…'), findsOneWidget);
      final deactivate = find.widgetWithText(FilledButton, 'Deactivate');
      expect(tester.widget<FilledButton>(deactivate).onPressed, isNull);

      await tester.tap(find.byKey(const ValueKey('reassign-to-picker')));
      await tester.pumpAndSettle();
      expect(find.text('Asha'), findsNothing, reason: 'the deactivated user is not a candidate');
      expect(find.text('Chitra'), findsNothing, reason: 'inactive users are not candidates');
      await tester.tap(find.text('Bilal').last);
      await tester.pumpAndSettle();
      await tester.tap(deactivate);
      await tester.pumpAndSettle();

      final decision = await result();
      expect(decision!.reassign!.to, 'u2');
      expect(decision.openCount, 3);
      expect(deactivatedMessage(decision), 'User deactivated. 3 open enquiries moved to Bilal');
    });

    testWidgets('open enquiries: leave unassigned', (tester) async {
      final result = await start(tester, openCount: 1);
      await tester.pumpAndSettle();
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();

      expect(find.text('Reassign 1 open enquiry to…'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('reassign-to-picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Leave unassigned').last);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Deactivate'));
      await tester.pumpAndSettle();

      final decision = await result();
      expect(decision!.reassign, isNotNull);
      expect(decision.reassign!.to, isNull);
      expect(deactivatedMessage(decision), 'User deactivated. 1 open enquiry left unassigned');
    });

    testWidgets('cancel returns null', (tester) async {
      final result = await start(tester, openCount: 2);
      await tester.pumpAndSettle();
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await result(), isNull);
    });

    testWidgets('no open enquiries: plain confirm, no reassignment', (tester) async {
      final result = await start(tester, openCount: 0);
      await tester.pumpAndSettle();
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('reassign-to-picker')), findsNothing);
      await tester.tap(find.widgetWithText(FilledButton, 'Deactivate'));
      await tester.pumpAndSettle();
      final decision = await result();
      expect(decision, isNotNull);
      expect(decision!.reassign, isNull);
      expect(deactivatedMessage(decision), 'User deactivated successfully');
    });

    testWidgets('no open enquiries from the edit form: no extra dialog', (tester) async {
      final result = await start(tester, openCount: 0, confirmWhenNoneOpen: false);
      await tester.pumpAndSettle();
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      final decision = await result();
      expect(decision!.reassign, isNull);
    });
  });
}
