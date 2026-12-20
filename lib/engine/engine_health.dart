import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quran_tarteel/quran_tarteel.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Broad classification of a primary-SDK failure used to determine whether
/// fallback is warranted, how long to cool down before probing again, and
/// which environmental triggers (connectivity restored, app update) justify
/// an earlier recovery check.
enum SdkFailureCategory {
  /// Hardware/permission/interruption error (e.g. mic denied, call interruption).
  /// Must NOT trigger fallback to `recite_quran`.
  nonSdkHardwareOrPermission,

  /// Offline when model is missing or cached lease expired (`needs_connection`).
  needsConnectivity,

  /// CDN/API server error, 429, 5xx, timeout, or regional block (`download_failed`).
  serverOrDownloadUnavailable,

  /// Key invalid/revoked or device integrity check failed (`invalid_key`,
  /// `server_rejected` — root, unlocked bootloader, custom ROM, emulator).
  keyOrDeviceRejected,

  /// SDK rejected as too old or OS/ABI unsupported (`sdk_too_old`, `runtime_unsupported`).
  environmentOrVersionBlocked,

  /// Local model/manifest corruption (`checksum_mismatch`, `model_invalid`, etc.).
  corruptLocalModel,

  /// Device disk full / storage I/O failure.
  storageFailure,

  /// Local API misuse, normal cancellation, or session lifecycle race
  /// (e.g. `session_closed`, `cancelled`, `session_open`). Must NOT trigger
  /// fallback or accumulate a cooldown against Primary.
  apiLifecycle,

  /// Unexpected runtime crash or session failure during active inference.
  runtimeCrash,
}

/// Canonical `TajweedErrorCause` field values from Quran Lab's SDK 4.0/4.1
/// error contract (`test/fixtures/errors_40.json` & `CHANGELOG.md` 4.1.0).
///
/// `quranlab_tajweedformer` intentionally exposes `TajweedErrorCause.reason`
/// and `TajweedErrorCause.errorCode` as untyped strings rather than Dart
/// constants (unlike [TajweedErrorCode] and [TajweedErrorCause.needsModel]).
abstract final class _SdkCauseContract {
  static const String reasonIntegrityFailed = 'integrity_failed';
  static const String reasonStopped = 'stopped';

  static const int httpUnauthorized = 401;

  static const String errorLeaseIntegrityFailed = 'lease_integrity_failed';
  static const String errorModelAttestationRequired =
      'model_attestation_required';
  static const String errorLeaseAttestationRequired =
      'lease_attestation_required';
  static const String errorKeyRevoked = 'key_revoked';
  static const String errorAppBlocked = 'app_blocked';
}

/// Abstract key-value persistence used by [EngineHealthStore] so unit tests
/// can run without platform channels while production uses [SharedPreferences].
abstract interface class HealthKeyValueStore {
  String? getString(String key);
  int? getInt(String key);
  bool? getBool(String key);
  Future<void> setString(String key, String value);
  Future<void> setInt(String key, int value);
  Future<void> setBool(String key, bool value);
  Future<void> remove(String key);
}

class SharedPrefsHealthStore implements HealthKeyValueStore {
  final SharedPreferences _prefs;
  SharedPrefsHealthStore(this._prefs);

  @override
  String? getString(String key) => _prefs.getString(key);
  @override
  int? getInt(String key) => _prefs.getInt(key);
  @override
  bool? getBool(String key) => _prefs.getBool(key);
  @override
  Future<void> setString(String key, String value) =>
      _prefs.setString(key, value);
  @override
  Future<void> setInt(String key, int value) => _prefs.setInt(key, value);
  @override
  Future<void> setBool(String key, bool value) => _prefs.setBool(key, value);
  @override
  Future<void> remove(String key) => _prefs.remove(key);
}

/// Persisted circuit-breaker & recovery policy for the primary TajweedFormer SDK.
///
/// Goals:
/// - Never trigger false fallbacks on mic permissions or audio interruptions.
/// - Remember why Primary failed across launches so unsupported/blocked devices
///   start the offline engine instantly without stalling on every tap/launch.
/// - Never stay permanently stuck on fallback: probe Primary again when
///   connectivity returns, the app updates, or exponential cooldown expires.
class EngineHealthStore extends ChangeNotifier {
  static const String _kPrefix = 'sdk_health_v1_';
  static const String _kCategory = '${_kPrefix}category';
  static const String _kErrorCode = '${_kPrefix}error_code';
  static const String _kCauseErrorCode = '${_kPrefix}cause_error_code';
  static const String _kNeeds = '${_kPrefix}needs';
  static const String _kFailures = '${_kPrefix}failures';
  static const String _kLastFailureMs = '${_kPrefix}last_failure_ms';
  static const String _kRetryAtMs = '${_kPrefix}retry_at_ms';
  static const String _kAppVersion = '${_kPrefix}app_version';
  static const String _kPurgeModel = '${_kPrefix}purge_model';
  static const String _kDeferCount = '${_kPrefix}defer_count';
  static const String _kDeferUntilMs = '${_kPrefix}defer_until_ms';
  static const String _kPrimaryCachedHint = '${_kPrefix}primary_cached';

  final DateTime Function() _clock;
  HealthKeyValueStore? _store;
  bool _loaded = false;
  Future<void>? _loadFuture;

  SdkFailureCategory? _category;
  String? _lastErrorCode;
  String? _lastCauseErrorCode;
  String? _lastNeeds;
  int _consecutiveFailures = 0;
  DateTime? _lastFailureAt;
  DateTime? _retryAt;
  bool _needsModelPurge = false;
  int _deferCount = 0;
  DateTime? _deferUntil;
  String? _appVersion;
  bool? _primaryCachedHint;

  EngineHealthStore({HealthKeyValueStore? store, DateTime Function()? clock})
    : _store = store,
      _clock = clock ?? DateTime.now;

  bool get isLoaded => _loaded;
  SdkFailureCategory? get lastFailureCategory => _category;
  String? get lastErrorCode => _lastErrorCode;
  String? get lastCauseErrorCode => _lastCauseErrorCode;
  String? get lastNeeds => _lastNeeds;
  int get consecutiveFailures => _consecutiveFailures;
  DateTime? get lastFailureAt => _lastFailureAt;
  DateTime? get retryAt => _retryAt;
  bool get needsModelPurge => _needsModelPurge;
  int get deferCount => _deferCount;
  bool? get primaryCachedHint => _primaryCachedHint;

  /// Whether the last connectivity failure occurred specifically while
  /// trying to download an uncached model (`cause.needs == 'model'`).
  bool get isWaitingForModelDownload =>
      _category == SdkFailureCategory.needsConnectivity &&
      _lastNeeds == TajweedErrorCause.needsModel;

  /// Whether the user has repeatedly deferred the Primary model download and
  /// should not be prompted again across sessions until [_deferUntil] passes.
  bool get isDownloadDeferred {
    final until = _deferUntil;
    if (until == null) return false;
    return _clock().isBefore(until);
  }

  /// Whether Primary is currently in cooldown (should use Fallback immediately).
  bool get isInCooldown {
    final retry = _retryAt;
    if (retry == null) return false;
    return _clock().isBefore(retry);
  }

  /// Whether Primary is known healthy or its cooldown has expired.
  bool get canAttemptPrimary => !isInCooldown;

  /// Whether restoring internet connectivity should bypass the remaining
  /// cooldown (subject to an anti-flap floor) and probe Primary.
  bool get canProbeOnConnectivityRestored {
    if (_category == SdkFailureCategory.needsConnectivity) {
      final last = _lastFailureAt;
      if (last == null) return true;
      return _clock().difference(last) >= const Duration(seconds: 15);
    }
    if (_category == SdkFailureCategory.serverOrDownloadUnavailable) {
      final minFloor = _consecutiveFailures >= 3
          ? const Duration(minutes: 10)
          : const Duration(seconds: 15);
      final last = _lastFailureAt;
      if (last == null) return true;
      return _clock().difference(last) >= minFloor;
    }
    return false;
  }

  Future<void> load({String? currentAppVersion}) {
    if (_loaded &&
        (currentAppVersion == null || currentAppVersion == _appVersion)) {
      return Future<void>.value();
    }
    return _loadFuture ??= _doLoad(currentAppVersion).whenComplete(() {
      _loadFuture = null;
    });
  }

  Future<void> _doLoad(String? currentAppVersion) async {
    _store ??= SharedPrefsHealthStore(await SharedPreferences.getInstance());
    final store = _store!;

    final savedVersion = store.getString(_kAppVersion);
    _appVersion = currentAppVersion ?? savedVersion;
    _primaryCachedHint = store.getBool(_kPrimaryCachedHint);

    // If the app was updated, clear previous SDK failure state immediately so
    // fixes, updated SDK cores, or refreshed keys get a clean retry.
    if (currentAppVersion != null &&
        savedVersion != null &&
        savedVersion != currentAppVersion) {
      await _clearPersistedLocked();
      await store.setString(_kAppVersion, currentAppVersion);
      _loaded = true;
      notifyListeners();
      return;
    }

    if (currentAppVersion != null && savedVersion == null) {
      await store.setString(_kAppVersion, currentAppVersion);
    }

    final catName = store.getString(_kCategory);
    _category = SdkFailureCategory.values
        .where((c) => c.name == catName)
        .firstOrNull;
    _lastErrorCode = store.getString(_kErrorCode);
    _lastCauseErrorCode = store.getString(_kCauseErrorCode);
    _lastNeeds = store.getString(_kNeeds);
    _consecutiveFailures = store.getInt(_kFailures) ?? 0;
    final lastMs = store.getInt(_kLastFailureMs);
    _lastFailureAt = lastMs != null
        ? DateTime.fromMillisecondsSinceEpoch(lastMs)
        : null;
    final retryMs = store.getInt(_kRetryAtMs);
    _retryAt = retryMs != null
        ? DateTime.fromMillisecondsSinceEpoch(retryMs)
        : null;
    _needsModelPurge = store.getBool(_kPurgeModel) ?? false;
    _deferCount = store.getInt(_kDeferCount) ?? 0;
    final deferMs = store.getInt(_kDeferUntilMs);
    _deferUntil = deferMs != null
        ? DateTime.fromMillisecondsSinceEpoch(deferMs)
        : null;
    _loaded = true;
    notifyListeners();
  }

  /// Classifies any thrown object into a [SdkFailureCategory].
  static SdkFailureCategory classify(Object error) {
    if (error is QuranTarteelException) {
      return switch (error.code) {
        QuranTarteelErrorCode.uninitialized ||
        QuranTarteelErrorCode.disposed => SdkFailureCategory.apiLifecycle,
        QuranTarteelErrorCode.missingAcousticHead ||
        QuranTarteelErrorCode.isolateStartTimeout ||
        QuranTarteelErrorCode.invalidReferenceData ||
        QuranTarteelErrorCode.missingCalibrationThreshold =>
          SdkFailureCategory.runtimeCrash,
      };
    }

    if (error is TajweedError) {
      return switch (error.code) {
        TajweedErrorCode.microphoneDenied ||
        TajweedErrorCode.microphoneUnavailable ||
        TajweedErrorCode.interrupted ||
        TajweedErrorCode.sharingUnavailable =>
          SdkFailureCategory.nonSdkHardwareOrPermission,
        TajweedErrorCode.needsConnection ||
        TajweedErrorCode.networkNotPermitted =>
          SdkFailureCategory.needsConnectivity,
        TajweedErrorCode.downloadFailed || TajweedErrorCode.modelUnavailable =>
          SdkFailureCategory.serverOrDownloadUnavailable,
        TajweedErrorCode.invalidKey || TajweedErrorCode.serverRejected =>
          SdkFailureCategory.keyOrDeviceRejected,
        TajweedErrorCode.sdkTooOld || TajweedErrorCode.runtimeUnsupported =>
          SdkFailureCategory.environmentOrVersionBlocked,
        TajweedErrorCode.checksumMismatch ||
        TajweedErrorCode.modelInvalid ||
        TajweedErrorCode.signatureInvalid ||
        TajweedErrorCode.modelMissing ||
        TajweedErrorCode.modelIncompatible =>
          SdkFailureCategory.corruptLocalModel,
        TajweedErrorCode.storageFull ||
        TajweedErrorCode.storageFailed => SdkFailureCategory.storageFailure,
        TajweedErrorCode.engineFailed => SdkFailureCategory.runtimeCrash,
        TajweedErrorCode.invalidArgument ||
        TajweedErrorCode.clientExists ||
        TajweedErrorCode.referenceMissing ||
        TajweedErrorCode.sessionOpen ||
        TajweedErrorCode.sessionClosed ||
        TajweedErrorCode.cancelled => SdkFailureCategory.apiLifecycle,
        _ => SdkFailureCategory.runtimeCrash,
      };
    }

    if (error is TimeoutException) {
      return SdkFailureCategory.serverOrDownloadUnavailable;
    }

    return SdkFailureCategory.runtimeCrash;
  }

  /// Whether [error] is a benign local stream/cancellation lifecycle event that
  /// should neither trigger fallback nor surface a failure banner to the user.
  static bool isBenignLifecycle(Object error) =>
      classify(error) == SdkFailureCategory.apiLifecycle;

  /// Whether [error] represents an external/SDK failure that should trigger
  /// fallback to the offline engine (excludes hardware/permissions/interrupts
  /// and normal session lifecycle closures/cancellations).
  static bool shouldTriggerFallback(Object error) {
    final category = classify(error);
    return category != SdkFailureCategory.nonSdkHardwareOrPermission &&
        category != SdkFailureCategory.apiLifecycle;
  }

  /// Records an SDK failure and computes the next recovery cooldown.
  /// Returns `true` if fallback should be activated, `false` if this was a
  /// non-fallback error (e.g. mic denied or cancelled/closed lifecycle race).
  Future<bool> recordFailure(Object error) async {
    final category = classify(error);
    if (category == SdkFailureCategory.nonSdkHardwareOrPermission ||
        category == SdkFailureCategory.apiLifecycle) {
      return false;
    }

    final now = _clock();
    final causeErrorCode = error is TajweedError
        ? error.cause?.errorCode
        : null;
    _consecutiveFailures =
        (_category == category && _lastCauseErrorCode == causeErrorCode)
        ? _consecutiveFailures + 1
        : 1;
    _category = category;
    _lastFailureAt = now;
    _lastErrorCode = error is TajweedError
        ? error.code
        : (error is QuranTarteelException
              ? error.code.name
              : error.runtimeType.toString());
    _lastCauseErrorCode = causeErrorCode;
    _lastNeeds = error is TajweedError ? error.cause?.needs : null;
    if (category == SdkFailureCategory.corruptLocalModel) {
      _needsModelPurge = true;
      _primaryCachedHint = false;
    }

    final causeReason = error is TajweedError ? error.cause?.reason : null;
    final causeHttpStatus = error is TajweedError
        ? error.cause?.httpStatus
        : null;
    final cooldown = _computeCooldown(
      category: category,
      errorCode: _lastErrorCode,
      causeReason: causeReason,
      causeHttpStatus: causeHttpStatus,
      causeErrorCode: _lastCauseErrorCode,
      failureCount: _consecutiveFailures,
    );
    _retryAt = now.add(cooldown);

    await _persistState();
    notifyListeners();
    return true;
  }

  /// Marks that corrupted local SDK files were purged before retrying.
  Future<void> markModelPurged() async {
    _needsModelPurge = false;
    _primaryCachedHint = false;
    _store ??= SharedPrefsHealthStore(await SharedPreferences.getInstance());
    await Future.wait([
      _store!.setBool(_kPurgeModel, false),
      _store!.setBool(_kPrimaryCachedHint, false),
    ]);
  }

  /// Persists whether the Primary SDK model was observed cached on disk so
  /// offline launches without a cached model can skip native client startup.
  Future<void> setPrimaryCachedHint(bool cached) async {
    if (_primaryCachedHint == cached) return;
    _primaryCachedHint = cached;
    _store ??= SharedPrefsHealthStore(await SharedPreferences.getInstance());
    await _store?.setBool(_kPrimaryCachedHint, cached);
  }

  /// Records that the user tapped "Later" on the Primary model download.
  /// 1st decline defers only for the current session so the next launch (e.g.
  /// on Wi-Fi) can offer Primary again; 2nd defers 3 days, 3rd+ defers 14 days.
  Future<void> recordUserDeferredDownload() async {
    _store ??= SharedPrefsHealthStore(await SharedPreferences.getInstance());
    _deferCount++;
    if (_deferCount <= 1) {
      _deferUntil = null;
      await _store?.remove(_kDeferUntilMs);
    } else {
      final delay = _deferCount == 2
          ? const Duration(days: 3)
          : const Duration(days: 14);
      _deferUntil = _clock().add(delay);
      await _store?.setInt(_kDeferUntilMs, _deferUntil!.millisecondsSinceEpoch);
    }
    await _store?.setInt(_kDeferCount, _deferCount);
    notifyListeners();
  }

  /// Clears failure/cooldown state once Primary initializes or recovers cleanly.
  Future<void> markPrimaryHealthy() async {
    if (_category == null &&
        _consecutiveFailures == 0 &&
        _retryAt == null &&
        !_needsModelPurge &&
        _deferCount == 0 &&
        _deferUntil == null) {
      return;
    }
    await _clearPersistedLocked();
    notifyListeners();
  }

  /// Allows an explicit manual or connectivity-triggered retry to proceed now.
  Future<void> clearCooldownForProbe() async {
    _retryAt = null;
    _store ??= SharedPrefsHealthStore(await SharedPreferences.getInstance());
    await _store!.remove(_kRetryAtMs);
    notifyListeners();
  }

  Duration _computeCooldown({
    required SdkFailureCategory category,
    required String? errorCode,
    required String? causeReason,
    required int? causeHttpStatus,
    required String? causeErrorCode,
    required int failureCount,
  }) {
    final step = math.max(0, failureCount - 1);
    return switch (category) {
      SdkFailureCategory.needsConnectivity => switch (step) {
        0 => const Duration(minutes: 2),
        1 => const Duration(minutes: 15),
        2 => const Duration(hours: 1),
        _ => const Duration(hours: 6),
      },
      SdkFailureCategory.serverOrDownloadUnavailable => switch (step) {
        0 => const Duration(minutes: 15),
        1 => const Duration(hours: 1),
        2 => const Duration(hours: 6),
        _ => const Duration(hours: 24),
      },
      SdkFailureCategory.keyOrDeviceRejected => _computeRejectionCooldown(
        errorCode: errorCode,
        causeReason: causeReason,
        causeHttpStatus: causeHttpStatus,
        causeErrorCode: causeErrorCode,
        step: step,
      ),
      SdkFailureCategory.environmentOrVersionBlocked => const Duration(
        days: 30,
      ),
      SdkFailureCategory.corruptLocalModel => switch (step) {
        0 => const Duration(hours: 1),
        1 => const Duration(hours: 24),
        _ => const Duration(days: 7),
      },
      SdkFailureCategory.storageFailure => switch (step) {
        0 => const Duration(hours: 1),
        _ => const Duration(hours: 6),
      },
      SdkFailureCategory.runtimeCrash => switch (step) {
        0 => const Duration(minutes: 5),
        1 => const Duration(hours: 1),
        2 => const Duration(hours: 6),
        _ => const Duration(hours: 24),
      },
      SdkFailureCategory.nonSdkHardwareOrPermission ||
      SdkFailureCategory.apiLifecycle => Duration.zero,
    };
  }

  static Duration _computeRejectionCooldown({
    required String? errorCode,
    required String? causeReason,
    required int? causeHttpStatus,
    required String? causeErrorCode,
    required int step,
  }) {
    // Device integrity or required model attestation failures (unlocked
    // bootloader, root, custom ROM, prod key on emulator) rarely change on
    // their own -> long cooldown immediately.
    // Prefer canonical `cause.reason` (`integrity_failed` per errors_40.json)
    // and documented `cause.errorCode` tokens (`TajweedErrorCause` exposes
    // `reason` and `errorCode` as untyped strings without Dart constants).
    if (causeReason == _SdkCauseContract.reasonIntegrityFailed ||
        causeErrorCode == _SdkCauseContract.errorLeaseIntegrityFailed ||
        causeErrorCode == _SdkCauseContract.errorModelAttestationRequired) {
      // Bootloader unlock, root, or custom ROM rejections do not resolve on
      // their own and typically require relocking/unrooting + OS/app reinstall.
      // Keep dormant until app update/reinstall clears failure state.
      return const Duration(days: 30);
    }
    // Portal key revocation, app pause/block, or transient lease attestation
    // gap (`lease_attestation_required` in 4.1.0 / iOS 4.0.5) can recover once
    // Quran Lab / the developer re-enables access or attestation completes.
    if (errorCode == TajweedErrorCode.invalidKey ||
        causeHttpStatus == _SdkCauseContract.httpUnauthorized ||
        causeReason == _SdkCauseContract.reasonStopped ||
        causeErrorCode == _SdkCauseContract.errorKeyRevoked ||
        causeErrorCode == _SdkCauseContract.errorAppBlocked ||
        causeErrorCode == _SdkCauseContract.errorLeaseAttestationRequired) {
      return switch (step) {
        0 => const Duration(minutes: 15),
        1 => const Duration(hours: 1),
        2 => const Duration(hours: 6),
        _ => const Duration(hours: 24),
      };
    }
    return switch (step) {
      0 => const Duration(hours: 1),
      1 => const Duration(hours: 6),
      2 => const Duration(hours: 24),
      _ => const Duration(days: 7),
    };
  }

  Future<void> _persistState() async {
    final store = _store;
    if (store == null) return;
    await Future.wait([
      if (_category != null) store.setString(_kCategory, _category!.name),
      if (_lastErrorCode != null) store.setString(_kErrorCode, _lastErrorCode!),
      _lastCauseErrorCode != null
          ? store.setString(_kCauseErrorCode, _lastCauseErrorCode!)
          : store.remove(_kCauseErrorCode),
      _lastNeeds != null
          ? store.setString(_kNeeds, _lastNeeds!)
          : store.remove(_kNeeds),
      store.setInt(_kFailures, _consecutiveFailures),
      if (_lastFailureAt != null)
        store.setInt(_kLastFailureMs, _lastFailureAt!.millisecondsSinceEpoch),
      if (_retryAt != null)
        store.setInt(_kRetryAtMs, _retryAt!.millisecondsSinceEpoch),
      store.setBool(_kPurgeModel, _needsModelPurge),
      if (_primaryCachedHint != null)
        store.setBool(_kPrimaryCachedHint, _primaryCachedHint!),
      if (_appVersion != null) store.setString(_kAppVersion, _appVersion!),
    ]);
  }

  Future<void> _clearPersistedLocked() async {
    _category = null;
    _lastErrorCode = null;
    _lastCauseErrorCode = null;
    _lastNeeds = null;
    _consecutiveFailures = 0;
    _lastFailureAt = null;
    _retryAt = null;
    _needsModelPurge = false;
    _deferCount = 0;
    _deferUntil = null;

    final store = _store;
    if (store == null) return;
    await Future.wait([
      store.remove(_kCategory),
      store.remove(_kErrorCode),
      store.remove(_kCauseErrorCode),
      store.remove(_kNeeds),
      store.remove(_kFailures),
      store.remove(_kLastFailureMs),
      store.remove(_kRetryAtMs),
      store.remove(_kPurgeModel),
      store.remove(_kDeferCount),
      store.remove(_kDeferUntilMs),
    ]);
  }
}
