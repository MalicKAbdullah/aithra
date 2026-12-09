import '../../tool.dart';

/// Opens the contacts app's new-contact screen filled in
/// (ContactsContract.Intents.Insert); the user saves it there, in the
/// account they pick.
class AddContact extends Tool {
  const AddContact();

  @override
  String get name => 'add_contact';
  @override
  String get description => 'Save a new contact.';
  @override
  String get title => 'Add a contact';
  @override
  String verb(Map<String, Object?> a) => 'Open in Contacts';
  @override
  String get blurb => 'Start a new contact; you save it in Contacts.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'name': stringProp('Full name.'),
      'phone': stringProp('Phone number.'),
      'email': stringProp('Email address.'),
    },
    required: ['name'],
  );

  @override
  String summary(Map<String, Object?> a) => [
    '${a['name']}',
    ?a['phone'] as String?,
    ?a['email'] as String?,
  ].join(' · ');

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async => launchResult(
    await env.startIntent({
      'action': 'android.intent.action.INSERT',
      'type': 'vnd.android.cursor.dir/contact',
      'extras': {
        // ContactsContract.Intents.Insert.NAME, PHONE and EMAIL.
        'name': a['name'],
        'phone': ?a['phone'],
        'email': ?a['email'],
      },
    }),
    outcome: (app) => Outcome(
      OutcomeKind.awaitingUser,
      'New contact ready${inApp(app)}',
      detail: '${summary(a)} · Save it there',
      handler: app,
    ),
    model: (app) =>
        'The new contact is open in ${app?.label ?? 'the contacts app'}; the '
        'user saves it there. It is not saved yet.',
  );
}
