// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'user_settings.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

_$UserSettingsImpl _$$UserSettingsImplFromJson(Map<String, dynamic> json) => _$UserSettingsImpl(
  theme: json['theme'] as String? ?? 'system',
  dashboard: json['dashboard'] == null
      ? const DashboardSettings()
      : DashboardSettings.fromJson(json['dashboard'] as Map<String, dynamic>),
  updatedAt: json['updatedAt'] == null ? null : DateTime.parse(json['updatedAt'] as String),
);

Map<String, dynamic> _$$UserSettingsImplToJson(_$UserSettingsImpl instance) => <String, dynamic>{
  'theme': instance.theme,
  'dashboard': instance.dashboard,
  'updatedAt': instance.updatedAt?.toIso8601String(),
};

_$DashboardSettingsImpl _$$DashboardSettingsImplFromJson(Map<String, dynamic> json) =>
    _$DashboardSettingsImpl(
      dateRange: json['dateRange'] as String? ?? '30d',
      statusTabs:
          (json['statusTabs'] as List<dynamic>?)?.map((e) => e as String).toList() ??
          const ['new', 'in_talks', 'approved'],
      columns:
          (json['columns'] as List<dynamic>?)
              ?.map((e) => ColumnSettings.fromJson(e as Map<String, dynamic>))
              .toList() ??
          const [
            ColumnSettings(id: 'customer', visible: true, order: 0),
            ColumnSettings(id: 'eventType', visible: true, order: 1),
            ColumnSettings(id: 'status', visible: true, order: 2),
            ColumnSettings(id: 'priority', visible: true, order: 3),
            ColumnSettings(id: 'createdAt', visible: true, order: 4),
          ],
    );

Map<String, dynamic> _$$DashboardSettingsImplToJson(_$DashboardSettingsImpl instance) =>
    <String, dynamic>{
      'dateRange': instance.dateRange,
      'statusTabs': instance.statusTabs,
      'columns': instance.columns,
    };

_$ColumnSettingsImpl _$$ColumnSettingsImplFromJson(Map<String, dynamic> json) =>
    _$ColumnSettingsImpl(
      id: json['id'] as String,
      visible: json['visible'] as bool? ?? true,
      order: (json['order'] as num?)?.toInt() ?? 0,
    );

Map<String, dynamic> _$$ColumnSettingsImplToJson(_$ColumnSettingsImpl instance) =>
    <String, dynamic>{'id': instance.id, 'visible': instance.visible, 'order': instance.order};
