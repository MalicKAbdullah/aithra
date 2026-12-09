import '../../tool.dart';
import '../contacts/contacts.dart';
import 'phone.dart';

class Call extends Tool {
  const Call();

  @override
  // Not `call`: Gemma writes a tool call as `call:<name>{…}`, and
  // LiteRT-LM cannot parse `call:call{…}`.
  String get name => 'phone_call';
  @override
  String get description => 'Call a contact by name, or a number.';
  @override
  String get title => 'Call';
  @override
  String verb(Map<String, Object?> a) => 'Call';
  @override
  String get blurb => 'Call someone. The dialer opens; you press call.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {'to': stringProp('Contact name or phone number.')},
    required: ['to'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['to']}';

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
    final tel = 'tel:${Uri.encodeComponent(who.number)}';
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
          'Calling $shown',
          detail: who.number,
          handler: app,
        ),
        model: (_) => 'The call to $shown (${who.number}) has started.',
      );
    }
    return launchResult(
      await env.startIntent({
        'action': 'android.intent.action.DIAL',
        'uri': tel,
      }),
      outcome: (app) => Outcome(
        OutcomeKind.awaitingUser,
        'Ready to call $shown',
        detail: '${who.number} · Press call${inApp(app)}',
        handler: app,
      ),
      model: (app) =>
          'The dialer is open with $shown (${who.number}); the user presses '
          'call. The call has not started.',
    );
  }
}
