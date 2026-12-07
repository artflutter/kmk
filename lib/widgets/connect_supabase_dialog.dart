import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../state/kumiko_controller.dart';
import '../storage/supabase_connection_service.dart';
import '../storage/supabase_setup_sql.dart';

/// Modal dialog enabling any end-user to connect their own Supabase account via:
/// 1. Personal Access Token (`sbp_...`) auto-discovery through `supabase-proxy`
///    (lists their projects + auto-discovers Project URL & Publishable Key), OR
/// 2. Direct Manual Project URL + Publishable Key fallback (if proxy is paused).
///
/// Also provides one-click SQL setup instructions (`public.kumiko_projects` +
/// `kmk-renders` bucket), rendered-panel PNG upload, and Disconnect/Clear!
class ConnectSupabaseDialog extends StatefulWidget {
  final KumikoController controller;
  const ConnectSupabaseDialog({super.key, required this.controller});

  static Future<void> show(
    BuildContext context,
    KumikoController controller,
  ) {
    return showDialog<void>(
      context: context,
      builder: (_) => ConnectSupabaseDialog(controller: controller),
    );
  }

  @override
  State<ConnectSupabaseDialog> createState() => _ConnectSupabaseDialogState();
}

class _ConnectSupabaseDialogState extends State<ConnectSupabaseDialog> {
  bool _manualMode = false;
  bool _obscurePat = true;
  bool _copyLocalProject = true;
  bool _busy = false;
  String? _errorText;
  String? _infoText;
  bool _suggestManualFallback = false;

  final _patCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();
  final _keyCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();

  List<SupabaseProjectSummary> _projects = const [];
  SupabaseProjectSummary? _selectedProject;
  SupabaseConnectionConfig? _pendingSetupConfig;

  @override
  void initState() {
    super.initState();
    final existing = widget.controller.supabaseConfig;
    if (existing != null) {
      _urlCtrl.text = existing.projectUrl;
      _keyCtrl.text = existing.publishableKey;
      _nameCtrl.text = existing.projectName;
      if (widget.controller.supabaseState ==
          SupabaseConnectionState.needsSetup) {
        _pendingSetupConfig = existing;
      }
    }
  }

  @override
  void dispose() {
    // Wipe PAT from memory on dialog close
    _patCtrl.clear();
    _patCtrl.dispose();
    _urlCtrl.dispose();
    _keyCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _fetchProjects() async {
    setState(() {
      _busy = true;
      _errorText = null;
      _infoText = null;
      _suggestManualFallback = false;
    });
    try {
      final list = await widget.controller.supabaseService
          .fetchProjects(_patCtrl.text);
      if (!mounted) return;
      setState(() {
        _projects = list;
        _selectedProject = list.isNotEmpty ? list.first : null;
        if (list.isEmpty) {
          _infoText =
              'No Supabase projects found on this account. Create a free project at supabase.com first, or enter credentials manually.';
        } else {
          _infoText =
              'Found ${list.length} project${list.length == 1 ? "" : "s"}. Select one below to retrieve its URL and Publishable Key.';
        }
      });
    } on SupabaseConnectionException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorText = e.message;
        _suggestManualFallback =
            e.kind == SupabaseErrorKind.proxyUnreachable ||
                e.kind == SupabaseErrorKind.insufficientPatScope;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorText = 'Could not fetch projects: $e';
        _suggestManualFallback = true;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connectSelectedProject() async {
    final proj = _selectedProject;
    if (proj == null) return;
    setState(() {
      _busy = true;
      _errorText = null;
      _infoText = null;
    });
    try {
      final config = await widget.controller.supabaseService
          .resolveProjectCredentials(
        rawPat: _patCtrl.text,
        projectRef: proj.ref,
        projectName: proj.name,
      );
      // Clear PAT immediately from memory once credentials are discovered!
      _patCtrl.clear();
      await _attemptConnect(config);
    } on SupabaseConnectionException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorText = e.message;
        _suggestManualFallback =
            e.kind == SupabaseErrorKind.proxyUnreachable ||
                e.kind == SupabaseErrorKind.insufficientPatScope;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorText = 'Failed to retrieve API keys: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connectManual() async {
    setState(() {
      _busy = true;
      _errorText = null;
      _infoText = null;
    });
    try {
      final config = SupabaseConnectionService.validateManualCredentials(
        rawUrl: _urlCtrl.text,
        rawKey: _keyCtrl.text,
        projectName: _nameCtrl.text,
      );
      await _attemptConnect(config);
    } on SupabaseConnectionException catch (e) {
      if (!mounted) return;
      setState(() => _errorText = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorText = 'Connection failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _attemptConnect(SupabaseConnectionConfig config) async {
    final res = await widget.controller.connectSupabase(
      config,
      copyCurrentProjectToCloud: _copyLocalProject,
    );
    if (!mounted) return;
    if (res.state == SupabaseConnectionState.ready) {
      setState(() {
        _pendingSetupConfig = null;
        _errorText = null;
        _infoText =
            'Connected to "${config.projectName}" (${config.projectUrl})! Projects and rendered panels now sync with your Supabase account.';
      });
    } else if (res.state == SupabaseConnectionState.needsSetup) {
      setState(() {
        _pendingSetupConfig = config;
        _errorText = null;
        _infoText = res.message;
      });
    } else {
      setState(() {
        _errorText = res.message ?? 'Could not connect to Supabase project.';
      });
    }
  }

  Future<void> _uploadPanelRender() async {
    setState(() {
      _busy = true;
      _errorText = null;
      _infoText = null;
    });
    try {
      final out = await widget.controller.uploadRenderedPanelToSupabase();
      if (!mounted) return;
      setState(() {
        _infoText = 'Rendered panel PNG uploaded to Supabase Storage!\n${out.publicUrl}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorText = 'Upload failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    setState(() {
      _busy = true;
      _errorText = null;
      _infoText = null;
    });
    try {
      _patCtrl.clear();
      await widget.controller.disconnectSupabase();
      if (!mounted) return;
      setState(() {
        _projects = const [];
        _selectedProject = null;
        _pendingSetupConfig = null;
        _urlCtrl.clear();
        _keyCtrl.clear();
        _nameCtrl.clear();
        _infoText =
            'Disconnected and cleared saved Supabase credentials from this browser.';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _copyText(String text, String label) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Copied $label to clipboard'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final connected = ctrl.isSupabaseConnected;
    final activeCfg = ctrl.supabaseConfig;
    final assets = ctrl.currentCloudAssets;

    return Dialog(
      backgroundColor: const Color(0xFF1F1C1A),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620, maxHeight: 740),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1C352D),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(
                      Icons.cloud_done,
                      size: 20,
                      color: Color(0xFF3ECF8E),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Connect Your Supabase Account',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          'Store Kumiko projects, rendered panel PNGs & .3mf files in your own Supabase project (typed SDK v3)',
                          style: TextStyle(
                            fontSize: 11,
                            color: Colors.white.withValues(alpha: 0.65),
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Privacy / Browser-local notice
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFF272320),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(
                              Icons.lock_outline,
                              size: 16,
                              color: Color(0xFFD99B5E),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Credentials remain strictly in your browser (localStorage). Your Personal Access Token (sbp_...) is kept only in memory during project discovery, never stored, and secret keys are stripped server-side.',
                                style: TextStyle(
                                  fontSize: 11,
                                  height: 1.35,
                                  color: Colors.white.withValues(alpha: 0.72),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),

                      if (_errorText != null) ...[
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFF3A2020),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: const Color(0xFFE57373)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _errorText!,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: Color(0xFFFFCDD2),
                                ),
                              ),
                              if (_suggestManualFallback && !_manualMode) ...[
                                const SizedBox(height: 8),
                                FilledButton.tonalIcon(
                                  onPressed: () => setState(() {
                                    _manualMode = true;
                                    _errorText = null;
                                  }),
                                  icon: const Icon(Icons.vpn_key, size: 15),
                                  label: const Text(
                                    'Switch to Manual URL & Publishable Key',
                                    style: TextStyle(fontSize: 12),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],

                      if (_infoText != null) ...[
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1F3328),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: const Color(0xFF3ECF8E)),
                          ),
                          child: SelectableText(
                            _infoText!,
                            style: const TextStyle(
                              fontSize: 12,
                              color: Color(0xFFC8E6C9),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],

                      // -------------------------------------------------------
                      // CONNECTED STATE VIEW
                      // -------------------------------------------------------
                      if (connected && activeCfg != null) ...[
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: const Color(0xFF231F1D),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: const Color(0xFF3ECF8E)
                                  .withValues(alpha: 0.6),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Icon(
                                    Icons.check_circle,
                                    size: 16,
                                    color: Color(0xFF3ECF8E),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Connected: ${activeCfg.projectName}',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 14,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              SelectableText(
                                activeCfg.projectUrl,
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Colors.white60,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  FilledButton.icon(
                                    onPressed: _busy ? null : _uploadPanelRender,
                                    icon: _busy
                                        ? const SizedBox(
                                            width: 14,
                                            height: 14,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                            ),
                                          )
                                        : const Icon(
                                            Icons.cloud_upload,
                                            size: 16,
                                          ),
                                    label: const Text(
                                      'Upload Rendered Panel PNG',
                                      style: TextStyle(fontSize: 12),
                                    ),
                                  ),
                                  if (assets?.hasRenderedPanel == true)
                                    OutlinedButton.icon(
                                      onPressed: () => _copyText(
                                        assets!.renderedPanelUrl!,
                                        'Rendered Panel URL',
                                      ),
                                      icon: const Icon(Icons.link, size: 15),
                                      label: const Text(
                                        'Copy Render URL',
                                        style: TextStyle(fontSize: 12),
                                      ),
                                    ),
                                  OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: const Color(0xFFE57373),
                                    ),
                                    onPressed: _busy ? null : _disconnect,
                                    icon: const Icon(Icons.logout, size: 15),
                                    label: const Text(
                                      'Disconnect / Clear Credentials',
                                      style: TextStyle(fontSize: 12),
                                    ),
                                  ),
                                ],
                              ),
                              if (assets?.hasRenderedPanel == true) ...[
                                const SizedBox(height: 12),
                                Text(
                                  'Latest Cloud Render (${ctrl.project.name}):',
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white70,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: Image.network(
                                    assets!.renderedPanelUrl!,
                                    height: 150,
                                    fit: BoxFit.contain,
                                    errorBuilder: (_, _, _) => SelectableText(
                                      assets.renderedPanelUrl!,
                                      style: const TextStyle(
                                        fontSize: 10,
                                        color: Colors.white54,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ] else ...[
                        // -----------------------------------------------------
                        // ONE-CLICK SQL SETUP VIEW (when table not created yet)
                        // -----------------------------------------------------
                        if (_pendingSetupConfig != null) ...[
                          _buildSchemaSetupCard(_pendingSetupConfig!),
                          const SizedBox(height: 14),
                        ],

                        // Mode Toggle: Auto-Discover via PAT vs Manual URL & Key
                        SegmentedButton<bool>(
                          segments: const [
                            ButtonSegment(
                              value: false,
                              icon: Icon(Icons.auto_awesome, size: 16),
                              label: Text(
                                'Auto-Discover (PAT)',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                            ButtonSegment(
                              value: true,
                              icon: Icon(Icons.vpn_key, size: 16),
                              label: Text(
                                'Manual URL & Key',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                          ],
                          selected: {_manualMode},
                          onSelectionChanged: (s) => setState(() {
                            _manualMode = s.first;
                            _errorText = null;
                          }),
                        ),
                        const SizedBox(height: 14),

                        if (!_manualMode)
                          _buildPatDiscoveryForm()
                        else
                          _buildManualForm(),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPatDiscoveryForm() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                '1. Generate a Personal Access Token (sbp_...)',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
              ),
            ),
            TextButton.icon(
              onPressed: () => _copyText(
                kSupabaseAccessTokensUrl,
                'Supabase Tokens URL',
              ),
              icon: const Icon(Icons.copy, size: 14),
              label: const Text(
                'Copy Tokens URL',
                style: TextStyle(fontSize: 11),
              ),
            ),
          ],
        ),
        SelectableText(
          kSupabaseAccessTokensUrl,
          style: const TextStyle(fontSize: 11, color: Color(0xFF3ECF8E)),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _patCtrl,
                obscureText: _obscurePat,
                decoration: InputDecoration(
                  labelText: 'Personal Access Token (sbp_...)',
                  hintText: 'sbp_xxxxxxxxxxxxxxxxxxxxxxxx',
                  isDense: true,
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscurePat ? Icons.visibility : Icons.visibility_off,
                      size: 18,
                    ),
                    onPressed: () => setState(() => _obscurePat = !_obscurePat),
                  ),
                ),
                onSubmitted: (_) => _busy ? null : _fetchProjects(),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              height: 46,
              child: FilledButton(
                onPressed: _busy ? null : _fetchProjects,
                child: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Fetch Projects'),
              ),
            ),
          ],
        ),
        if (_projects.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Text(
            '2. Select Your Supabase Project',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<SupabaseProjectSummary>(
            initialValue: _selectedProject,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              isDense: true,
              labelText: 'Supabase Project',
            ),
            items: [
              for (final p in _projects)
                DropdownMenuItem(
                  value: p,
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${p.name} (${p.ref})',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        p.isLikelyPaused ? 'PAUSED' : p.region,
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: p.isLikelyPaused
                              ? const Color(0xFFFFB74D)
                              : const Color(0xFF3ECF8E),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            onChanged: (v) => setState(() => _selectedProject = v),
          ),
          if (_selectedProject?.isLikelyPaused == true)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'Warning: This project appears paused due to Free-tier inactivity. Resume it in the Supabase Dashboard before connecting.',
                style: TextStyle(fontSize: 11, color: Color(0xFFFFB74D)),
              ),
            ),
          const SizedBox(height: 8),
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            value: _copyLocalProject,
            onChanged: (v) => setState(() => _copyLocalProject = v ?? true),
            title: const Text(
              'Copy current local project into Supabase on connect',
              style: TextStyle(fontSize: 12),
            ),
          ),
          const SizedBox(height: 6),
          FilledButton.icon(
            onPressed: (_busy || _selectedProject == null)
                ? null
                : _connectSelectedProject,
            icon: const Icon(Icons.cloud_sync),
            label: const Text('Auto-Discover Keys & Connect'),
          ),
        ],
      ],
    );
  }

  Widget _buildManualForm() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Bypass the discovery proxy by pasting your Project URL and Publishable (or legacy anon) Key from Supabase → Project Settings → API Keys.',
          style: TextStyle(
            fontSize: 12,
            color: Colors.white.withValues(alpha: 0.7),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _urlCtrl,
          decoration: const InputDecoration(
            labelText: 'Project URL',
            hintText: 'https://abcdefghijklmnop.supabase.co',
            isDense: true,
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _keyCtrl,
          decoration: const InputDecoration(
            labelText: 'Publishable Key (sb_publishable_...) or legacy anon key',
            hintText: 'sb_publishable_...',
            isDense: true,
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _nameCtrl,
          decoration: const InputDecoration(
            labelText: 'Project Label (optional)',
            hintText: 'My Kumiko Cloud',
            isDense: true,
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        CheckboxListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          value: _copyLocalProject,
          onChanged: (v) => setState(() => _copyLocalProject = v ?? true),
          title: const Text(
            'Copy current local project into Supabase on connect',
            style: TextStyle(fontSize: 12),
          ),
        ),
        const SizedBox(height: 6),
        FilledButton.icon(
          onPressed: _busy ? null : _connectManual,
          icon: const Icon(Icons.link),
          label: const Text('Connect Directly'),
        ),
      ],
    );
  }

  Widget _buildSchemaSetupCard(SupabaseConnectionConfig cfg) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF28231D),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFD99B5E)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Icon(Icons.build_circle, size: 17, color: Color(0xFFD99B5E)),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'One-Time SQL Setup Required on Your Project',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Copy this SQL, run it once in your Supabase SQL Editor (${cfg.sqlEditorUrl}), then click Verify & Connect:',
            style: const TextStyle(fontSize: 11, color: Colors.white70),
          ),
          const SizedBox(height: 8),
          Container(
            height: 130,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: const Color(0xFF141211),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: Colors.white12),
            ),
            child: const SingleChildScrollView(
              child: SelectableText(
                kKumikoSupabaseSetupSql,
                style: TextStyle(fontFamily: 'monospace', fontSize: 10),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                onPressed: () => _copyText(kKumikoSupabaseSetupSql, 'Setup SQL'),
                icon: const Icon(Icons.copy, size: 14),
                label: const Text('Copy SQL', style: TextStyle(fontSize: 12)),
              ),
              OutlinedButton.icon(
                onPressed: () =>
                    _copyText(cfg.sqlEditorUrl, 'SQL Editor URL'),
                icon: const Icon(Icons.open_in_new, size: 14),
                label: const Text(
                  'Copy SQL Editor Link',
                  style: TextStyle(fontSize: 12),
                ),
              ),
              FilledButton.icon(
                onPressed: _busy ? null : () => _attemptConnect(cfg),
                icon: const Icon(Icons.refresh, size: 15),
                label: const Text(
                  'Verify & Connect',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
