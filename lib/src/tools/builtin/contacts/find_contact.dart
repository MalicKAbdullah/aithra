import '../../tool.dart';
import 'contacts.dart';

class FindContact extends Tool {
  const FindContact();

  @override
  String get name => 'find_contact';
  @override
  String get description => "Look up a contact's numbers and emails.";
  @override
  String get title => 'Find a contact';
  @override
  String verb(Map<String, Object?> a) => 'Look up';
  @override
  String get blurb => "Find a contact's numbers and email addresses.";
  @override
  ToolRisk get risk => ToolRisk.readOnly;
  @override
  String? get permission => readContacts;
  @override
  Map<String, Object?> get inputSchema =>
      objectSchema({'name': stringProp('Contact name.')}, required: ['name']);

  @override
  String summary(Map<String, Object?> a) => '${a['name']}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final found = await findContacts(env, a['name']! as String);
    return ToolResult.ok(
      found.isEmpty
          ? 'No contact matches "${a['name']}".'
          : found.map((c) => c.line).join('\n'),
      switch (found) {
        [] => Outcome(OutcomeKind.read, 'No contact named ${a['name']}'),
        [final one] => Outcome(
          OutcomeKind.read,
          'Found ${one.name}',
          detail: [
            for (final p in one.phones) p.number,
            for (final e in one.emails) e.address,
          ].join(' · '),
        ),
        _ => Outcome(
          OutcomeKind.read,
          '${found.length} contacts match',
          detail: found.map((c) => c.name).join(', '),
        ),
      },
    );
  }
}
