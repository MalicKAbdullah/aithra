import 'dart:typed_data';

import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';

import '../../tools/tool.dart';
import '../../tools/tool_kit.dart';

/// The glyph for an app Aithra acts through when no installed app stands
/// behind it (Do Not Disturb, phone controls) or none answers: one outlined
/// family, as in Settings.
IconData appIconFor(String? appId) => switch (appId) {
  'clock' => Icons.alarm_outlined,
  'calendar' => Icons.calendar_today_outlined,
  'reminders' => Icons.notifications_none_outlined,
  'media' => Icons.music_note_outlined,
  'camera' => Icons.photo_camera_outlined,
  'phone' => Icons.call_outlined,
  'messages' => Icons.sms_outlined,
  'contacts' => Icons.contacts_outlined,
  'dnd' => Icons.do_not_disturb_on_outlined,
  'email' => Icons.email_outlined,
  'maps' => Icons.map_outlined,
  'apps' => Icons.apps_outlined,
  'device' => Icons.smartphone_outlined,
  'settings' => Icons.settings_outlined,
  'share' => Icons.share_outlined,
  'files' => Icons.folder_outlined,
  'info' => Icons.calculate_outlined,
  'plan' => Icons.checklist_outlined,
  'memory' => Icons.auto_awesome_outlined,
  _ => Icons.extension_outlined,
};

/// An app's real launcher icon when [app] is known, else [fallback] in the
/// suite's neutral badge, both at [size].
class AppGlyph extends StatelessWidget {
  const AppGlyph({
    required this.kit,
    required this.app,
    required this.fallback,
    required this.size,
    super.key,
  });

  final ToolKit kit;
  final AppRef? app;
  final IconData fallback;
  final double size;

  @override
  Widget build(BuildContext context) {
    final package = app?.package;
    if (package == null) return _badge(context);
    // Icons read once are drawn at once, so a scrolling chat never waits.
    final ready = kit.iconNow(package);
    if (ready != null) return _image(ready);
    return FutureBuilder<Uint8List?>(
      future: kit.icon(package),
      builder: (context, snap) =>
          snap.data == null ? _badge(context) : _image(snap.data!),
    );
  }

  Widget _image(Uint8List png) => Image.memory(
    png,
    width: size,
    height: size,
    gaplessPlayback: true,
    filterQuality: FilterQuality.medium,
  );

  Widget _badge(BuildContext context) {
    final c = SuiteColors.of(context);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: Icon(fallback, size: size * 0.58, color: c.textSecondary),
    );
  }
}
