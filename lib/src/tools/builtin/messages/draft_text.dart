import '../../tool.dart';
import '../contacts/contacts.dart';

class DraftText extends Tool {
  const DraftText();

  @override
  String get name => 'draft_text';
  @override
  String get description => 'Write a text message to a contact or number.';
  @override
  String get title => 'Text';
  @override
  String verb(Map<String, Object?> a) => 'Open in Messages';
  @override
  String get blurb => 'Write a text. Messages opens; you press send.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'to': stringProp('Contact name or phone number.'),
      'message': stringProp('The text.'),
    },
    required: ['to', 'message'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['to']} · “${a['message']}”';

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) =>
      resolvePhone(env, args);

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final who = await callee(env, a['to']! as String);
    final shown = who.name ?? who.number;
    // Sent directly only on the user's own tap, and only when Android lets
    // Aithra send texts (it holds the assistant role and SEND_SMS).
    if (context.tapped && (await env.device('sms.canSend', {})).ok) {
      final r = await env.device('sms.send', {
        'number': who.number,
        'text': a['message'],
      });
      return r.ok
          ? ToolResult.ok(
              'The text to $shown was sent.',
              Outcome(
                OutcomeKind.completed,
                'Text sent to $shown',
                detail: '“${a['message']}”',
              ),
            )
          : ToolResult.failed(
              r.text,
              const Failure('The text wasn’t sent.', retry: true),
            );
    }
    return launchResult(
      await env.startIntent({
        'action': 'android.intent.action.SENDTO',
        'uri': 'smsto:${Uri.encodeComponent(who.number)}',
        'extras': {'sms_body': a['message']},
      }),
      outcome: (app) => Outcome(
        OutcomeKind.awaitingUser,
        'Text to $shown ready${inApp(app)}',
        detail: 'Press send · “${a['message']}”',
        handler: app,
      ),
      model: (app) =>
          'The text to $shown (${who.number}) is written in '
          '${app?.label ?? 'the messaging app'}; the user presses send. It '
          'has not been sent.',
    );
  }
}
