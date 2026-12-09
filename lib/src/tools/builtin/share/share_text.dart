import '../../tool.dart';

class ShareText extends Tool {
  const ShareText();

  @override
  String get name => 'share_text';
  @override
  String get description =>
      'Open the share sheet with some text, to send to another app.';
  @override
  String get title => 'Share';
  @override
  String verb(Map<String, Object?> a) => 'Share';
  @override
  String get blurb => 'Send text to another app through the share sheet.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'text': stringProp('The text to share.')},
    required: ['text'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['text']}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async => launchResult(
    await env.startIntent({
      'action': 'android.intent.action.SEND',
      'type': 'text/plain',
      'extras': {'android.intent.extra.TEXT': a['text']},
      'chooser': true,
    }),
    outcome: (_) => Outcome(
      OutcomeKind.awaitingUser,
      'Choose where to share',
      detail: summary(a),
    ),
    model: (_) =>
        'The share sheet is open; the user picks an app. Nothing is sent '
        'yet.',
  );
}
