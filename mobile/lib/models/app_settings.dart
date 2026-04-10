import 'package:flutter/foundation.dart';

enum InstrumentType {
  guitar,
  ukulele;

  String get label => switch (this) {
        InstrumentType.guitar => 'Guitar',
        InstrumentType.ukulele => 'Ukulele',
      };

  int get stringCount => switch (this) {
        InstrumentType.guitar => 6,
        InstrumentType.ukulele => 4,
      };

  static InstrumentType fromName(String? value) {
    return value?.toLowerCase() == 'ukulele'
        ? InstrumentType.ukulele
        : InstrumentType.guitar;
  }
}

enum SortOrder {
  recent,
  title,
  key,
  bpm;

  String get label => switch (this) {
        SortOrder.recent => 'Recent',
        SortOrder.title => 'Title',
        SortOrder.key => 'Key',
        SortOrder.bpm => 'BPM',
      };

  static SortOrder fromName(String? value) {
    for (final order in SortOrder.values) {
      if (order.name == value?.toLowerCase()) return order;
    }
    return SortOrder.recent;
  }
}

@immutable
class AppSettings {
  const AppSettings({
    this.isDarkMode = true,
    this.customFolderPath,
    this.laptopBaseUrl,
    this.instrument = InstrumentType.guitar,
    this.leftHanded = false,
    this.simplifiedChords = false,
    this.preRollEnabled = true,
    this.defaultLatencyMs = 0,
    this.showNativeScript = false,
  });

  static const AppSettings defaults = AppSettings();

  final bool isDarkMode;
  final String? customFolderPath;
  final String? laptopBaseUrl;
  final InstrumentType instrument;
  final bool leftHanded;
  final bool simplifiedChords;
  final bool preRollEnabled;
  final int defaultLatencyMs;
  final bool showNativeScript;

  AppSettings copyWith({
    bool? isDarkMode,
    String? customFolderPath,
    bool clearCustomFolderPath = false,
    String? laptopBaseUrl,
    bool clearLaptopBaseUrl = false,
    InstrumentType? instrument,
    bool? leftHanded,
    bool? simplifiedChords,
    bool? preRollEnabled,
    int? defaultLatencyMs,
    bool? showNativeScript,
  }) {
    return AppSettings(
      isDarkMode: isDarkMode ?? this.isDarkMode,
      customFolderPath: clearCustomFolderPath
          ? null
          : (customFolderPath ?? this.customFolderPath),
      laptopBaseUrl:
          clearLaptopBaseUrl ? null : (laptopBaseUrl ?? this.laptopBaseUrl),
      instrument: instrument ?? this.instrument,
      leftHanded: leftHanded ?? this.leftHanded,
      simplifiedChords: simplifiedChords ?? this.simplifiedChords,
      preRollEnabled: preRollEnabled ?? this.preRollEnabled,
      defaultLatencyMs: defaultLatencyMs ?? this.defaultLatencyMs,
      showNativeScript: showNativeScript ?? this.showNativeScript,
    );
  }

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final rawFolder = json['custom_folder_path'] ?? json['customFolderPath'];
    final rawLaptop = json['laptop_base_url'] ?? json['laptopBaseUrl'];
    final rawLatency = json['default_latency_ms'] ?? json['defaultLatencyMs'];

    return AppSettings(
      isDarkMode: json['is_dark_mode'] != false && json['isDarkMode'] != false,
      customFolderPath: rawFolder is String && rawFolder.trim().isNotEmpty
          ? rawFolder.trim()
          : null,
      laptopBaseUrl: rawLaptop is String && rawLaptop.trim().isNotEmpty
          ? rawLaptop.trim()
          : null,
      instrument: InstrumentType.fromName(json['instrument']?.toString()),
      leftHanded: json['left_handed'] == true || json['leftHanded'] == true,
      simplifiedChords:
          json['simplified_chords'] == true || json['simplifiedChords'] == true,
      preRollEnabled:
          json['pre_roll_enabled'] != false && json['preRollEnabled'] != false,
      defaultLatencyMs: rawLatency is num ? rawLatency.round() : 0,
      showNativeScript: json['show_native_script'] == true ||
          json['showNativeScript'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'is_dark_mode': isDarkMode,
        if (customFolderPath != null) 'custom_folder_path': customFolderPath,
        if (laptopBaseUrl != null) 'laptop_base_url': laptopBaseUrl,
        'instrument': instrument.name,
        'left_handed': leftHanded,
        'simplified_chords': simplifiedChords,
        'pre_roll_enabled': preRollEnabled,
        'default_latency_ms': defaultLatencyMs,
        'show_native_script': showNativeScript,
      };
}
