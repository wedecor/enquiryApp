import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:we_decor_enquiries/features/settings/domain/user_settings.dart';
import 'package:we_decor_enquiries/features/settings/presentation/tabs/preferences_tab.dart';

void main() {
  testWidgets('Preferences shows appearance and contacts, no language / timezone', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: Scaffold(body: PreferencesTab())),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Customer contacts'), findsOneWidget);
    expect(find.text('Language'), findsNothing);
    expect(find.text('Timezone'), findsNothing);
    expect(find.text('Email Notifications'), findsNothing);
    expect(find.text('Push Notifications'), findsNothing);
    expect(find.text('Save Changes'), findsNothing);
  });

  test('UserSettings ignores stored legacy fields and no longer writes them', () {
    final settings = UserSettings.fromJson({
      'theme': 'dark',
      'language': 'en',
      'timezone': 'UTC',
      'notifications': {'pushEnabled': false, 'emailEnabled': true},
    });
    expect(settings.theme, 'dark');
    final json = settings.toJson();
    expect(json.containsKey('language'), isFalse);
    expect(json.containsKey('timezone'), isFalse);
    expect(json.containsKey('notifications'), isFalse);
  });
}
