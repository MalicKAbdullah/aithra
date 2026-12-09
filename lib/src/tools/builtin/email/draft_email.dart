import '../../tool.dart';
import '../contacts/contacts.dart';

class DraftEmail extends Tool {
  const DraftEmail();

  @override
  String get name => 'draft_email';
  @override
  String get description => 'Write an email to contacts or addresses.';
  @override
  String get title => 'Email';
  @override
  String verb(Map<String, Object?> a) => 'Open email';
  @override
  String get blurb => 'Write an email. Your email app opens; you press send.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'to': stringListProp('Contact names or email addresses.'),
      'subject': stringProp('Subject line.'),
      'body': stringProp('The email.'),
    },
    required: ['to', 'subject', 'body'],
  );

  @override
  String summary(Map<String, Object?> a) =>
      '${(a['to']! as List).join(', ')} · ${a['subject']}';

  @override
  Future<Resolution> resolve(ToolEnv env, Map<String, Object?> args) =>
      resolveEmails(env, args);

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final to = (a['to']! as List).cast<String>();
    return launchResult(
      await env.startIntent({
        'action': 'android.intent.action.SENDTO',
        // RFC 6068: several recipients are separated by commas.
        'uri': 'mailto:${to.map(Uri.encodeComponent).join(',')}',
        'extras': {
          'android.intent.extra.SUBJECT': a['subject'],
          'android.intent.extra.TEXT': a['body'],
        },
      }),
      outcome: (app) => Outcome(
        OutcomeKind.awaitingUser,
        'Email ready${inApp(app)}',
        detail: 'Press send · ${to.join(', ')} · ${a['subject']}',
        handler: app,
      ),
      model: (app) =>
          'The email to ${to.join(', ')} is written in '
          '${app?.label ?? 'the email app'}; the user presses send. It has '
          'not been sent.',
    );
  }
}
