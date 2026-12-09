import '../../tool.dart';
import 'media_control.dart';
import 'now_playing.dart';

/// What is playing on the phone. Android shows another app's media
/// sessions only to an app the user has given notification access
/// (MediaSessionManager.getActiveSessions); without it, play, pause and
/// skip still reach the player as media keys.
class MediaProvider extends ToolProvider {
  const MediaProvider();

  @override
  String get id => 'media';
  @override
  String get title => 'Media';
  @override
  String get description => 'What’s playing';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [MediaControl(), NowPlaying()];
  @override
  List<SpecialAccess> get access => const [listenerAccess];
}

const listenerAccess = SpecialAccess(
  'notification_listener',
  'Notification access',
  "Sees what's playing and moves through it",
  {'action': 'android.settings.ACTION_NOTIFICATION_LISTENER_SETTINGS'},
);

/// The card's failure when Android hides what is playing from Aithra.
const noListener = ToolResult.failed(
  'Aithra is not allowed to see what is playing. The card offers the user '
  'the setting.',
  Failure(
    'Aithra can’t see what’s playing.',
    fix: IntentFix('Allow', {
      'action': 'android.settings.ACTION_NOTIFICATION_LISTENER_SETTINGS',
    }),
    retry: true,
  ),
);
