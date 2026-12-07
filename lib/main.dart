import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'screens/assembly_screen.dart';
import 'screens/designer_screen.dart';
import 'screens/export_screen.dart';
import 'screens/setup_screen.dart';
import 'state/kumiko_controller.dart';
import 'widgets/connect_supabase_dialog.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const KumikoDesignerApp());
}

class KumikoDesignerApp extends StatelessWidget {
  final KumikoController? controller;
  const KumikoDesignerApp({super.key, this.controller});

  @override
  Widget build(BuildContext context) {
    final baseTheme = ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFFC88D55),
        brightness: Brightness.dark,
        surface: const Color(0xFF1A1715),
      ),
      scaffoldBackgroundColor: const Color(0xFF181513),
      dividerColor: const Color(0xFF332D29),
    );

    return MaterialApp(
      title: 'Kumiko Studio — 3D Printable Panel Designer',
      debugShowCheckedModeBanner: false,
      theme: baseTheme,
      home: KumikoHomeShell(controller: controller),
    );
  }
}

class KumikoHomeShell extends StatefulWidget {
  final KumikoController? controller;
  const KumikoHomeShell({super.key, this.controller});

  @override
  State<KumikoHomeShell> createState() => _KumikoHomeShellState();
}

class _KumikoHomeShellState extends State<KumikoHomeShell> {
  late final KumikoController _controller;
  late final bool _ownsController;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? KumikoController();
    _controller.addListener(_onChanged);
    if (!_controller.isInitialized) {
      _controller.initialize();
    }
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller.removeListener(_onChanged);
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  Future<void> _showNewProjectDialog() async {
    final nameCtrl = TextEditingController(text: 'New Kumiko Panel');
    final created = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New Kumiko Project'),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Project Name',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(nameCtrl.text),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    nameCtrl.dispose();
    if (created != null && created.trim().isNotEmpty) {
      await _controller.createNewProject(name: created);
      _controller.setWorkflowStep(AppWorkflowStep.setup);
    }
  }

  Future<void> _showRenameDialog() async {
    final nameCtrl = TextEditingController(text: _controller.project.name);
    final renamed = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename Project'),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Project Name',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(nameCtrl.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    nameCtrl.dispose();
    if (renamed != null && renamed.trim().isNotEmpty) {
      await _controller.renameProject(renamed);
    }
  }

  Future<void> _importJsonProject() async {
    final picked = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (picked == null) return;
    try {
      final bytes = await picked.readAsBytes();
      await _controller.importProjectJson(utf8.decode(bytes));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Imported "${_controller.project.name}"')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to import project: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = _controller;
    final wide = MediaQuery.of(context).size.width >= 820;

    return Scaffold(
      drawer: _buildProjectsDrawer(ctrl),
      appBar: AppBar(
        backgroundColor: const Color(0xFF211D1B),
        elevation: 0,
        titleSpacing: 8,
        title: Row(
          children: [
            const Icon(Icons.hexagon_outlined, color: Color(0xFFD99B5E)),
            const SizedBox(width: 8),
            InkWell(
              onTap: _showRenameDialog,
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: wide ? 220 : 130),
                      child: Text(
                        ctrl.project.name,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Icon(Icons.edit, size: 14, color: Colors.white54),
                  ],
                ),
              ),
            ),
            if (wide) ...[
              const SizedBox(width: 16),
              Expanded(
                child: Center(
                  child: SegmentedButton<AppWorkflowStep>(
                    showSelectedIcon: false,
                    segments: [
                      for (final step in AppWorkflowStep.values)
                        ButtonSegment(
                          value: step,
                          label: Text(
                            step.label,
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                    ],
                    selected: {ctrl.currentStep},
                    onSelectionChanged: (s) => ctrl.setWorkflowStep(s.first),
                  ),
                ),
              ),
            ],
          ],
        ),
        actions: [
          if (ctrl.isSaving)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: Center(
                child: Text(
                  'Saving...',
                  style: TextStyle(fontSize: 11, color: Colors.white54),
                ),
              ),
            )
          else if (ctrl.lastSavedAt != null && wide)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.cloud_done_outlined,
                      size: 15,
                      color: Color(0xFF81C784),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Saved',
                      style: TextStyle(
                        fontSize: 11,
                        color: Colors.white.withValues(alpha: 0.65),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          IconButton(
            tooltip: ctrl.isSupabaseConnected
                ? 'Supabase Cloud (${ctrl.supabaseConfig?.projectName ?? "Connected"})'
                : 'Connect Supabase Cloud Storage',
            icon: Icon(
              ctrl.isSupabaseConnected
                  ? Icons.cloud_done
                  : Icons.cloud_outlined,
              color: ctrl.isSupabaseConnected
                  ? const Color(0xFF3ECF8E)
                  : Colors.white70,
            ),
            onPressed: () => ConnectSupabaseDialog.show(context, ctrl),
          ),
          IconButton(
            tooltip: 'New Project',
            icon: const Icon(Icons.add_box_outlined),
            onPressed: _showNewProjectDialog,
          ),
          const SizedBox(width: 4),
        ],
        bottom: wide
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(48),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: SegmentedButton<AppWorkflowStep>(
                    showSelectedIcon: false,
                    segments: [
                      for (final step in AppWorkflowStep.values)
                        ButtonSegment(
                          value: step,
                          label: Text(
                            step.label,
                            style: const TextStyle(fontSize: 11),
                          ),
                        ),
                    ],
                    selected: {ctrl.currentStep},
                    onSelectionChanged: (s) => ctrl.setWorkflowStep(s.first),
                  ),
                ),
              ),
      ),
      body: !ctrl.isInitialized
          ? const Center(child: CircularProgressIndicator())
          : switch (ctrl.currentStep) {
              AppWorkflowStep.setup => SetupScreen(controller: ctrl),
              AppWorkflowStep.design => DesignerScreen(controller: ctrl),
              AppWorkflowStep.export3mf => ExportScreen(controller: ctrl),
              AppWorkflowStep.assembly => AssemblyScreen(controller: ctrl),
            },
    );
  }

  Widget _buildProjectsDrawer(KumikoController ctrl) {
    return Drawer(
      backgroundColor: const Color(0xFF1D1A18),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.hexagon, color: Color(0xFFD99B5E)),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Kumiko Projects',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF272320),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.white10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Storage Backend',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFFD99B5E),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          ctrl.storageLocationLabel,
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.white70,
                          ),
                        ),
                        if (ctrl.storage.supportsCustomDirectory &&
                            !ctrl.isSupabaseConnected) ...[
                          const SizedBox(height: 6),
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              padding: EdgeInsets.zero,
                              minimumSize: const Size(0, 28),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: ctrl.chooseStorageDirectory,
                            icon: const Icon(Icons.folder_open, size: 15),
                            label: const Text(
                              'Change Native Folder Path',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            FilledButton.tonalIcon(
                              style: FilledButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                              ),
                              onPressed: () {
                                Navigator.of(context).pop();
                                ConnectSupabaseDialog.show(context, ctrl);
                              },
                              icon: Icon(
                                ctrl.isSupabaseConnected
                                    ? Icons.cloud_done
                                    : Icons.cloud_upload_outlined,
                                size: 15,
                                color: ctrl.isSupabaseConnected
                                    ? const Color(0xFF3ECF8E)
                                    : const Color(0xFFD99B5E),
                              ),
                              label: Text(
                                ctrl.isSupabaseConnected
                                    ? 'Manage Supabase'
                                    : 'Connect Supabase',
                                style: const TextStyle(fontSize: 11),
                              ),
                            ),
                            if (ctrl.isSupabaseConnected)
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                ),
                                onPressed: ctrl.isUploadingAsset
                                    ? null
                                    : () async {
                                        final messenger =
                                            ScaffoldMessenger.of(context);
                                        try {
                                          final res = await ctrl
                                              .uploadRenderedPanelToSupabase();
                                          messenger.showSnackBar(
                                            SnackBar(
                                              content: Text(
                                                'Uploaded panel PNG to Supabase: ${res.path}',
                                              ),
                                            ),
                                          );
                                        } catch (e) {
                                          messenger.showSnackBar(
                                            SnackBar(
                                              content: Text(
                                                'Supabase upload failed: $e',
                                              ),
                                            ),
                                          );
                                        }
                                      },
                                icon: const Icon(Icons.image, size: 14),
                                label: const Text(
                                  'Save Panel PNG',
                                  style: TextStyle(fontSize: 11),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () {
                            Navigator.of(context).pop();
                            _showNewProjectDialog();
                          },
                          icon: const Icon(Icons.add, size: 17),
                          label: const Text('New'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: () {
                          Navigator.of(context).pop();
                          _importJsonProject();
                        },
                        icon: const Icon(Icons.file_upload, size: 17),
                        label: const Text('Import'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.all(8),
                itemCount: ctrl.projects.length,
                itemBuilder: (context, idx) {
                  final p = ctrl.projects[idx];
                  final active = p.id == ctrl.project.id;
                  return Card(
                    color: active
                        ? const Color(0xFF3A2D23)
                        : const Color(0xFF25211E),
                    child: ListTile(
                      dense: true,
                      selected: active,
                      title: Text(
                        p.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(
                        '${p.config.widthTriangles}×${p.config.heightTriangles} triangles • '
                        '${p.config.totalWidthMm.round()}×${p.config.totalHeightMm.round()} mm',
                        style: const TextStyle(fontSize: 11),
                      ),
                      onTap: () {
                        ctrl.selectProject(p.id);
                        Navigator.of(context).pop();
                      },
                      trailing: PopupMenuButton<String>(
                        iconSize: 18,
                        onSelected: (act) async {
                          if (act == 'duplicate') {
                            ctrl.selectProject(p.id);
                            await ctrl.duplicateCurrentProject();
                          } else if (act == 'export') {
                            ctrl.selectProject(p.id);
                            await ctrl.exportProjectJsonFile();
                          } else if (act == 'delete') {
                            await ctrl.deleteProject(p.id);
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                            value: 'duplicate',
                            child: Text('Duplicate'),
                          ),
                          PopupMenuItem(
                            value: 'export',
                            child: Text('Export .kmk.json'),
                          ),
                          PopupMenuItem(
                            value: 'delete',
                            child: Text('Delete'),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
