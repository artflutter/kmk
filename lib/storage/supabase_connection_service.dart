// ignore_for_file: experimental_member_use

import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase/supabase.dart';
import '../supabase_schema.g.dart';
import 'supabase_setup_sql.dart';

enum SupabaseConnectionState {
  disconnected,
  connecting,
  needsSetup,
  ready,
  unavailable,
}

enum SupabaseErrorKind {
  invalidPat,
  insufficientPatScope,
  proxyUnreachable,
  targetPausedOrUnreachable,
  schemaMissing,
  invalidCredentials,
  other,
}

class SupabaseConnectionException implements Exception {
  final SupabaseErrorKind kind;
  final String message;
  final int? statusCode;

  const SupabaseConnectionException({
    required this.kind,
    required this.message,
    this.statusCode,
  });

  @override
  String toString() => message;
}

class SupabaseProjectSummary {
  final String ref;
  final String name;
  final String region;
  final String status;

  const SupabaseProjectSummary({
    required this.ref,
    required this.name,
    required this.region,
    required this.status,
  });

  bool get isLikelyPaused =>
      status.toUpperCase().contains('INACTIVE') ||
      status.toUpperCase().contains('PAUSED');

  factory SupabaseProjectSummary.fromJson(Map<String, dynamic> json) {
    final ref = (json['ref'] ?? json['id'] ?? '').toString();
    return SupabaseProjectSummary(
      ref: ref,
      name: (json['name'] ?? ref).toString(),
      region: (json['region'] ?? '').toString(),
      status: (json['status'] ?? 'UNKNOWN').toString(),
    );
  }
}

class SupabaseConnectionConfig {
  final String projectUrl;
  final String publishableKey;
  final String projectRef;
  final String projectName;
  final DateTime connectedAt;

  const SupabaseConnectionConfig({
    required this.projectUrl,
    required this.publishableKey,
    required this.projectRef,
    required this.projectName,
    required this.connectedAt,
  });

  String get sqlEditorUrl => projectRef.isNotEmpty
      ? 'https://supabase.com/dashboard/project/$projectRef/sql/new'
      : 'https://supabase.com/dashboard';

  Map<String, dynamic> toJson() => {
        'projectUrl': projectUrl,
        'publishableKey': publishableKey,
        'projectRef': projectRef,
        'projectName': projectName,
        'connectedAt': connectedAt.toUtc().toIso8601String(),
      };

  static SupabaseConnectionConfig? fromJson(Map<String, dynamic> json) {
    final url = (json['projectUrl'] as String?)?.trim() ?? '';
    final key = (json['publishableKey'] as String?)?.trim() ?? '';
    if (url.isEmpty || key.isEmpty) return null;
    return SupabaseConnectionConfig(
      projectUrl: url,
      publishableKey: key,
      projectRef: (json['projectRef'] as String?)?.trim() ?? '',
      projectName: (json['projectName'] as String?)?.trim() ?? url,
      connectedAt: DateTime.tryParse(json['connectedAt'] as String? ?? '') ??
          DateTime.now().toUtc(),
    );
  }
}

/// Manages end-user Supabase account discovery (via our CORS-safe `supabase-proxy`
/// Edge Function), manual URL+Key fallback, schema readiness probing, and
/// browser-local credential persistence (never persisting the `sbp_...` PAT!).
class SupabaseConnectionService {
  static const _prefsConfigKey = 'kmk_supabase_v1_connection';

  final String proxyBaseUrl;
  final http.Client _http;
  final bool _ownsHttp;
  final SupabaseClient Function(String url, String key) _clientFactory;

  SupabaseConnectionService({
    this.proxyBaseUrl = kSupabaseProxyBaseUrl,
    http.Client? httpClient,
    SupabaseClient Function(String url, String key)? clientFactory,
  })  : _http = httpClient ?? http.Client(),
        _ownsHttp = httpClient == null,
        _clientFactory = clientFactory ?? _defaultClientFactory;

  static SupabaseClient _defaultClientFactory(String url, String key) =>
      SupabaseClient(
        url,
        key,
        requestTimeout: const Duration(seconds: 18),
      );

  SupabaseClient createClient(SupabaseConnectionConfig config) =>
      _clientFactory(config.projectUrl, config.publishableKey);

  // ---------------------------------------------------------------------------
  // 1. PAT Discovery via supabase-proxy Edge Function
  // ---------------------------------------------------------------------------

  Future<List<SupabaseProjectSummary>> fetchProjects(String rawPat) async {
    final pat = rawPat.trim();
    if (!pat.startsWith('sbp_') || pat.length < 16) {
      throw const SupabaseConnectionException(
        kind: SupabaseErrorKind.invalidPat,
        message:
            'Invalid Personal Access Token format. Supabase tokens start with "sbp_".',
      );
    }

    final uri = Uri.parse('$proxyBaseUrl/v1/projects');
    final resp = await _proxyGet(uri, pat);

    if (resp.statusCode == 401) {
      throw const SupabaseConnectionException(
        kind: SupabaseErrorKind.invalidPat,
        statusCode: 401,
        message:
            'Invalid or expired Personal Access Token (401). Please generate a fresh sbp_... token in Supabase Account Settings.',
      );
    }
    if (resp.statusCode == 403) {
      throw const SupabaseConnectionException(
        kind: SupabaseErrorKind.insufficientPatScope,
        statusCode: 403,
        message:
            'Token does not have permission to list projects (403). You can create a token with project read access or enter your Project URL & Publishable Key manually.',
      );
    }
    if (resp.statusCode == 502 ||
        resp.statusCode == 503 ||
        resp.statusCode == 504 ||
        resp.statusCode == 540) {
      throw SupabaseConnectionException(
        kind: SupabaseErrorKind.proxyUnreachable,
        statusCode: resp.statusCode,
        message:
            'The discovery proxy is temporarily unavailable (HTTP ${resp.statusCode}). Use Manual URL & Key entry below to connect directly.',
      );
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw SupabaseConnectionException(
        kind: SupabaseErrorKind.other,
        statusCode: resp.statusCode,
        message: 'Failed to fetch Supabase projects (HTTP ${resp.statusCode}).',
      );
    }

    try {
      final decoded = jsonDecode(resp.body);
      if (decoded is! List) {
        throw const FormatException('Expected project list array');
      }
      final projects = <SupabaseProjectSummary>[
        for (final item in decoded)
          if (item is Map<String, dynamic>)
            SupabaseProjectSummary.fromJson(item),
      ];
      projects.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      return projects;
    } catch (e) {
      throw SupabaseConnectionException(
        kind: SupabaseErrorKind.other,
        message: 'Unexpected response while reading Supabase projects: $e',
      );
    }
  }

  Future<SupabaseConnectionConfig> resolveProjectCredentials({
    required String rawPat,
    required String projectRef,
    String? projectName,
  }) async {
    final pat = rawPat.trim();
    final ref = projectRef.trim().toLowerCase();
    if (!RegExp(r'^[a-z0-9]{10,30}$').hasMatch(ref)) {
      throw const SupabaseConnectionException(
        kind: SupabaseErrorKind.invalidCredentials,
        message: 'Invalid Supabase project reference.',
      );
    }

    final uri = Uri.parse('$proxyBaseUrl/v1/projects/$ref/api-keys?reveal=true');
    final resp = await _proxyGet(uri, pat);

    if (resp.statusCode == 401) {
      throw const SupabaseConnectionException(
        kind: SupabaseErrorKind.invalidPat,
        statusCode: 401,
        message: 'Your Personal Access Token is invalid or expired (401).',
      );
    }
    if (resp.statusCode == 403) {
      throw const SupabaseConnectionException(
        kind: SupabaseErrorKind.insufficientPatScope,
        statusCode: 403,
        message:
            'Your token cannot reveal API keys (403). Switch to Manual URL & Key entry and paste your Publishable Key from Project Settings → API Keys.',
      );
    }
    if (resp.statusCode == 502 ||
        resp.statusCode == 503 ||
        resp.statusCode == 504 ||
        resp.statusCode == 540) {
      throw SupabaseConnectionException(
        kind: SupabaseErrorKind.proxyUnreachable,
        statusCode: resp.statusCode,
        message:
            'The discovery proxy is temporarily unreachable (HTTP ${resp.statusCode}). Use Manual URL & Key entry to connect directly.',
      );
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw SupabaseConnectionException(
        kind: SupabaseErrorKind.other,
        statusCode: resp.statusCode,
        message:
            'Could not retrieve API keys for project "$ref" (HTTP ${resp.statusCode}).',
      );
    }

    final dynamic decoded;
    try {
      decoded = jsonDecode(resp.body);
    } catch (e) {
      throw SupabaseConnectionException(
        kind: SupabaseErrorKind.other,
        message: 'Malformed API key response: $e',
      );
    }

    final key = extractSafePublishableKey(decoded);
    if (key == null) {
      throw const SupabaseConnectionException(
        kind: SupabaseErrorKind.invalidCredentials,
        message:
            'No publishable or anon client key was returned for this project. Ensure a Publishable Key exists in Project Settings → API Keys, or enter it manually.',
      );
    }

    return SupabaseConnectionConfig(
      projectUrl: 'https://$ref.supabase.co',
      publishableKey: key,
      projectRef: ref,
      projectName: (projectName != null && projectName.trim().isNotEmpty)
          ? projectName.trim()
          : ref,
      connectedAt: DateTime.now().toUtc(),
    );
  }

  /// Resolves ONLY a safe client-side public key (`sb_publishable_...` preferred,
  /// or verified legacy `anon` JWT with decoded `role == 'anon'`).
  /// Unconditionally rejects secret / service_role / masked keys.
  static String? extractSafePublishableKey(dynamic rawKeys) {
    if (rawKeys is! List) return null;

    String? legacyAnon;

    for (final item in rawKeys) {
      if (item is! Map) continue;
      final apiKey = (item['api_key'] as String?)?.trim() ?? '';
      if (apiKey.isEmpty || apiKey.contains('...')) continue;
      final type = (item['type'] as String?)?.toLowerCase() ?? '';
      final name = (item['name'] as String?)?.toLowerCase() ?? '';
      final id = (item['id'] as String?)?.toLowerCase() ?? '';

      if (isPrivilegedKey(apiKey, type: type, name: name)) continue;

      // 1. Prefer modern publishable key
      if (apiKey.startsWith('sb_publishable_') &&
          (type.isEmpty || type == 'publishable')) {
        return apiKey;
      }

      // 2. Verified legacy anon JWT key
      if ((name == 'anon' || id == 'anon') && apiKey.startsWith('eyJ')) {
        final role = decodeJwtRole(apiKey);
        if (role == 'anon') {
          legacyAnon ??= apiKey;
        }
      }
    }

    return legacyAnon;
  }

  static bool isPrivilegedKey(
    String key, {
    String type = '',
    String name = '',
  }) {
    final k = key.trim();
    final t = type.toLowerCase();
    final n = name.toLowerCase();
    if (k.startsWith('sb_secret_') ||
        t == 'secret' ||
        n.contains('service_role') ||
        n.contains('secret')) {
      return true;
    }
    if (k.startsWith('eyJ')) {
      final role = decodeJwtRole(k);
      if (role != null && role != 'anon') return true;
    }
    return false;
  }

  static String? decodeJwtRole(String token) {
    final parts = token.split('.');
    if (parts.length != 3) return null;
    try {
      final normalized = base64Url.normalize(parts[1]);
      final decoded = jsonDecode(utf8.decode(base64Url.decode(normalized)));
      if (decoded is Map && decoded['role'] is String) {
        return decoded['role'] as String;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // 2. Manual URL + Key Validation (Fallback if Proxy is Paused / Offline)
  // ---------------------------------------------------------------------------

  static SupabaseConnectionConfig validateManualCredentials({
    required String rawUrl,
    required String rawKey,
    String? projectName,
  }) {
    final trimmedUrl = rawUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final trimmedKey = rawKey.trim();

    final uri = Uri.tryParse(trimmedUrl);
    if (uri == null || !uri.hasAuthority) {
      throw const SupabaseConnectionException(
        kind: SupabaseErrorKind.invalidCredentials,
        message: 'Enter a valid Supabase Project URL (e.g. https://<ref>.supabase.co).',
      );
    }
    final isLocalhost =
        uri.host == 'localhost' || uri.host == '127.0.0.1';
    if (uri.scheme != 'https' && !(uri.scheme == 'http' && isLocalhost)) {
      throw const SupabaseConnectionException(
        kind: SupabaseErrorKind.invalidCredentials,
        message: 'Project URL must use HTTPS (or http://localhost for local dev).',
      );
    }

    if (trimmedKey.length < 20) {
      throw const SupabaseConnectionException(
        kind: SupabaseErrorKind.invalidCredentials,
        message: 'Enter a valid Supabase Publishable Key (sb_publishable_...) or legacy anon key.',
      );
    }
    if (isPrivilegedKey(trimmedKey)) {
      throw const SupabaseConnectionException(
        kind: SupabaseErrorKind.invalidCredentials,
        message:
            'Secret / service_role keys must NEVER be used in a browser app. Please paste your Publishable Key (sb_publishable_...) or legacy anon key instead.',
      );
    }

    var inferredRef = '';
    final hostMatch = RegExp(r'^([a-z0-9]{10,30})\.supabase\.co$')
        .firstMatch(uri.host.toLowerCase());
    if (hostMatch != null) {
      inferredRef = hostMatch.group(1)!;
    }

    return SupabaseConnectionConfig(
      projectUrl: trimmedUrl,
      publishableKey: trimmedKey,
      projectRef: inferredRef,
      projectName: (projectName != null && projectName.trim().isNotEmpty)
          ? projectName.trim()
          : (inferredRef.isNotEmpty ? inferredRef : uri.host),
      connectedAt: DateTime.now().toUtc(),
    );
  }

  // ---------------------------------------------------------------------------
  // 3. Target Project Connectivity & Schema Readiness Probe (Typed v3 API)
  // ---------------------------------------------------------------------------

  Future<({SupabaseConnectionState state, String? message})> probeTargetProject(
    SupabaseClient client,
  ) async {
    try {
      // Typed v3 table query probe against `public.kumiko_projects`
      await client.table(KumikoProjects.table).select().limit(1);
      return (state: SupabaseConnectionState.ready, message: null);
    } on SupabaseException catch (e) {
      final code = e.errorCode ?? '';
      final status = e is SupabaseApiException ? e.statusCode : null;

      if (code == 'PGRST205' ||
          code == '42P01' ||
          code == 'PGRST204' ||
          code == '42703') {
        return (
          state: SupabaseConnectionState.needsSetup,
          message:
              'Connected to your Supabase project, but table "public.kumiko_projects" is not set up yet (code: $code). Run the one-click SQL setup script below, then click Verify & Connect.',
        );
      }

      if (status == 401 || status == 403) {
        return (
          state: SupabaseConnectionState.unavailable,
          message:
              'Your Supabase project rejected this API key (HTTP $status). Check that the Publishable/Anon key is active and RLS policies allow access.',
        );
      }

      if (e is SupabaseTransportException ||
          status == 540 ||
          status == 503 ||
          status == 502 ||
          status == 504) {
        return (
          state: SupabaseConnectionState.unavailable,
          message:
              'Could not reach your Supabase project${status != null ? " (HTTP $status)" : ""}. Free-tier Supabase projects auto-pause after 7 days of inactivity — open your Supabase Dashboard to resume it.',
        );
      }

      return (
        state: SupabaseConnectionState.unavailable,
        message: 'Supabase error: ${e.message}',
      );
    } catch (e) {
      return (
        state: SupabaseConnectionState.unavailable,
        message:
            'Network error connecting to your Supabase project (it may be paused or offline): $e',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // 4. Local Browser Persistence (Versioned Namespace; Never Stores PAT!)
  // ---------------------------------------------------------------------------

  Future<void> saveConnection(SupabaseConnectionConfig config) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsConfigKey, jsonEncode(config.toJson()));
  }

  Future<SupabaseConnectionConfig?> loadSavedConnection() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsConfigKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final cfg = SupabaseConnectionConfig.fromJson(decoded);
      if (cfg == null || isPrivilegedKey(cfg.publishableKey)) {
        await prefs.remove(_prefsConfigKey);
        return null;
      }
      return cfg;
    } catch (_) {
      return null;
    }
  }

  Future<void> clearConnection() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsConfigKey);
  }

  Future<http.Response> _proxyGet(Uri uri, String pat) async {
    try {
      return await _http
          .get(
            uri,
            headers: {
              'x-supabase-pat': pat,
              'Accept': 'application/json',
            },
          )
          .timeout(const Duration(seconds: 18));
    } on TimeoutException {
      throw const SupabaseConnectionException(
        kind: SupabaseErrorKind.proxyUnreachable,
        message:
            'Discovery proxy timed out. It may be waking up or paused — retry in a moment or switch to Manual URL & Key entry.',
      );
    } catch (_) {
      throw const SupabaseConnectionException(
        kind: SupabaseErrorKind.proxyUnreachable,
        message:
            'Could not reach the Supabase discovery proxy (it may be paused due to Free-tier inactivity). Use Manual URL & Key entry below to connect directly.',
      );
    }
  }

  void dispose() {
    if (_ownsHttp) _http.close();
  }
}
