import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'client.dart';
import 'event_stream.dart';
import 'monitor.dart';
import 'types.dart';

/// Feature-flag module. A [ChangeNotifier] — listen (or wrap in
/// `AnimatedBuilder`/`ListenableBuilder`) to rebuild UI when flags change
/// (poll update, foreground resync, or plan change). Reads are synchronous via
/// [feature]; the first resolve can be awaited with [ready].
class OneloFeatures extends ChangeNotifier with WidgetsBindingObserver {
  final OneloClient _client;
  OneloMonitor? _monitor;
  final FlutterSecureStorage _storage;

  /// Shared realtime stream (SSE). When present, features arrive in REAL TIME
  /// (`features_updated`) instead of only via the 60 s poll — matching Swift.
  /// The poll stays on as a fallback for when the stream is a zombie. Null in
  /// standalone/unit-test construction (poll-only, unchanged behaviour).
  final OneloEventStream? _eventStream;

  Map<String, ResolvedFeature> _cache = {};
  // Plan Limits (#1387): replaced by every snapshot that carries a `limits`
  // object, cleared together with [_cache].
  Map<String, int> _limits = {};
  final Set<String> _discovered = {};
  int _configVersion = 0;
  Timer? _pollTimer;
  Timer? _pingDebounceTimer;
  String? _userId;
  final bool _suppressIdentifyWarning;
  bool _anonymousWarningLogged = false;

  /// Status returned by [feature] for a name not (yet) in the resolved snapshot.
  /// Fail-closed [FeatureStatus.hidden] by default; a dev can pass
  /// [FeatureStatus.enabled] to preview new gates before toggling them in the
  /// dashboard. 1:1 with Swift `Onelo(featureDefaultStatus:)`.
  final FeatureStatus _defaultStatus;

  /// When true (default), foreground/wake triggers a forced REST resync. When
  /// false the SDK relies solely on the 60 s poll + SSE. 1:1 with Swift
  /// `Onelo(autoLifecycleRefresh:)`.
  final bool _autoLifecycleRefresh;

  // #738: the epoch whose snapshot the server has CONFIRMED (-1 = none). Ready
  // means confirmed for the CURRENT identity, so it resets on every identity change.
  int _confirmedEpoch = -1;
  bool _identityLoaded = false;
  Completer<void>? _readyCompleter;
  // Monotonic load token. Every load() bumps it; an in-flight resolve/disk-read
  // only applies its result while it still owns the latest epoch — so a slow
  // anonymous load can't clobber a newer signed-in load (and vice-versa).
  int _loadEpoch = 0;
  DateTime _lastRefreshAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _lifecycleObserverRegistered = false;
  bool _disposed = false;

  static const _pollInterval = Duration(seconds: 60);
  static const _pingDebounceDelay = Duration(seconds: 1);
  static const _refreshDebounce = Duration(seconds: 1);

  OneloFeatures(
    this._client, {
    OneloMonitor? monitor,
    bool suppressIdentifyWarning = false,
    FlutterSecureStorage? secureStorage,
    OneloEventStream? eventStream,
    FeatureStatus defaultStatus = FeatureStatus.hidden,
    bool autoLifecycleRefresh = true,
  })  : _monitor = monitor,
        _suppressIdentifyWarning = suppressIdentifyWarning,
        _storage = secureStorage ?? const FlutterSecureStorage(),
        _eventStream = eventStream,
        _defaultStatus = defaultStatus,
        _autoLifecycleRefresh = autoLifecycleRefresh {
    _registerLifecycleObserver();
    _registerSseHandlers();
  }

  /// Subscribe to the feature-relevant events on the shared realtime stream.
  /// Keys are disjoint from auth's (`session.revoked` / `legal.consent_required`)
  /// so both modules coexist on ONE connection. Mirrors Swift's SSE handlers.
  void _registerSseHandlers() {
    final stream = _eventStream;
    if (stream == null) return;
    // All three snapshot-shaped events route through _applySseSnapshot, which
    // applies `features` WHEN PRESENT, always advances the version cursor, and
    // signals ready:
    //  • `connected`      — carries a FULL snapshot on every (re)connect (the
    //    backend re-resolves for this connection because we don't send
    //    since_version). Routing it here is load-bearing: a deploy that lands
    //    while the SSE is reconnecting arrives in THIS frame — the old handler
    //    read only config_version and DROPPED the features, then the advanced
    //    cursor made the next poll `up_to_date`, stranding a stale cache.
    //  • `up_to_date`     — version cursor only (no `features`) → no-op apply.
    //  • `features_updated` — a fresh already-personalized snapshot.
    stream.on('connected', _applySseSnapshot);
    stream.on('up_to_date', _applySseSnapshot);
    stream.on('features_updated', _applySseSnapshot);
    // Server asks connected clients to re-announce their slugs (registry warmup).
    stream.on('discovery_requested', (_) => _batchPing());
  }

  /// Apply a realtime `{config_version, features}` snapshot to the live cache,
  /// persist it, and notify. Uses the shared [ResolvedFeature.fromWire] decode so
  /// reason / requiredPlan ride along exactly like /resolve + poll.
  ///
  /// #738: applied only when the connection is bound to the identity Features
  /// is loaded for — a connection that fell back to anonymous (or still serves
  /// the previous user) never overwrites this identity's snapshot. A version-only
  /// frame advances the cursor only for an already confirmed snapshot.
  void _applySseSnapshot(Map<String, dynamic> data) {
    if (!_identityLoaded) return;
    final uid = _userId;
    if (_eventStream?.boundUserId != uid) return;
    final v = data['config_version'];
    final features = data['features'];
    if (features is Map<String, dynamic>) {
      if (v is int) _configVersion = v;
      _cache = features.map(
        (k, val) => MapEntry(k, ResolvedFeature.fromWire(val as Map<String, dynamic>)),
      );
      _applyLimits(data['limits']);
      // ignore: discarded_futures
      _writeDiskCache(uid);
      _confirm(_loadEpoch);
      _safeNotify();
    } else if (_isConfirmed && v is int) {
      _configVersion = v;
    }
  }

  // ── Public API ─────────────────────────────────────────────────────────────

  /// True once the server has confirmed the snapshot for the CURRENT identity
  /// (the restored session at launch, the new user after sign-in or a switch).
  /// Resets on every identity change; a failed resolve does not set it.
  bool get isReady => _identityLoaded && _confirmedEpoch == _loadEpoch;

  bool get _isConfirmed => isReady;

  /// Awaits the confirmed snapshot of the current identity (or [timeout]) so
  /// gated UI renders complete. Follows identity changes while waiting. Never
  /// throws — after the timeout [feature] serves the identity's persisted
  /// snapshot and listeners are notified when the confirmed one lands.
  Future<void> ready({Duration timeout = const Duration(milliseconds: 1500)}) async {
    final deadline = DateTime.now().add(timeout);
    while (!isReady) {
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) return;
      final completer = _readyCompleter ??= Completer<void>();
      try {
        await completer.future.timeout(left);
      } catch (_) {
        return; // timed out — best-effort, matches Swift's ready(timeout:)
      }
    }
  }

  void declare(List<String> names) {
    _discovered.addAll(names);
    _scheduleBatchPing();
  }

  ResolvedFeature feature(String name) {
    final isNew = _discovered.add(name);
    if (isNew) _scheduleBatchPing();
    if (isNew) _monitor?.trackFeatureCall(name);
    final resolved = _cache[name] ?? ResolvedFeature(status: _defaultStatus);
    // Feed flag state to Monitor so errors are enriched with the flags that were
    // live when they happened (matches Swift's recordFlag on every evaluation).
    _monitor?.recordFlag(name, resolved.status.name);
    return resolved;
  }

  /// True only when the feature is on AND usable (enabled/new/beta). Do NOT gate
  /// visibility with this — greyed/coming_soon/upsell return false. Convenience
  /// for `feature(name).isEnabled`.
  bool isEnabled(String name) => feature(name).isEnabled;

  /// The resolved status for [name] (or [FeatureStatus.hidden] if unknown).
  FeatureStatus getStatus(String name) => feature(name).status;

  /// The Plan Limit [name] of the user's plan (e.g. `projects` → 50), or
  /// `null` when the plan has no such limit or no snapshot carried limits yet.
  int? getLimit(String name) => _limits[name];

  /// All Plan Limits of the user's plan. An unmodifiable copy — changing it
  /// throws and never changes the SDK's state.
  Map<String, int> get limits => Map.unmodifiable(_limits);

  void invalidateCache() {
    _cache = {};
    _limits = {};
    _configVersion = 0;
  }

  /// A comparable picture of the current snapshot — the plan-change refresher
  /// (#659) re-checks until it differs.
  String snapshotKey() {
    final names = _cache.keys.toList()..sort();
    return names.map((n) {
      final f = _cache[n]!;
      return '$n|${f.status}|${f.reason}|${f.requiredPlan}|${f.upgradeCta}';
    }).join('\n');
  }

  /// Force a REST snapshot reconcile. Debounced to one call per second unless
  /// [force] is set (for user-initiated "Refresh" buttons / lifecycle resync).
  /// Never throws — the cached state stays valid on failure.
  Future<void> refresh({bool force = false}) async {
    final now = DateTime.now();
    // No identity yet (startup still restoring the session): nothing to resolve.
    if (!_identityLoaded) return;
    if (!force && now.difference(_lastRefreshAt) < _refreshDebounce) return;
    _lastRefreshAt = now;
    await _resolve(_loadEpoch, _userId);
  }

  /// Returns the names of all features whose status is enabled, new, or beta.
  List<String> getActiveFeatures() {
    return _cache.entries
        .where((e) => e.value.isEnabled)
        .map((e) => e.key)
        .toList();
  }

  /// Mint a short-lived (≈60s), feature-scoped module token so a CDN can serve
  /// gated module code only to entitled users. Requires an identified user (via
  /// Onelo Auth or [Onelo.identify]) — throws [OneloFeaturesException]
  /// ([OneloFeaturesErrorKind.notAuthenticated]) otherwise; the backend returns
  /// 403 → [OneloFeaturesErrorKind.notEntitled] when the user's status isn't
  /// enabled/new/beta. Mirrors Swift `moduleToken(for:)`.
  Future<String> moduleToken(String slug) async {
    final uid = _userId;
    if (uid == null) {
      throw const OneloFeaturesException(
        OneloFeaturesErrorKind.notAuthenticated,
        'moduleToken requires an identified user — sign in or call onelo.identify(userId)',
      );
    }
    return _client.moduleToken(slug, userId: uid);
  }

  // ── Internal ───────────────────────────────────────────────────────────────

  /// Load features for [userId] (null = anonymous). [userIdHash] is ignored:
  /// Secure Mode is retired, and the signed-in Onelo user is proven with their
  /// access token automatically (#519).
  Future<void> load(String? userId, {String? userIdHash}) async {
    final epoch = ++_loadEpoch;
    final changed = !_identityLoaded || userId != _userId;
    _identityLoaded = true;
    _userId = userId;
    if (changed) {
      // #738: a new identity starts from ITS persisted snapshot or empty —
      // never the previous identity's — and nothing is confirmed for it yet.
      _cache = {};
      _limits = {};
      _configVersion = 0;
      _safeNotify();
    }
    _confirmedEpoch = -1;
    // Open (or re-target) the realtime stream for this identity so
    // `features_updated` starts flowing. Anonymous-capable, so features-only
    // apps get realtime too; a no-op when auth already started it for this user.
    _eventStream?.ensureStarted(userId: userId);
    _stopPolling();
    await _loadDiskCache(userId, epoch); // instant last-known-good render
    if (epoch != _loadEpoch) return; // superseded by a newer load
    if (_shouldBatchPingOnLoad()) await _batchPing();
    if (epoch != _loadEpoch) return;
    await _resolve(epoch, userId);
    if (epoch != _loadEpoch) return;
    _startPolling();
  }

  void stopPolling() => _stopPolling();

  /// Test-only: run one poll tick now for the current identity.
  @visibleForTesting
  Future<void> pollNowForTesting() => _poll(_loadEpoch, _userId);

  // ── Private ────────────────────────────────────────────────────────────────

  /// Discovery batch-ping gate on load: always in test env (reliable dev
  /// discovery), else a 1% sample on live — for a prod app with thousands of
  /// concurrent launches, always-pinging would DDoS the registry endpoint;
  /// ~1% is plenty for the dashboard "feature alive" signal. Mirrors Swift.
  bool _shouldBatchPingOnLoad() {
    final env = _client.featureEnvironment;
    if (env == 'test' || _client.publishableKey.contains('_test_')) return true;
    return Random().nextInt(100) == 0;
  }

  void _scheduleBatchPing() {
    _pingDebounceTimer?.cancel();
    _pingDebounceTimer = Timer(_pingDebounceDelay, () => _batchPing());
  }

  Future<void> _batchPing() async {
    final names = _discovered.toList();
    if (names.isEmpty) return;
    try {
      await _client.batchPing(names, userId: _userId);
    } catch (e) {
      // Not silent (feedback_no_silent_swallows) — a rejected ping usually means
      // this device isn't authorized for test-env discovery yet. 1:1 with Swift
      // (OneloFeatures.swift:508) + Android (OneloFeatures.kt:383).
      debugPrint('[Onelo] features batch-ping rejected — check Features → Deploy access: $e');
    }
  }

  Future<void> _resolve(int epoch, String? userId) async {
    try {
      // A signed-in identity never takes the anonymous fallback answer (#738):
      // a refused token keeps this identity's snapshot instead.
      final result = await _client.resolveFeatures(
        userId: userId,
        anonymousFallback: userId == null,
      );
      if (epoch != _loadEpoch) return; // a newer load superseded this result
      _cache = result.features;
      if (result.hasLimits) _limits = Map.of(result.limits);
      _configVersion = 0; // /resolve carries no version; the next poll is a full one
      _maybeWarnAnonymous(result);
      _confirm(epoch);
      await _writeDiskCache(userId);
      _safeNotify();
    } catch (_) {
      // Keep the last cache; poll / next refresh catches up. Not confirmed —
      // ready() is bounded by its timeout instead.
    }
  }

  /// The server answered for [epoch]'s identity: mark it confirmed and release
  /// ready() waiters (they re-check, so a superseded epoch keeps them waiting).
  void _confirm(int epoch) {
    if (epoch != _loadEpoch) return;
    _confirmedEpoch = epoch;
    final c = _readyCompleter;
    _readyCompleter = null;
    if (c != null && !c.isCompleted) c.complete();
  }

  /// A `limits` object replaces the whole map (`{}` clears it); an absent or
  /// non-object value keeps the last one.
  void _applyLimits(Object? raw) {
    final limits = FeatureResolveResult.decodeLimits(raw);
    if (limits != null) _limits = limits;
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  /// Logs a one-time warning when the backend reports anonymous mode (no userId)
  /// AND at least one targeted feature was hidden purely because of it. Helps
  /// developers using their own auth system catch missing identify() calls.
  void _maybeWarnAnonymous(FeatureResolveResult result) {
    if (_suppressIdentifyWarning || _anonymousWarningLogged) return;
    if (!result.anonymous || result.targetingMisses <= 0) return;
    _anonymousWarningLogged = true;
    debugPrint(
      '[Onelo] ${result.targetingMisses} feature(s) hidden because no user is identified.\n'
      'If you handle auth yourself, call onelo.identify(userId) after login so per-user/per-plan targeting can apply.\n'
      'If your app is intentionally anonymous, pass suppressIdentifyWarning: true in OneloConfig to silence this.',
    );
  }

  Future<void> _poll(int epoch, String? userId) async {
    try {
      // since_version only for a snapshot the server confirmed for THIS
      // identity (#738) — a persisted or other-identity one asks for a full answer.
      final data = await _client.pollFeatures(
        configVersion: (epoch == _loadEpoch && _isConfirmed) ? _configVersion : 0,
        userId: userId,
        anonymousFallback: userId == null,
      );
      // The identity may have changed while this poll was in flight (sign-out /
      // sign-in / identify). Drop a stale poll's result — otherwise it would
      // clobber the new user's cache AND persist the wrong flags under their
      // disk key. (Timer.cancel only stops future ticks, not an in-flight one.)
      if (epoch != _loadEpoch) return;
      if (data.isEmpty) return;
      final v = data['config_version'];
      // up_to_date short-circuit (server config unchanged since our version) —
      // no `features` payload; just keep the version cursor moving (only ever
      // sent for a confirmed snapshot, see since_version above).
      if (data['up_to_date'] == true) {
        if (v is int && _isConfirmed) _configVersion = v;
      } else {
        final features = data['features'] as Map<String, dynamic>?;
        if (features != null) {
          if (v is int) _configVersion = v;
          _cache = features.map(
            (key, value) => MapEntry(key, ResolvedFeature.fromWire(value as Map<String, dynamic>)),
          );
          _applyLimits(data['limits']);
          _confirm(epoch);
          await _writeDiskCache(userId); // this poll's identity, not live _userId
          _safeNotify();
        }
      }
      if (data['discovery_requested'] == true) await _batchPing();
    } catch (_) {}
  }

  void _startPolling() {
    // Capture the identity + epoch this poll loop belongs to so a tick's result
    // can be dropped if a newer load supersedes it.
    final epoch = _loadEpoch;
    final userId = _userId;
    _pollTimer = Timer.periodic(_pollInterval, (_) => _poll(epoch, userId));
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _pingDebounceTimer?.cancel();
    _pingDebounceTimer = null;
  }

  // ── Disk cache (last-known-good) ─────────────────────────────────────────

  String _cacheKey(String? userId) => 'onelo_features_${_client.publishableKey}_${userId ?? 'anon'}';

  Future<void> _loadDiskCache(String? userId, int epoch) async {
    try {
      final raw = await _storage.read(key: _cacheKey(userId));
      if (raw == null || raw.isEmpty) return;
      final data = jsonDecode(raw) as Map<String, dynamic>;
      if (epoch != _loadEpoch) return; // superseded before we could apply it
      // Not confirmed for this run: render it, but keep the version cursor at 0
      // so the first poll asks for a full answer (#738).
      final features = data['features'] as Map<String, dynamic>?;
      if (features != null) {
        _cache = features.map(
          (k, v) => MapEntry(k, ResolvedFeature.fromWire(v as Map<String, dynamic>)),
        );
        // An entry written before #1387 has no `limits`: start empty.
        _limits = FeatureResolveResult.decodeLimits(data['limits']) ?? {};
        _safeNotify();
      }
    } catch (_) {
      // No storage / corrupt cache → start empty; network resolve fills it in.
    }
  }

  Future<void> _writeDiskCache(String? userId) async {
    try {
      final features = _cache.map((k, v) => MapEntry(k, v.toWire()));
      await _storage.write(
        key: _cacheKey(userId),
        value: jsonEncode({'config_version': _configVersion, 'features': features, 'limits': _limits}),
      );
    } catch (_) {}
  }

  // ── App-lifecycle resync (zombie recovery) ───────────────────────────────

  void _registerLifecycleObserver() {
    if (!_autoLifecycleRefresh) return; // dev opted out — poll + SSE only
    try {
      WidgetsBinding.instance.addObserver(this);
      _lifecycleObserverRegistered = true;
    } catch (_) {
      // No binding (e.g. pure-Dart tests) — skip; refresh() still works manually.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Foreground / device wake — the poll Timer may have been suspended while
      // backgrounded, so force a REST reconcile to catch flags that changed.
      // ignore: discarded_futures
      refresh(force: true);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _stopPolling();
    if (_lifecycleObserverRegistered) {
      try {
        WidgetsBinding.instance.removeObserver(this);
      } catch (_) {}
    }
    super.dispose();
  }
}
