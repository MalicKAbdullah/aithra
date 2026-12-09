import '../../tool.dart';
import 'media.dart';

class NowPlaying extends Tool {
  const NowPlaying();

  @override
  String get name => 'now_playing';
  @override
  String get description => 'Say what is playing on the phone.';
  @override
  String get title => 'What’s playing';
  @override
  String verb(Map<String, Object?> a) => 'Check';
  @override
  String get blurb => "See what's playing and where it is.";
  @override
  ToolRisk get risk => ToolRisk.readOnly;
  @override
  Map<String, Object?> get inputSchema => objectSchema({});

  @override
  String summary(Map<String, Object?> a) => 'Now playing';

  String _clock(int ms) {
    final s = ms ~/ 1000;
    return '${s ~/ 60}:${two(s % 60)}';
  }

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final r = await env.device('media.now', {});
    if (!r.ok) {
      return r.problem == 'listener'
          ? noListener
          : ToolResult.failed(
              r.text,
              const Failure('Couldn’t see what’s playing.', retry: true),
            );
    }
    final d = r.data;
    if (d['title'] == null) {
      return const ToolResult.ok(
        'Nothing is playing.',
        Outcome(OutcomeKind.read, 'Nothing playing'),
      );
    }
    final track = [d['title'], ?d['artist']].join(' · ');
    final total = d['durationMs'] as int?;
    final where = total != null && total > 0
        ? '${_clock(d['positionMs']! as int)} of ${_clock(total)}'
        : null;
    final state = d['playing'] == true ? 'Playing' : 'Paused';
    return ToolResult.ok(
      '$state in ${d['app']}: $track'
      '${d['album'] == null ? '' : ' (${d['album']})'}'
      '${where == null ? '' : ', at $where'}.',
      Outcome(
        OutcomeKind.read,
        track,
        detail: [state, '${d['app']}', ?where].join(' · '),
      ),
    );
  }
}
