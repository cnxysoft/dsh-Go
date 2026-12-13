import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../performance/performance_state.dart';
import '../secrets/secure_storage.dart';
import 'host_mounts.dart';
import 'provider_keys.dart';
import 'read_list_epoch.dart';

/// User settings: the DeepSeek API key (and custom-provider keys, see
/// [ProviderKeyVault]) live in the Android Keystore-backed secure storage;
/// plain preferences go to SharedPreferences.
class AppSettings {
  const AppSettings({
    this.apiKey = '',
    this.apiKeyLost = false,
    this.apiKeyFromEngine = false,
    this.themeMode = ThemeMode.system,
    this.autoStartLocal = true,
    this.autoStartLocalExplicit = true,
    this.autoApproveCommands = false,
    this.automaticDiagnostics = false,
    this.phoneStorage = false,
    this.webPhoneLayout = true,
    this.chatSuggestions = true,
    this.hardwareEnterSends = false,
    this.chatTextScale = 1.0,
    this.foldCompletedTurns = true,
    this.toolSummaryPreferIntent = true,
    this.visualReplies = true,
    this.managedAgentsMd = true,
    this.hostMounts = const [],
    this.customProviderIds = const {},
    this.companionLightModel = 'deepseek-flash',
    this.loaded = false,
  });

  final String apiKey;

  /// A key was saved before, but the keystore no longer returns it (or reading
  /// failed). The key screens say so instead of looking untouched.
  final bool apiKeyLost;

  /// Restoring the phone copy is not a request to update the engine's copy.
  final bool apiKeyFromEngine;
  final ThemeMode themeMode;

  /// Start the local DSH automatically when the app opens.
  final bool autoStartLocal;

  /// A stored user choice. Policy defaults never create this preference.
  final bool autoStartLocalExplicit;

  /// New local sessions use DSH's `danger-full-access` preset (commands run without asking).
  /// Off by default: there is no sandbox on Android, so each command escalation asks first.
  final bool autoApproveCommands;

  /// Explicit opt-in to sending content-free local failure facts to the model.
  final bool automaticDiagnostics;

  /// Mount the phone's shared storage at /sdcard in the Linux environment.
  final bool phoneStorage;

  /// Fit the embedded DSH Web to a phone (`assets/web/`). Off shows the
  /// official layout untouched, e.g. to check a plugin that restyles it.
  final bool webPhoneLayout;

  /// Show the fixed suggestion cards on the native chat's start page.
  final bool chatSuggestions;

  /// Hardware Enter sends; Shift+Enter and the software keyboard still insert newlines.
  final bool hardwareEnterSends;

  /// Applied after system scaling to chat content only, not the header or composer.
  final double chatTextScale;

  /// A normally finished turn folds its thinking, tool calls and interim
  /// messages into one summary line above the answer (DSH Web's default).
  final bool foldCompletedTurns;

  /// Show the AI's written call intent (`description`) instead of the raw
  /// command on collapsed tool rows and activity strips (DSH Web's default).
  /// Off reverts to showing the raw command first.
  final bool toolSummaryPreferIntent;

  /// Tell the local DSH it may answer with ```dsh-ui views (charts, cards,
  /// options): a section of the managed AGENTS.md, written at engine start.
  /// Off only drops the instructions; views that arrive are still drawn.
  final bool visualReplies;

  /// Write the app-managed $DSH_HOME/AGENTS.md before engine start. Off skips
  /// writing and removes an existing managed file without touching custom ones.
  final bool managedAgentsMd;

  /// Extra Android host directories mounted under `/mnt/host/<name>` at launch.
  final List<HostMount> hostMounts;

  /// Custom providers created on the local engine whose key is kept on the
  /// phone ([ProviderKeyVault]). Known at launch, before the engine runs, so
  /// the first-run gate can tell "has a model to talk to" without it.
  final Set<String> customProviderIds;
  final bool loaded;

  bool get hasApiKey => apiKey.trim().isNotEmpty;

  /// The DeepSeek model the companion uses in light mode (伙伴小屋 → 她的模型).
  final String companionLightModel;

  /// A DeepSeek key or a custom provider on the local engine.
  bool get hasModelAccess => hasApiKey || customProviderIds.isNotEmpty;

  AppSettings copyWith({
    String? apiKey,
    bool? apiKeyLost,
    bool apiKeyFromEngine = false,
    ThemeMode? themeMode,
    bool? autoStartLocal,
    bool? autoStartLocalExplicit,
    bool? autoApproveCommands,
    bool? automaticDiagnostics,
    bool? phoneStorage,
    bool? webPhoneLayout,
    bool? chatSuggestions,
    bool? hardwareEnterSends,
    double? chatTextScale,
    bool? foldCompletedTurns,
    bool? toolSummaryPreferIntent,
    bool? visualReplies,
    bool? managedAgentsMd,
    List<HostMount>? hostMounts,
    Set<String>? customProviderIds,
    String? companionLightModel,
    bool? loaded,
  }) => AppSettings(
    apiKey: apiKey ?? this.apiKey,
    apiKeyLost: apiKeyLost ?? this.apiKeyLost,
    apiKeyFromEngine: apiKey == null ? this.apiKeyFromEngine : apiKeyFromEngine,
    themeMode: themeMode ?? this.themeMode,
    autoStartLocal: autoStartLocal ?? this.autoStartLocal,
    autoStartLocalExplicit: autoStartLocalExplicit ?? this.autoStartLocalExplicit,
    autoApproveCommands: autoApproveCommands ?? this.autoApproveCommands,
    automaticDiagnostics: automaticDiagnostics ?? this.automaticDiagnostics,
    phoneStorage: phoneStorage ?? this.phoneStorage,
    webPhoneLayout: webPhoneLayout ?? this.webPhoneLayout,
    chatSuggestions: chatSuggestions ?? this.chatSuggestions,
    hardwareEnterSends: hardwareEnterSends ?? this.hardwareEnterSends,
    chatTextScale: chatTextScale ?? this.chatTextScale,
    foldCompletedTurns: foldCompletedTurns ?? this.foldCompletedTurns,
    toolSummaryPreferIntent: toolSummaryPreferIntent ?? this.toolSummaryPreferIntent,
    visualReplies: visualReplies ?? this.visualReplies,
    managedAgentsMd: managedAgentsMd ?? this.managedAgentsMd,
    hostMounts: hostMounts ?? this.hostMounts,
    customProviderIds: customProviderIds ?? this.customProviderIds,
    companionLightModel: companionLightModel ?? this.companionLightModel,
    loaded: loaded ?? this.loaded,
  );
}

/// Settings show the logical bodyLarge size; preferences keep the original ratio.
abstract final class ChatTextSize {
  static const base = 16.0;
  static const min = 8;
  static const max = 32;

  static bool isValidScale(double scale) => scale.isFinite && scale >= min / base && scale <= max / base;
}

class SettingsController extends Notifier<AppSettings> {
  static const _apiKeyKey = 'deepseek_api_key';
  /// Hint that a key was saved: the keystore entry itself can vanish, and this
  /// is what turns a missing key into a "lost" notice instead of a first run.
  /// Public so tests can pre-seed it.
  static const apiKeySavedKey = 'deepseek_api_key_saved';
  static const _themeKey = 'theme_mode';
  static const _autoStartKey = 'auto_start_local';
  static const _autoApproveKey = 'auto_approve_commands';
  static const _automaticDiagnosticsKey = 'automatic_diagnostics';
  static const _phoneStorageKey = 'phone_storage';
  static const _webPhoneLayoutKey = 'web_phone_layout';
  static const _chatSuggestionsKey = 'chat_suggestions';
  static const _hardwareEnterKey = 'hardware_enter_sends';
  static const _chatTextScaleKey = 'chat_text_scale';
  static const _foldTurnsKey = 'fold_completed_turns';
  static const _toolSummaryPreferIntentKey = 'tool_summary_prefer_intent';
  static const _visualRepliesKey = 'visual_replies';
  static const _managedAgentsMdKey = 'managed_agents_md';
  static const _hostMountsKey = 'host_mounts';
  static const _companionLightModelKey = 'companion_light_model';
  static const _secure = AppSecureStorage();
  // Initialized so fakes that override build() still expose a settled future.
  Future<void> _loaded = Future<void>.value();
  Future<void> _keyWrites = Future<void>.value();

  /// Completes once the first read of the saved settings has landed.
  Future<void> get settled => _loaded;

  @override
  AppSettings build() {
    ref.listen(performanceDefaultsProvider.select((p) => p.autoStartLocal), (_, next) {
      if (!state.autoStartLocalExplicit) state = state.copyWith(autoStartLocal: next);
    });
    _keyWrites = _loaded = _load();
    return const AppSettings(autoStartLocalExplicit: false);
  }

  Future<({String apiKey, Set<String> providerIds, bool readFailed})> _readCredentials(
    ProviderKeyVault vault,
  ) async {
    if (vault is SecureProviderKeyVault && vault.sharesAppSecureStorage) {
      try {
        final all = await _secure.readAllDetailed();
        if (!all.unreadable) {
          return (
            apiKey: all.value[_apiKeyKey] ?? '',
            providerIds: SecureProviderKeyVault.extractProviderKeys(all.value).keys.toSet(),
            readFailed: false,
          );
        }
        // One entry failed to decrypt; still try the primary API key alone so
        // the user does not lose it because another secret is broken.
        final key = await _secure.readDetailed(key: _apiKeyKey);
        return (apiKey: key.value ?? '', providerIds: const <String>{}, readFailed: key.unreadable);
      } catch (_) {
        // OH native failures still surface as an exception; re-entering is the fix.
        return (apiKey: '', providerIds: const <String>{}, readFailed: true);
      }
    }
    final results = await Future.wait<Object?>([
      _readApiKey(),
      vault.readAll().then<Set<String>>((m) => m.keys.toSet(), onError: (Object _) => const <String>{}),
    ]);
    final (apiKey, readFailed) = results[0]! as (String, bool);
    return (apiKey: apiKey, providerIds: results[1]! as Set<String>, readFailed: readFailed);
  }

  Future<(String, bool)> _readApiKey() async {
    try {
      final read = await _secure.readDetailed(key: _apiKeyKey);
      return (read.value ?? '', read.unreadable);
    } catch (_) {
      return ('', true);
    }
  }

  Future<bool> _wasApiKeySaved() async {
    try {
      return (await SharedPreferences.getInstance()).getBool(apiKeySavedKey) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> _markApiKeySaved(bool saved) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (saved) {
        await prefs.setBool(apiKeySavedKey, true);
      } else {
        await prefs.remove(apiKeySavedKey);
      }
    } catch (_) {
      // Losing this hint only weakens the loss notice; the key itself is safe.
    }
  }

  Future<void> _load() async {
    final vault = ref.read(providerKeyVaultProvider);
    final credsFuture = _readCredentials(vault);
    final perfFuture = performanceReady(ref).catchError((Object _) {});
    final prefsFuture = SharedPreferences.getInstance().then<SharedPreferences?>(
      (p) => p,
      // Preferences unavailable or corrupted; defaults still let the app finish startup.
      onError: (Object _) => null,
    );
    final results = await Future.wait<Object?>([credsFuture, prefsFuture, perfFuture]);
    if (!ref.mounted) return;
    final creds = results[0]! as ({String apiKey, Set<String> providerIds, bool readFailed});
    final prefs = results[1] as SharedPreferences?;
    final apiKeySaved = prefs?.getBool(apiKeySavedKey) ?? false;
    final explicitAutoStart = prefs?.containsKey(_autoStartKey) ?? false;
    final scale = prefs?.get(_chatTextScaleKey);
    state = AppSettings(
      apiKey: creds.apiKey,
      apiKeyLost: creds.apiKey.trim().isEmpty && (apiKeySaved || creds.readFailed),
      themeMode: ThemeMode.values.firstWhere(
        (m) => m.name == prefs?.getString(_themeKey),
        orElse: () => ThemeMode.system,
      ),
      autoStartLocal: prefs?.getBool(_autoStartKey) ?? ref.read(performanceDefaultsProvider).autoStartLocal,
      autoStartLocalExplicit: explicitAutoStart,
      autoApproveCommands: prefs?.getBool(_autoApproveKey) ?? false,
      automaticDiagnostics: prefs?.getBool(_automaticDiagnosticsKey) ?? false,
      phoneStorage: prefs?.getBool(_phoneStorageKey) ?? false,
      webPhoneLayout: prefs?.getBool(_webPhoneLayoutKey) ?? true,
      chatSuggestions: prefs?.getBool(_chatSuggestionsKey) ?? true,
      hardwareEnterSends: prefs?.getBool(_hardwareEnterKey) ?? false,
      chatTextScale: scale is double && ChatTextSize.isValidScale(scale) ? scale : 1.0,
      foldCompletedTurns: prefs?.getBool(_foldTurnsKey) ?? true,
      toolSummaryPreferIntent: prefs?.getBool(_toolSummaryPreferIntentKey) ?? true,
      visualReplies: prefs?.getBool(_visualRepliesKey) ?? true,
      managedAgentsMd: prefs?.getBool(_managedAgentsMdKey) ?? true,
      hostMounts: parseHostMountsJson(prefs?.getString(_hostMountsKey)),
      customProviderIds: creds.providerIds,
      companionLightModel: prefs?.getString(_companionLightModelKey) ?? const AppSettings().companionLightModel,
      loaded: true,
    );
    // Older installs predate the hint. The first explicit edit waits for this migration.
    if (state.hasApiKey && !apiKeySaved) await _markApiKeySaved(true);
  }

  /// Takes the keys in again once the saved credentials were cleared
  /// (credential_recovery.dart). Only the keys: invalidating this provider would
  /// drop [AppSettings.loaded] and the whole app back to the splash.
  Future<void> reloadCredentials() async {
    await _loaded;
    if (!ref.mounted) return;
    final creds = await _readCredentials(ref.read(providerKeyVaultProvider));
    final apiKeySaved = await _wasApiKeySaved();
    if (!ref.mounted) return;
    state = state.copyWith(
      apiKey: creds.apiKey,
      customProviderIds: creds.providerIds,
      apiKeyLost: creds.apiKey.trim().isEmpty && (apiKeySaved || creds.readFailed),
    );
  }

  /// Keeps [key] for the local engine's custom provider [id] (see
  /// [ProviderKeyVault]).
  Future<void> saveProviderKey(String id, String key) async {
    ref.read(readListCredentialEpochProvider.notifier).advance();
    await ref.read(providerKeyVaultProvider).write(id, key);
    state = state.copyWith(customProviderIds: {...state.customProviderIds, id});
  }

  Future<void> removeProviderKey(String id) async {
    ref.read(readListCredentialEpochProvider.notifier).advance();
    await ref.read(providerKeyVaultProvider).delete(id);
    state = state.copyWith(customProviderIds: {...state.customProviderIds}..remove(id));
  }

  // The tail also identifies the last edit *requested*, even while storage is
  // still busy. Never queue a slow engine read in front of the person's edit.
  Future<void> _changeKey(Future<void> Function() change) {
    final write = _keyWrites.then((_) => change());
    // Return the original failure to the caller without poisoning later edits.
    _keyWrites = write.catchError((Object _) {});
    return write;
  }

  Future<void> resetCredentials(Future<void> Function() clearVault) => _changeKey(() async {
    await clearVault();
    await _markApiKeySaved(false);
    // An explicit reset is not a lost key, even when the next vault read would fail.
    if (ref.mounted) state = state.copyWith(apiKey: '', apiKeyLost: false, customProviderIds: const {});
  });

  Future<bool> recoverLostApiKey({required Future<String?> Function() read, required bool Function() current}) async {
    final owner = ref;
    final before = _keyWrites;
    bool wanted() => owner.mounted && current() && identical(before, _keyWrites) && state.apiKeyLost;
    await before;
    if (!wanted()) return false;
    try {
      final key = await read();
      if (key == null || !wanted()) return false;
      var restored = false;
      await _changeKey(() async {
        if (!owner.mounted || !current()) return;
        ref.read(readListCredentialEpochProvider.notifier).advance();
        await _secure.write(key: _apiKeyKey, value: key);
        if (!owner.mounted) return;
        if (!current()) {
          // The originating engine stopped during the write. Roll back before the next queued edit.
          await _secure.delete(key: _apiKeyKey);
          return;
        }
        state = state.copyWith(apiKey: key, apiKeyLost: false, apiKeyFromEngine: true);
        restored = true;
        await _markApiKeySaved(true);
      });
      return restored;
    } catch (_) {
      // Recovery is best effort: keep the loss notice if the vault still refuses writes.
      return false;
    }
  }

  Future<void> setApiKey(String value) {
    ref.read(readListCredentialEpochProvider.notifier).advance();
    return _changeKey(() => _saveKey(value.trim()));
  }

  Future<void> _saveKey(String key) async {
    if (key.isEmpty) {
      await _secure.delete(key: _apiKeyKey);
    } else {
      await _secure.write(key: _apiKeyKey, value: key);
    }
    await _markApiKeySaved(key.isNotEmpty);
    if (ref.mounted) state = state.copyWith(apiKey: key, apiKeyLost: false);
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_themeKey, mode.name);
    state = state.copyWith(themeMode: mode);
  }

  Future<void> setAutoApproveCommands(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoApproveKey, value);
    state = state.copyWith(autoApproveCommands: value);
  }

  Future<void> setAutomaticDiagnostics(bool value) async {
    await _loaded;
    if (!ref.mounted) return;
    // Revocation is immediate; enabling must not start a paid request before
    // its opt-in is durably saved. Storage exceptions fail closed too.
    if (!value) state = state.copyWith(automaticDiagnostics: false);
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setBool(_automaticDiagnosticsKey, value)) {
        throw StateError('automatic_diagnostics_store_failed');
      }
      if (ref.mounted && value) state = state.copyWith(automaticDiagnostics: true);
    } catch (_) {
      if (ref.mounted) state = state.copyWith(automaticDiagnostics: false);
      rethrow;
    }
  }

  Future<void> setPhoneStorage(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_phoneStorageKey, value);
    state = state.copyWith(phoneStorage: value);
  }

  Future<void> setChatTextScale(double value) async {
    if (!ChatTextSize.isValidScale(value)) return;
    if (!state.loaded) await _loaded;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_chatTextScaleKey, value);
    if (ref.mounted) state = state.copyWith(chatTextScale: value);
  }

  Future<void> setCompanionLightModel(String model) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_companionLightModelKey, model);
    state = state.copyWith(companionLightModel: model);
  }

  Future<void> setFoldCompletedTurns(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_foldTurnsKey, value);
    state = state.copyWith(foldCompletedTurns: value);
  }

  Future<void> setToolSummaryPreferIntent(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_toolSummaryPreferIntentKey, value);
    state = state.copyWith(toolSummaryPreferIntent: value);
  }

  /// Takes effect at the next engine start (the instructions live in the
  /// managed AGENTS.md, written before DSH starts).
  Future<void> setVisualReplies(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_visualRepliesKey, value);
    state = state.copyWith(visualReplies: value);
  }

  /// Takes effect at the next engine start: off stops writing the managed
  /// AGENTS.md and removes an existing managed copy while preserving user files.
  Future<void> setManagedAgentsMd(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_managedAgentsMdKey, value);
    state = state.copyWith(managedAgentsMd: value);
  }

  /// Persists the list of extra Android host mount folders (read by native
  /// `HostMounts` on engine launch and `GuestFiles` on file resolution).
  Future<void> setHostMounts(List<HostMount> mounts) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = encodeHostMountsJson(mounts);
    await prefs.setString(_hostMountsKey, encoded);
    state = state.copyWith(hostMounts: List.unmodifiable(mounts));
  }

  Future<HostMountError?> addHostMount({required String hostPath, String? name}) async {
    final result = addHostMountEntry(state.hostMounts, hostPath: hostPath, name: name);
    if (result.error != null) return result.error;
    await setHostMounts(result.mounts!);
    return null;
  }

  Future<void> removeHostMount(String hostPath) async {
    final next = [
      for (final m in state.hostMounts)
        if (m.hostPath != hostPath) m,
    ];
    await setHostMounts(next);
  }

  Future<void> setWebPhoneLayout(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_webPhoneLayoutKey, value);
    state = state.copyWith(webPhoneLayout: value);
  }

  Future<void> setHardwareEnterSends(bool value) async {
    await _loaded;
    if (!ref.mounted) return;
    state = state.copyWith(hardwareEnterSends: value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_hardwareEnterKey, value);
  }

  Future<void> setChatSuggestions(bool value) async {
    await _loaded;
    if (!ref.mounted) return;
    state = state.copyWith(chatSuggestions: value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_chatSuggestionsKey, value);
  }

  Future<void> setAutoStartLocal(bool value) async {
    await _loaded;
    if (!ref.mounted) return;
    state = state.copyWith(autoStartLocal: value, autoStartLocalExplicit: true);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoStartKey, value);
  }
}

final settingsProvider = NotifierProvider<SettingsController, AppSettings>(SettingsController.new);
