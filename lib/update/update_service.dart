import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../util/open_url.dart';

/// Built-in GitHub accelerators. All accept the full-URL prefix form
/// (`<prefix>https://github.com/...` / `<prefix>https://api.github.com/...`),
/// so the same prefix rewrites both the release API and the APK asset URL.
class UpdateProxyPreset {
  const UpdateProxyPreset(this.id, this.label, this.prefix);

  final String id;
  final String label;
  final String prefix;
}

const updateProxyPresets = [
  UpdateProxyPreset('gh-proxy', 'gh-proxy.com', 'https://gh-proxy.com/'),
  UpdateProxyPreset('gh-proxy-org', 'gh-proxy.org', 'https://gh-proxy.org/'),
  UpdateProxyPreset('ghfast', 'ghfast.top', 'https://ghfast.top/'),
  UpdateProxyPreset('ghproxy', 'ghproxy.net', 'https://ghproxy.net/'),
  UpdateProxyPreset('gh-llkk', 'gh.llkk.cc', 'https://gh.llkk.cc/'),
];

const updateProxyAuto = 'auto';
const updateProxyDirect = 'direct';
const updateProxyCustom = 'custom';

/// Persisted update proxy choice. [id] is `auto`, `direct`, `custom`, or a
/// preset id; [customPrefix] holds the user's normalized accelerator base.
class UpdateProxySetting {
  const UpdateProxySetting(this.id, this.customPrefix);

  final String id;
  final String? customPrefix;

  String? get prefix => switch (id) {
        updateProxyDirect => null,
        updateProxyCustom => normalizeProxyPrefix(customPrefix),
        _ => _presetPrefix(id),
      };

  String label(String autoLabel, String directLabel) => switch (id) {
        updateProxyAuto => autoLabel,
        updateProxyDirect => directLabel,
        updateProxyCustom => Uri.tryParse(customPrefix ?? '')?.host ?? id,
        _ => updateProxyPresets
                .where((p) => p.id == id)
                .map((p) => p.label)
                .firstOrNull ??
            id,
      };
}

String? _presetPrefix(String id) {
  for (final p in updateProxyPresets) {
    if (p.id == id) return p.prefix;
  }
  return null;
}

/// Normalizes a user-entered proxy base to `<scheme>://<host>[:port]/[path/]`
/// so appending the original URL produces a valid accelerator link. Also
/// accepts the common `https://gh-proxy.com/https://` template form.
/// Returns null for blank, malformed, credentialed, or query-bearing input.
String? normalizeProxyPrefix(String? raw) {
  if (raw == null) return null;
  var s = raw.trim();
  if (s.isEmpty) return null;
  if (!s.contains('://')) s = 'https://$s';
  s = s.replaceFirst(RegExp(r'/(?:https?://)/?$'), '/');
  final uri = Uri.tryParse(s);
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  var path = uri.path;
  if (!path.endsWith('/')) path += '/';
  return '${uri.scheme}://${uri.authority}$path';
}

/// Prefixes a GitHub URL with the chosen accelerator; a null/invalid
/// prefix leaves the URL untouched.
String applyUpdateProxy(String url, String? prefix) {
  final p = normalizeProxyPrefix(prefix);
  return p == null ? url : '$p$url';
}

final updateProxyProvider =
    NotifierProvider<UpdateProxyController, UpdateProxySetting>(
        UpdateProxyController.new);

class UpdateProxyController extends Notifier<UpdateProxySetting> {
  static const _keyId = 'update_proxy';
  static const _keyCustom = 'update_proxy_custom';

  @override
  UpdateProxySetting build() {
    _load();
    return const UpdateProxySetting(updateProxyAuto, null);
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!ref.mounted) return;
    state = UpdateProxySetting(
      prefs.getString(_keyId) ?? updateProxyAuto,
      prefs.getString(_keyCustom),
    );
  }

  /// Persists a selection. Returns false when `custom` has no valid prefix.
  Future<bool> select(String id, {String? customPrefix}) async {
    final custom = normalizeProxyPrefix(customPrefix);
    if (id == updateProxyCustom && custom == null) return false;

    final next = UpdateProxySetting(id, custom ?? state.customPrefix);
    state = next;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyId, id);
    if (custom != null) await prefs.setString(_keyCustom, custom);
    return true;
  }
}

final updateServiceProvider =
    Provider<UpdateService>((ref) => UpdateService(ref.watch(updateProxyProvider)));

/// In-app update check (ticket 12): compares the running version against
/// the latest GitHub Release (the same release the CI pipeline publishes
/// to) and hands the APK download to the system browser, whose package
/// installer completes the flow.
///
/// Uses its own bare Dio — the update host (and any third-party GitHub
/// accelerator) is a different trust domain from the gateway: no session
/// cookie should leak there, and its 401s must not trigger the global
/// re-login side effect.
///
/// The release API and APK URL both go through the selected proxy; in
/// [updateProxyAuto] mode proxy candidates are tried in order with short
/// timeouts and the first working one is remembered for the session.
class UpdateService {
  UpdateService(this.setting, {Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 4),
              receiveTimeout: const Duration(seconds: 6),
              headers: {'accept': 'application/vnd.github+json'},
            ));

  final UpdateProxySetting setting;
  final Dio _dio;

  /// Working proxy found in auto mode, reused on subsequent checks.
  String? _autoWorkingPrefix;

  /// Default: GitHub latest release API. Kept in one place alongside the
  /// CI workflow's publish target; change here when the repo moves.
  static const checkUrl =
      'https://api.github.com/repos/Fluctio-ai/fluctio-android/releases/latest';

  Future<UpdateInfo?> check({String? currentVersion}) async {
    final selected = setting.prefix;
    final apiCandidates = <String?>[
      if (setting.id == updateProxyAuto) ...[
        if (_autoWorkingPrefix != null) _autoWorkingPrefix,
        if (normalizeProxyPrefix(setting.customPrefix) != null)
          normalizeProxyPrefix(setting.customPrefix),
        ...updateProxyPresets.map((p) => p.prefix),
        null, // last resort: official GitHub API
      ] else ...[
        selected,
        if (selected != null) null, // some proxies don't cover api.github.com
      ],
    ];
    final seen = <String?>{};
    final candidates = apiCandidates.where((c) => seen.add(c)).toList();

    final version = currentVersion ?? (await PackageInfo.fromPlatform()).version;
    Object? lastError;
    for (final apiPrefix in candidates) {
      try {
        final res = await _dio.get(applyUpdateProxy(checkUrl, apiPrefix));
        final info = _parseRelease(res.data, version, apiPrefix);
        if (info != null) {
          if (setting.id == updateProxyAuto) _autoWorkingPrefix = apiPrefix;
          return info;
        }
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError != null) throw lastError;
    return null;
  }

  UpdateInfo? _parseRelease(Object? data, String current, String? apiPrefix) {
    if (data is! Map) return null;
    final tag = '${data['tag_name'] ?? ''}';
    if (!tag.startsWith('v')) return null;
    final remote = tag.substring(1);
    if (_versionCompare(remote, current) <= 0) return null;
    // First .apk asset is the CI artifact (fluctio.apk).
    String? apkUrl;
    final assets = data['assets'];
    if (assets is List) {
      for (final a in assets) {
        if (a is Map && '${a['name']}'.endsWith('.apk')) {
          apkUrl = '${a['browser_download_url']}';
          break;
        }
      }
    }
    // Auto mode uses the proxy that just answered; an explicit choice keeps
    // its proxy for the APK even when the API had to fall back to direct.
    final downloadPrefix =
        setting.id == updateProxyAuto ? apiPrefix : setting.prefix;
    return UpdateInfo(
      tag: tag,
      current: current,
      apkUrl: apkUrl == null ? null : applyUpdateProxy(apkUrl, downloadPrefix),
      notes: '${data['body'] ?? ''}',
      proxyLabel: downloadPrefix == null ? null : _proxyLabel(downloadPrefix),
    );
  }

  static String? _proxyLabel(String? prefix) {
    if (prefix == null) return null;
    for (final p in updateProxyPresets) {
      if (p.prefix == prefix) return p.label;
    }
    return Uri.tryParse(prefix)?.host;
  }

  /// Opens the (already proxied) browser download — system package
  /// installer takes over, avoiding FileProvider/READ_EXTERNAL complexity
  /// for the v1 flow.
  Future<void> openDownload(String url) => openExternalUrl(url);

  int _versionCompare(String a, String b) {
    final pa = a.split('.').map(int.tryParse).toList();
    final pb = b.split('.').map(int.tryParse).toList();
    for (var i = 0; i < 3; i++) {
      final da = i < pa.length ? (pa[i] ?? 0) : 0;
      final db = i < pb.length ? (pb[i] ?? 0) : 0;
      if (da != db) return da.compareTo(db);
    }
    return 0;
  }
}

class UpdateInfo {
  const UpdateInfo({
    required this.tag,
    required this.current,
    this.apkUrl,
    this.notes = '',
    this.proxyLabel,
  });

  final String tag;
  final String current;
  final String? apkUrl;
  final String notes;
  final String? proxyLabel;
}
