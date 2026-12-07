import '../tool.dart';

class DialNumber extends Tool {
  const DialNumber();

  @override
  String get name => 'dial_number';
  @override
  String get description =>
      'Open the phone dialer with a number; the user presses call.';
  @override
  String get title => 'Call';

  @override
  String get blurb => 'Open the dialer with a number ready; you press call.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'number': stringProp('Phone number.'),
      'name': stringProp('Who it is, for the card.'),
    },
    required: ['number'],
  );

  @override
  String summary(Map<String, Object?> a) =>
      a['name'] == null ? '${a['number']}' : '${a['name']}, ${a['number']}';

  @override
  Future<ToolResult> run(ToolEnv env, Map<String, Object?> a) =>
      env.startIntent({
        'action': 'android.intent.action.DIAL',
        'uri': 'tel:${Uri.encodeComponent(a['number']! as String)}',
      });
}

class DraftSms extends Tool {
  const DraftSms();

  @override
  String get name => 'draft_sms';
  @override
  String get description =>
      'Open the messaging app with a text message written; the user sends it.';
  @override
  String get title => 'Text message';

  @override
  String get blurb => 'Write a text message for you to send.';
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
  String summary(Map<String, Object?> a) => 'To ${a['number']}: ${a['text']}';

  @override
  Future<ToolResult> run(ToolEnv env, Map<String, Object?> a) =>
      env.startIntent({
        'action': 'android.intent.action.SENDTO',
        'uri': 'smsto:${Uri.encodeComponent(a['number']! as String)}',
        'extras': {'sms_body': a['text']},
      });
}

class DraftEmail extends Tool {
  const DraftEmail();

  @override
  String get name => 'draft_email';
  @override
  String get description =>
      'Open the email app with a message written; the user sends it.';
  @override
  String get title => 'Email';

  @override
  String get blurb => 'Write an email for you to send.';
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
      '${a['to'] == null ? '' : 'To ${a['to']}: '}${a['subject']}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
  ) => env.startIntent({
    'action': 'android.intent.action.SENDTO',
    'uri':
        'mailto:${a['to'] == null ? '' : Uri.encodeComponent(a['to']! as String)}',
    'extras': {
      'android.intent.extra.SUBJECT': a['subject'],
      'android.intent.extra.TEXT': a['body'],
    },
  });
}

class LookupContact extends Tool {
  const LookupContact();

  @override
  String get name => 'lookup_contact';
  @override
  String get description =>
      "Find phone numbers in the user's contacts by name.";
  @override
  String get title => 'Look up a contact';

  @override
  String get blurb => "Find a contact's number or email.";
  @override
  ToolRisk get risk => ToolRisk.readOnly;
  @override
  String? get permission => 'android.permission.READ_CONTACTS';
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'name': stringProp('Part of the contact name.')},
    required: ['name'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['name']}';

  @override
  Future<ToolResult> run(ToolEnv env, Map<String, Object?> a) =>
      env.device('contacts.lookup', {'name': a['name']});
}

class CommunicationProvider extends ToolProvider {
  const CommunicationProvider();

  @override
  String get id => 'communication';
  @override
  String get title => 'Calls, messages and contacts';
  @override
  String get description =>
      'Open the dialer, draft texts and emails, and look up contacts.';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [
    DialNumber(),
    DraftSms(),
    DraftEmail(),
    LookupContact(),
  ];
}
