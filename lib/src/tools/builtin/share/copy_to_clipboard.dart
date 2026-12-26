import '../../tool.dart';
import '../device/device.dart';

class CopyToClipboard extends Tool {
  const CopyToClipboard();

  @override
  String get name => 'copy_to_clipboard';
  @override
  String get description => 'Copy text to the clipboard.';
  @override
  String get title => 'Copy';
  @override
  String verb(Map<String, Object?> a) => 'Copy';
  @override
  String get blurb => 'Copy text to the clipboard.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema =>
      objectSchema({'text': stringProp('Text.')}, required: ['text']);

  @override
  String summary(Map<String, Object?> a) => '${a['text']}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final r = await env.device('clipboard.copy', {'text': a['text']});
    if (!r.ok) return deviceFailed(r, 'Couldn’t copy.');
    return ToolResult.ok(
      r.text,
      Outcome(OutcomeKind.completed, 'Copied', detail: summary(a)),
    );
  }
}
