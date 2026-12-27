import 'package:flutter/foundation.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import 'package:fladder/providers/arguments_provider.dart';
import 'package:fladder/providers/shared_provider.dart';

class AirtroveSettings {
  const AirtroveSettings({
    this.webUrl = '',
    this.apiKey = '',
    this.remoteKeyboardEnabled = false,
    this.remoteKeyboardPort = 18921,
  });

  final String webUrl;
  final String apiKey;
  final bool remoteKeyboardEnabled;
  final int remoteKeyboardPort;

  bool get hasLanCacheApi => webUrl.trim().isNotEmpty && apiKey.trim().isNotEmpty;

  AirtroveSettings copyWith({
    String? webUrl,
    String? apiKey,
    bool? remoteKeyboardEnabled,
    int? remoteKeyboardPort,
  }) {
    return AirtroveSettings(
      webUrl: webUrl ?? this.webUrl,
      apiKey: apiKey ?? this.apiKey,
      remoteKeyboardEnabled: remoteKeyboardEnabled ?? this.remoteKeyboardEnabled,
      remoteKeyboardPort: remoteKeyboardPort ?? this.remoteKeyboardPort,
    );
  }
}

class AirtroveSettingsNotifier extends StateNotifier<AirtroveSettings> {
  AirtroveSettingsNotifier(this._ref) : super(_load(_ref));

  final Ref _ref;

  static const _keyWebUrl = 'airtrove_web_url';
  static const _keyApiKey = 'airtrove_api_key';
  static const _keyRemoteKbEnabled = 'airtrove_remote_kb_enabled';
  static const _keyRemoteKbPort = 'airtrove_remote_kb_port';

  static AirtroveSettings _load(Ref ref) {
    final prefs = ref.read(sharedPreferencesProvider);
    final isTv = !kIsWeb && ref.read(argumentsStateProvider).leanBackMode;
    final port = prefs.getInt(_keyRemoteKbPort) ?? 18921;
    return AirtroveSettings(
      webUrl: prefs.getString(_keyWebUrl) ?? '',
      apiKey: prefs.getString(_keyApiKey) ?? '',
      remoteKeyboardEnabled: prefs.getBool(_keyRemoteKbEnabled) ?? isTv,
      remoteKeyboardPort: (port >= 1024 && port <= 65535) ? port : 18921,
    );
  }

  Future<void> setWebUrl(String value) async {
    final trimmed = value.trim().replaceAll(RegExp(r'/+$'), '');
    state = state.copyWith(webUrl: trimmed);
    await _ref.read(sharedPreferencesProvider).setString(_keyWebUrl, trimmed);
  }

  Future<void> setApiKey(String value) async {
    final trimmed = value.trim();
    state = state.copyWith(apiKey: trimmed);
    await _ref.read(sharedPreferencesProvider).setString(_keyApiKey, trimmed);
  }

  Future<void> setRemoteKeyboardEnabled(bool enabled) async {
    state = state.copyWith(remoteKeyboardEnabled: enabled);
    await _ref.read(sharedPreferencesProvider).setBool(_keyRemoteKbEnabled, enabled);
  }

  Future<void> setRemoteKeyboardPort(int port) async {
    final clamped = (port >= 1024 && port <= 65535) ? port : 18921;
    state = state.copyWith(remoteKeyboardPort: clamped);
    await _ref.read(sharedPreferencesProvider).setInt(_keyRemoteKbPort, clamped);
  }
}

final airtroveSettingsProvider = StateNotifierProvider<AirtroveSettingsNotifier, AirtroveSettings>((ref) {
  return AirtroveSettingsNotifier(ref);
});
