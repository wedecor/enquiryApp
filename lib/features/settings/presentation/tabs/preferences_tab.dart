import 'package:flutter/material.dart';

import '../../../../core/theme/tokens.dart';
import '../../../../core/theme/widgets/appearance_setting.dart';
import '../widgets/settings_layout.dart';
import 'widgets/save_customers_to_contacts_setting.dart';

/// Appearance and device-contact preferences. Each control saves itself.
class PreferencesTab extends StatelessWidget {
  const PreferencesTab({super.key});

  @override
  Widget build(BuildContext context) {
    return const SettingsScrollBody(
      children: [
        Padding(
          padding: EdgeInsets.only(top: AppTokens.space4),
          child: AppearanceSetting(),
        ),
        SaveCustomersToContactsSetting(),
      ],
    );
  }
}
