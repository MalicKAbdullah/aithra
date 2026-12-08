import 'package:core_ui/core_ui.dart';
import 'package:core_update/core_update.dart';
import 'package:flutter/material.dart';

import '../../data/settings_store.dart';
import '../../updates.dart';

/// "Check for updates on open" and a manual "Check now".
class UpdateTiles extends StatefulWidget {
  const UpdateTiles({
    required this.updates,
    required this.settings,
    required this.separatorIndent,
    super.key,
  });

  final UpdateWatcher updates;
  final SettingsStore settings;
  final double separatorIndent;

  @override
  State<UpdateTiles> createState() => _UpdateTilesState();
}

class _UpdateTilesState extends State<UpdateTiles> {
  bool _checking = false;

  Future<void> _checkNow() async {
    setState(() => _checking = true);
    final result = await widget.updates.checkNow();
    if (!mounted) return;
    setState(() => _checking = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(updateCheckMessage(result)),
        action: switch (result) {
          UpdateAvailable(:final info) => SnackBarAction(
            label: 'Update',
            onPressed: () => widget.updates.install(info),
          ),
          UpToDate() || UpdateCheckFailed() => null,
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) => RowGroup(
    separatorIndent: widget.separatorIndent,
    children: [
      ListenableBuilder(
        listenable: widget.settings,
        builder: (context, _) => SettingsTile(
          icon: Icons.system_update_alt_rounded,
          title: 'Check for updates on open',
          subtitle: 'Asks GitHub for a newer version. Sends nothing about you',
          onTap: () =>
              widget.updates.setCheckOnOpen(!widget.settings.checkForUpdates),
          trailing: Switch(
            value: widget.settings.checkForUpdates,
            onChanged: widget.updates.setCheckOnOpen,
          ),
        ),
      ),
      SettingsTile(
        icon: Icons.refresh_rounded,
        title: 'Check now',
        trailing: _checking
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : null,
        onTap: _checking ? null : _checkNow,
      ),
    ],
  );
}
