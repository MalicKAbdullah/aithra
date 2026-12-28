import '../../tool.dart';
import 'add_contact.dart';
import 'find_contact.dart';

/// The user's contacts, read through ContactsContract
/// (developer.android.com/reference/android/provider/ContactsContract);
/// new ones are saved in the contacts app.
class ContactsProvider extends ToolProvider {
  const ContactsProvider();

  @override
  String get id => 'contacts';
  @override
  String get title => 'Contacts';
  @override
  String get description => 'Find and add people';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [FindContact(), AddContact()];
  @override
  Map<String, Object?> get handlerIntent => const {
    'action': 'android.intent.action.MAIN',
    'categories': ['android.intent.category.APP_CONTACTS'],
  };
  @override
  List<String> get permissions => const [readContacts];
}

const readContacts = 'android.permission.READ_CONTACTS';

/// A contact as `contacts.find` reports it.
class Contact {
  Contact.fromMap(Map<String, Object?> m)
    : name = m['name']! as String,
      phones = [
        for (final p in m['phones']! as List)
          (
            number: (p as Map)['number']! as String,
            label: p['label'] as String?,
          ),
      ],
      emails = [
        for (final e in m['emails']! as List)
          (
            address: (e as Map)['address']! as String,
            label: e['label'] as String?,
          ),
      ];

  final String name;
  final List<({String number, String? label})> phones;
  final List<({String address, String? label})> emails;

  String get line => [
    name,
    for (final p in phones)
      '${p.number}${p.label == null ? '' : ' (${p.label})'}',
    for (final e in emails) e.address,
  ].join(', ');
}

Future<List<Contact>> findContacts(ToolEnv env, String name) async {
  final r = await env.device('contacts.find', {'name': name});
  if (!r.ok) throw StateError(r.text);
  return [
    for (final m in r.data['matches']! as List)
      Contact.fromMap(Map<String, Object?>.from(m as Map)),
  ];
}

/// Whether [s] is written as a phone number rather than a name: digits
/// with the separators numbers are written with. This reads the model's
/// argument, which the schema asks to be a name or a number.
bool isPhoneNumber(String s) =>
    RegExp(r'^\+?[0-9][0-9 ()\-.]*$').hasMatch(s.trim()) &&
    s.replaceAll(RegExp('[^0-9]'), '').length >= 3;

/// A recipient settled to one number: who, and the number.
typedef Callee = ({String? name, String number});

/// Settles [to] (a contact's name or a number) to one phone number. A
/// name goes through the contacts provider's own name matching; one match
/// with one number settles it, several make the user choose on the card,
/// none send the model back to the user. [field] is the argument [args]
/// holds it in.
Future<Resolution> resolvePhone(
  ToolEnv env,
  Map<String, Object?> args, {
  String field = 'to',
}) async {
  final to = (args[field]! as String).trim();
  if (isPhoneNumber(to)) return Resolved(args);
  if (!await env.permission(readContacts)) {
    return Unresolved(
      'Aithra may not read the contacts, so "$to" can\'t be looked up. Ask '
      'the user for the number.',
    );
  }
  final found = await findContacts(env, to);
  final withPhone = [
    for (final c in found)
      if (c.phones.isNotEmpty) c,
  ];
  if (withPhone.isEmpty) {
    return Unresolved(
      found.isEmpty
          ? 'No contact matches "$to". Ask the user for the number.'
          : '${found.first.name} has no phone number. Ask the user for it.',
      card: found.isEmpty
          ? 'No contact is called “$to”'
          : '${found.first.name} has no phone number',
    );
  }
  // The contact named exactly so is the one meant, even if others
  // contain the name.
  final exact = withPhone
      .where((c) => c.name.toLowerCase() == to.toLowerCase())
      .toList();
  final pool = exact.length == 1 ? exact : withPhone;
  final options = [
    for (final c in pool)
      for (final p in c.phones) (contact: c, phone: p),
  ];
  if (options.length == 1) {
    return Resolved({...args, field: options.single.contact.name});
  }
  final names = {for (final o in options) o.contact.name};
  return Ambiguous(
    to,
    [
      for (final o in options)
        Choice(
          o.contact.name,
          // A name settles uniquely when only one number goes with it;
          // otherwise the number itself does.
          {
            ...args,
            field: names.length == options.length
                ? o.contact.name
                : o.phone.number,
          },
          detail: [o.phone.number, ?o.phone.label].join(' · '),
        ),
    ],
    'Several contacts match "$to": '
    '${options.map((o) => '${o.contact.name} (${o.phone.number})').join(', ')}. '
    'The user is choosing one on the card; wait for it and do not call '
    'again.',
  );
}

/// The number a settled recipient [to] dials: itself, or its contact's
/// only number.
Future<Callee> callee(ToolEnv env, String to) async {
  if (isPhoneNumber(to)) return (name: null, number: to.trim());
  final c = (await findContacts(env, to)).firstWhere(
    (c) => c.name.toLowerCase() == to.toLowerCase() && c.phones.isNotEmpty,
  );
  return (name: c.name, number: c.phones.single.number);
}

/// Settles each of [to] (names or addresses) to one email address; a name
/// that matches several addresses sends the model back to the user.
Future<Resolution> resolveEmails(ToolEnv env, Map<String, Object?> args) async {
  final out = <String>[];
  for (final raw in (args['to']! as List).cast<String>()) {
    final to = raw.trim();
    if (to.contains('@')) {
      out.add(to);
      continue;
    }
    if (!await env.permission(readContacts)) {
      return Unresolved(
        'Aithra may not read the contacts, so "$to" can\'t be looked up. '
        'Ask the user for the address.',
      );
    }
    final found = await findContacts(env, to);
    final exact = found
        .where((c) => c.name.toLowerCase() == to.toLowerCase())
        .toList();
    final pool = exact.length == 1 ? exact : found;
    final addresses = [
      for (final c in pool)
        for (final e in c.emails) (name: c.name, address: e.address),
    ];
    if (addresses.isEmpty) {
      return Unresolved(
        found.isEmpty
            ? 'No contact matches "$to". Ask the user for the address.'
            : 'No email address is saved for ${found.map((c) => c.name).join(', ')}. '
                  'Ask the user for it.',
      );
    }
    if (addresses.length > 1) {
      return Unresolved(
        'Several addresses match "$to": '
        '${addresses.map((a) => '${a.name} <${a.address}>').join(', ')}. '
        'Ask the user which one.',
      );
    }
    out.add(addresses.single.address);
  }
  return Resolved({...args, 'to': out});
}
