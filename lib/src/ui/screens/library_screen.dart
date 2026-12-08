import 'dart:async';

import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/catalog.dart';
import '../../services.dart';
import '../aithra_type.dart';
import 'models_screen.dart';

/// The folders Aithra searches beside a chat's own documents: what is in
/// each, how far indexing has got, and why any file was left out.
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  List<Map<String, Object?>>? _folders;
  Timer? _refresh;
  bool _loading = false;

  // Kept from initState: dispose runs while the tree is torn down, when the
  // inherited services can no longer be looked up.
  late final Services _services;

  @override
  void initState() {
    super.initState();
    final s = _services = context.services;
    s.library.addListener(_changed);
    s.models.addListener(_changed);
    unawaited(_load());
    // A screen opened after a closed app picks up where indexing stopped.
    unawaited(s.library.kick());
  }

  @override
  void dispose() {
    final s = _services;
    s.library.removeListener(_changed);
    s.models.removeListener(_changed);
    _refresh?.cancel();
    super.dispose();
  }

  /// Counts come from the database; while indexing runs they are read at
  /// most about once a second, not once per file.
  void _changed() {
    if (_refresh?.isActive ?? false) return;
    _refresh = Timer(const Duration(seconds: 1), _load);
  }

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final rows = await context.services.native.libraryFolders();
      if (mounted) setState(() => _folders = rows);
    } finally {
      _loading = false;
    }
  }

  Future<void> _add() async {
    final s = context.services;
    try {
      if (await s.library.addFolder()) await _load();
    } on PlatformException catch (e) {
      if (mounted) _toast(e.message ?? e.code);
    }
  }

  void _toast(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _remove(Map<String, Object?> folder) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Remove ${folder['name']}?'),
        content: const Text(
          'Aithra forgets what it read from this folder. Your files are not '
          'touched.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await context.services.library.removeFolder(folder['id']! as String);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.services;
    final c = SuiteColors.of(context);
    final folders = _folders;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Library'),
        actions: [
          IconButton(
            tooltip: 'Add a folder',
            icon: const Icon(Icons.create_new_folder_outlined),
            onPressed: _add,
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([s.library, s.models, s.settings]),
        builder: (context, _) {
          final hasEmbedder = s.models.pathOf(embeddingModel) != null;
          return ListView(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.gutter,
              AppSpacing.sm,
              AppSpacing.gutter,
              AppSpacing.xxl,
            ),
            children: [
              Text(
                'Pick folders of PDF, Word and text files. Aithra reads them '
                'on this phone, only while it is open and idle, and can then '
                'answer from them in any chat. Nothing leaves the phone.',
                style: AithraType.bodySmall.copyWith(color: c.textSecondary),
              ),
              const SizedBox(height: AppSpacing.md),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Search my library in new chats'),
                subtitle: const Text(
                  'Each chat can still turn it on or off above its message box',
                ),
                value: s.settings.libraryDefault,
                onChanged: (v) =>
                    s.settings.update((x) => x.libraryDefault = v),
              ),
              if (!hasEmbedder)
                _Notice(
                  icon: Icons.download_outlined,
                  text:
                      'Finding passages by meaning needs the "Memory across '
                      'chats" model. Until it is downloaded, only exact words '
                      'match.',
                  action: 'Open Models',
                  onAction: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const ModelsScreen(),
                    ),
                  ),
                ),
              if (s.library.running)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  child: Text(
                    s.library.current == null
                        ? 'Working through the library…'
                        : 'Reading ${s.library.current}',
                    style: AithraType.caption.copyWith(color: c.textTertiary),
                  ),
                ),
              if (folders == null)
                const Padding(
                  padding: EdgeInsets.all(AppSpacing.xl),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (folders.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
                  child: Center(
                    child: FilledButton.icon(
                      onPressed: _add,
                      icon: const Icon(Icons.create_new_folder_outlined),
                      label: const Text('Add a folder'),
                    ),
                  ),
                )
              else
                for (final f in folders)
                  _FolderCard(
                    folder: f,
                    scanning: s.library.scanning.contains(f['id']),
                    scanFailure: s.library.scanFailures[f['id']],
                    hasEmbedder: hasEmbedder,
                    onRescan: () =>
                        s.library.rescan(f['id']! as String, retryFailed: true),
                    onRemove: () => _remove(f),
                  ),
            ],
          );
        },
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({
    required this.icon,
    required this.text,
    required this.action,
    required this.onAction,
  });

  final IconData icon;
  final String text;
  final String action;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 20, color: c.textSecondary),
              const SizedBox(width: AppSpacing.smd),
              Expanded(
                child: Text(
                  text,
                  style: AithraType.bodySmall.copyWith(color: c.textSecondary),
                ),
              ),
            ],
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(onPressed: onAction, child: Text(action)),
          ),
        ],
      ),
    );
  }
}

class _FolderCard extends StatelessWidget {
  const _FolderCard({
    required this.folder,
    required this.scanning,
    required this.scanFailure,
    required this.hasEmbedder,
    required this.onRescan,
    required this.onRemove,
  });

  final Map<String, Object?> folder;
  final bool scanning;
  final String? scanFailure;
  final bool hasEmbedder;
  final VoidCallback onRescan;
  final VoidCallback onRemove;

  int _n(String key) => folder[key]! as int;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    final files = _n('files');
    final pending = _n('pending');
    final failed = _n('failed');
    final skipped = _n('skipped');
    final unembedded = _n('unembedded');
    final error = scanFailure ?? folder['error'] as String?;
    final parts = [
      '$files ${files == 1 ? 'file' : 'files'}',
      '${_n('indexed')} indexed',
      if (pending > 0) '$pending waiting',
      if (failed > 0) '$failed failed',
      if (skipped > 0) '$skipped not readable',
    ];
    return Card(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => LibraryFilesScreen(
              folderId: folder['id']! as String,
              name: folder['name']! as String,
            ),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.folder_outlined),
                  const SizedBox(width: AppSpacing.smd),
                  Expanded(
                    child: Text(
                      folder['name']! as String,
                      style: AithraType.h3.copyWith(color: c.textPrimary),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                parts.join(' · '),
                style: AithraType.bodySmall.copyWith(color: c.textSecondary),
              ),
              if (scanning || pending > 0) ...[
                const SizedBox(height: AppSpacing.sm),
                LinearProgressIndicator(
                  value: scanning || files == 0
                      ? null
                      : (files - pending) / files,
                ),
                Text(
                  scanning ? 'Looking for changes…' : 'Reading files…',
                  style: AithraType.caption.copyWith(color: c.textTertiary),
                ),
              ],
              if (hasEmbedder && unembedded > 0)
                Text(
                  '$unembedded ${unembedded == 1 ? 'file is' : 'files are'} '
                  'still being prepared for search by meaning',
                  style: AithraType.caption.copyWith(color: c.textTertiary),
                ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    error,
                    style: AithraType.caption.copyWith(color: c.negative),
                  ),
                ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton.icon(
                    onPressed: scanning ? null : onRescan,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Re-scan'),
                  ),
                  TextButton.icon(
                    onPressed: onRemove,
                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                    label: const Text('Remove'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A folder's files with where each one stands. Pages are fetched as the
/// list scrolls, so a folder of any size opens at once.
class LibraryFilesScreen extends StatefulWidget {
  const LibraryFilesScreen({
    required this.folderId,
    required this.name,
    super.key,
  });

  final String folderId;
  final String name;

  @override
  State<LibraryFilesScreen> createState() => _LibraryFilesScreenState();
}

class _LibraryFilesScreenState extends State<LibraryFilesScreen> {
  static const _states = <(String?, String)>[
    (null, 'All'),
    ('pending', 'Waiting'),
    ('indexed', 'Indexed'),
    ('failed', 'Failed'),
    ('skipped', 'Not readable'),
  ];

  /// Rows fetched per request.
  static const int _page = 50;

  String? _state;
  final List<Map<String, Object?>> _rows = [];
  bool _done = false;
  bool _fetching = false;

  @override
  void initState() {
    super.initState();
    unawaited(_more());
  }

  Future<void> _more() async {
    if (_fetching || _done) return;
    _fetching = true;
    final state = _state;
    final rows = await context.services.native.libraryFiles(
      widget.folderId,
      state: state,
      offset: _rows.length,
      limit: _page,
    );
    _fetching = false;
    if (!mounted || state != _state) return;
    setState(() {
      _rows.addAll(rows);
      _done = rows.length < _page;
    });
  }

  void _filter(String? state) {
    setState(() {
      _state = state;
      _rows.clear();
      _done = false;
    });
    unawaited(_more());
  }

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(widget.name)),
      body: Column(
        children: [
          SizedBox(
            height: 52,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.gutter,
                vertical: AppSpacing.sm,
              ),
              children: [
                for (final (state, label) in _states)
                  Padding(
                    padding: const EdgeInsets.only(right: AppSpacing.sm),
                    child: ChoiceChip(
                      label: Text(label),
                      selected: _state == state,
                      onSelected: (_) => _filter(state),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: _rows.isEmpty && _done
                ? Center(
                    child: Text(
                      'No files',
                      style: AithraType.body.copyWith(color: c.textTertiary),
                    ),
                  )
                : ListView.builder(
                    itemCount: _rows.length + (_done ? 0 : 1),
                    itemBuilder: (context, i) {
                      if (i == _rows.length) {
                        unawaited(_more());
                        return const Padding(
                          padding: EdgeInsets.all(AppSpacing.md),
                          child: Center(child: CircularProgressIndicator()),
                        );
                      }
                      return _FileTile(_rows[i]);
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _FileTile extends StatelessWidget {
  const _FileTile(this.row);

  final Map<String, Object?> row;

  @override
  Widget build(BuildContext context) {
    final c = SuiteColors.of(context);
    final state = row['state']! as String;
    final error = row['error'] as String?;
    final (icon, label) = switch (state) {
      'indexed' => (Icons.check_circle_outline_rounded, 'Indexed'),
      'failed' => (Icons.error_outline_rounded, 'Failed'),
      'skipped' => (Icons.block_rounded, 'Not readable'),
      _ => (Icons.schedule_rounded, 'Waiting'),
    };
    return ListTile(
      leading: Icon(
        icon,
        color: state == 'failed' ? c.negative : c.textSecondary,
      ),
      title: Text(row['name']! as String, overflow: TextOverflow.ellipsis),
      subtitle: Text(error == null ? label : '$label · $error'),
    );
  }
}
