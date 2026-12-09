import '../tool.dart';

const callPhone = 'android.permission.CALL_PHONE';
const sendSms = 'android.permission.SEND_SMS';
const readContacts = 'android.permission.READ_CONTACTS';

class DialNumber extends Tool {
  const DialNumber();

  @override
  String get name => 'dial_number';
  @override
  String get description => 'Call a phone number.';
  @override
  String get title => 'Call';
  @override
  String verb(Map<String, Object?> a) => 'Call';
  @override
  String get blurb => 'Call a number. The dialer opens; you press call.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'number': stringProp('Phone number.'), 'name': stringProp('Who it is.')},
    required: ['number'],
  );

  String _who(Map<String, Object?> a) => '${a['name'] ?? a['number']}';

  @override
  String summary(Map<String, Object?> a) =>
      a['name'] == null ? '${a['number']}' : '${a['name']} · ${a['number']}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final tel = 'tel:${Uri.encodeComponent(a['number']! as String)}';
    // A call is placed only on the user's own tap, and only when they let
    // Aithra make calls; otherwise the dialer opens for them to press call.
    if (context.tapped && await env.granted(callPhone)) {
      return launchResult(
        await env.startIntent({
          'action': 'android.intent.action.CALL',
          'uri': tel,
        }),
        outcome: (app) => Outcome(
          OutcomeKind.handedOff,
          'Calling ${_who(a)}',
          detail: '${a['number']}',
          handler: app,
        ),
        model: (_) => 'The call to ${_who(a)} has started.',
      );
    }
    return launchResult(
      await env.startIntent({
        'action': 'android.intent.action.DIAL',
        'uri': tel,
      }),
      outcome: (app) => Outcome(
        OutcomeKind.awaitingUser,
        'Ready to call ${_who(a)}',
        detail: 'Press call${inApp(app)}',
        handler: app,
      ),
      model: (app) =>
          'The dialer is open with ${_who(a)}\'s number; the user presses '
          'call. The call has not started.',
    );
  }
}

class DraftSms extends Tool {
  const DraftSms();

  @override
  String get name => 'draft_sms';
  @override
  String get description => 'Text a message to a phone number.';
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
      'number': stringProp('Recipient phone number.'),
      'text': stringProp('Message text.'),
    },
    required: ['number', 'text'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['number']} · “${a['text']}”';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final number = a['number']! as String;
    // Sent directly only on the user's own tap, and only when Android lets
    // Aithra send texts (it holds the assistant role and SEND_SMS).
    if (context.tapped && (await env.device('sms.canSend', {})).ok) {
      final r = await env.device('sms.send', {
        'number': number,
        'text': a['text'],
      });
      return r.ok
          ? ToolResult.ok(
              'The text to $number was sent.',
              Outcome(OutcomeKind.completed, 'Text sent', detail: summary(a)),
            )
          : ToolResult.failed(
              r.text,
              const Failure('The text wasn’t sent.', retry: true),
            );
    }
    return launchResult(
      await env.startIntent({
        'action': 'android.intent.action.SENDTO',
        'uri': 'smsto:${Uri.encodeComponent(number)}',
        'extras': {'sms_body': a['text']},
      }),
      outcome: (app) => Outcome(
        OutcomeKind.awaitingUser,
        'Message ready${inApp(app)}',
        detail: 'Press send · “${a['text']}”',
        handler: app,
      ),
      model: (app) =>
          'The message to $number is written in '
          '${app?.label ?? 'the messaging app'}; the user presses send. It '
          'has not been sent.',
    );
  }
}

class DraftEmail extends Tool {
  const DraftEmail();

  @override
  String get name => 'draft_email';
  @override
  String get description => 'Write an email for the user to send.';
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
      'to': stringProp('Recipient email address.'),
      'subject': stringProp('Subject line.'),
      'body': stringProp('Message body.'),
    },
    required: ['subject', 'body'],
  );

  @override
  String summary(Map<String, Object?> a) =>
      [?a['to'] as String?, '${a['subject']}'].join(' · ');

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async => launchResult(
    await env.startIntent({
      'action': 'android.intent.action.SENDTO',
      'uri':
          'mailto:${a['to'] == null ? '' : Uri.encodeComponent(a['to']! as String)}',
      'extras': {
        'android.intent.extra.SUBJECT': a['subject'],
        'android.intent.extra.TEXT': a['body'],
      },
    }),
    outcome: (app) => Outcome(
      OutcomeKind.awaitingUser,
      'Email ready${inApp(app)}',
      detail: 'Press send · ${a['subject']}',
      handler: app,
    ),
    model: (app) =>
        'The email is written in ${app?.label ?? 'the email app'}; the user '
        'presses send. It has not been sent.',
  );
}

class LookupContact extends Tool {
  const LookupContact();

  @override
  String get name => 'lookup_contact';
  @override
  String get description =>
      "Find phone numbers in the user's contacts by name.";
  @override
  String get title => 'Find a contact';
  @override
  String verb(Map<String, Object?> a) => 'Look up';
  @override
  String get blurb => "Find a contact's number.";
  @override
  ToolRisk get risk => ToolRisk.readOnly;
  @override
  String? get permission => readContacts;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'name': stringProp('Part of the contact name.')},
    required: ['name'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['name']}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final r = await env.device('contacts.lookup', {'name': a['name']});
    if (!r.ok) {
      return ToolResult.failed(
        r.text,
        const Failure('Couldn’t read your contacts.', retry: true),
      );
    }
    final found = (r.data['matches']! as List).cast<Map>();
    return ToolResult.ok(r.text, switch (found) {
      [] => Outcome(OutcomeKind.read, 'No contact named ${a['name']}'),
      [final one] => Outcome(
        OutcomeKind.read,
        'Found ${one['name']}',
        detail: '${one['number']}',
      ),
      _ => Outcome(
        OutcomeKind.read,
        '${found.length} contacts match',
        detail: {for (final f in found) '${f['name']}'}.join(', '),
      ),
    });
  }
}

class PhoneProvider extends ToolProvider {
  const PhoneProvider();

  @override
  String get id => 'phone';
  @override
  String get title => 'Phone';
  @override
  String get description => 'Calls';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [DialNumber()];
  @override
  Map<String, Object?> get handlerIntent => const {
    'action': 'android.intent.action.DIAL',
  };
  @override
  List<String> get permissions => const [callPhone];
}

class MessagesProvider extends ToolProvider {
  const MessagesProvider();

  @override
  String get id => 'messages';
  @override
  String get title => 'Messages';
  @override
  String get description => 'Texts';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [DraftSms()];
  @override
  Map<String, Object?> get handlerIntent => const {
    'action': 'android.intent.action.MAIN',
    'categories': ['android.intent.category.APP_MESSAGING'],
  };
  @override
  List<String> get permissions => const [sendSms];
}

class EmailProvider extends ToolProvider {
  const EmailProvider();

  @override
  String get id => 'email';
  @override
  String get title => 'Email';
  @override
  String get description => 'Emails';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [DraftEmail()];
  @override
  Map<String, Object?> get handlerIntent => const {
    'action': 'android.intent.action.SENDTO',
    'uri': 'mailto:',
  };
}

class ContactsProvider extends ToolProvider {
  const ContactsProvider();

  @override
  String get id => 'contacts';
  @override
  String get title => 'Contacts';
  @override
  String get description => 'Find numbers';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [LookupContact()];
  @override
  Map<String, Object?> get handlerIntent => const {
    'action': 'android.intent.action.MAIN',
    'categories': ['android.intent.category.APP_CONTACTS'],
  };
  @override
  List<String> get permissions => const [readContacts];
}
