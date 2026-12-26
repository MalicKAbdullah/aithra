# Tools

Aithra's model can act on the phone by calling tools. Everything runs on the
device. A tool is a name, a description, a JSON Schema for its arguments, a
risk level and an executor. Tools belong to linked apps (Clock, Calendar,
Reminders, Contacts, Phone, Messages, Email, Media, Phone controls, Do Not
Disturb, Settings, Maps, Camera, Apps, Share, Files, Calculator, apps that
offer tools of their own), and the user decides per app, and per action, how they run:

- **Auto**: the action runs as soon as the model asks for it. The default
  for built-in apps, set by Settings → Linked apps → Run without asking.
  An action that already ran for the same message waits for a tap the next
  time, so one message cannot set off a run of them.
- **Ask first**: the action waits for a tap on its card.
- **Off**: the model is not offered the action, and a call to it shows a
  card that opens the app's page to turn it on.

**Act on your phone**, in Settings and in the chat's menu, is off
until the user turns it on. While it is off, the model is not told of any tool.

Read-only actions (reading the calendar, a sum) run on their own unless
the user set their app's mode. Apps from other developers are Off until
the user switches them on, then Ask first; nothing a provider says about
its tools makes them run without asking. Actions Android hands to another
app stay honest in every mode: a call opens the dialer and a text opens
Messages, unless the user tapped Call or Send on the card and granted the
permission to do it directly.

## What a card says

A tool reports what happened as an `Outcome` (`lib/src/tools/tool.dart`),
never only "done":

| Kind | Means | Card |
|---|---|---|
| `completed` | Aithra did it and it is done (event inserted, flashlight on) | check, View and Undo when known |
| `handedOff` | Another app took the request and does it (alarm to Clock) | check, View in that app |
| `awaitingUser` | Another app is open with it, and the user finishes there (dialer, compose) | open mark, no claim it is done |
| `read` | An answer the model tells in words | one quiet line |

A failure is a `Failure` with a headline for the user and at most one
`Fix` (open a settings screen, allow a permission, turn the app on) and
whether trying again can help. A card shows at most two buttons. A
proposal opens a form generated from the tool's schema on a tap, so the
user can correct an argument before it runs.

When a name in a call matches several contacts, the call waits as a card
listing them ("Which one?"); the model hears that the user is choosing,
and the user's tap settles the call and runs it.

## How a request becomes a call

[harness.md](harness.md) has the whole path. In short: the chat model has one
tool, `use_phone(part, request)`. A separate greedy request then holds the
tools of that part only and writes the call (`action_writer.dart`).

- `.litertlm` models use LiteRT-LM's native tool calling: the declarations
  are passed in the conversation config and the calls arrive as structured
  messages (`engine/LiteRtEngine.kt`).
- `.gguf` models use a text protocol written into the system prompt: a call
  is a fenced block, `` ```tool `` followed by `{"name": ..., "arguments":
  {...}}`, and results come back as `tool_result` blocks
  (`lib/src/tools/tool_protocol.dart`).

`phone_areas.dart` lists the parts and which tools each holds. A part has the
name the model uses for it unprompted ("timer", "music").

## What the model writes, and what code works out

The model passes on what the user said, in typed fields:

| The user says | The model writes | Code works out |
|---|---|---|
| "in 20 minutes" | `in: PT20M` | the moment |
| "Friday at 9" | `day: friday`, `time: 09:00` | the date |
| "5 March" | `date: 03-05` | the year |
| "9 to 5" | `start: 09:00`, `end: 17:00` | the span, past midnight too |
| "an hour and a half" | `duration: PT1H30M` | the length |
| "the rent reminder" | `which: rent` | which reminder that is |
| "text Sam" | `to: Sam` | the contact and number |

A tool settles these in `Tool.resolve` before its card shows, so a card that
waits until tomorrow still means the same day. Words that name nothing are
answered with what there is, and the model writes the call again; words that
name several things make the card ask. A field a tool cannot do without is
not `required` in its schema when the user may have left it out: a model fills
a required field with a guess, so `resolve` reports it missing instead.

## Adding a built-in tool

One file, one registration line. A tool extends `Tool`:

```dart
class Vibrate extends Tool {
  const Vibrate();

  @override
  String get name => 'vibrate';
  @override
  String get description => 'Vibrate the phone briefly.';
  @override
  String get title => 'Vibrate';
  @override
  String verb(Map<String, Object?> args) => 'Vibrate';
  @override
  String get blurb => 'Vibrate your phone.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema({});
  @override
  String summary(Map<String, Object?> args) => 'Once';
  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> args,
    RunContext context,
  ) async {
    final r = await env.device('vibrate', args);
    return r.ok
        ? ToolResult.ok(r.text, const Outcome(OutcomeKind.completed, 'Vibrated'))
        : ToolResult.failed(r.text, const Failure('Couldn’t vibrate.'));
  }
}
```

Each tool is one file in its app's folder (`lib/src/tools/builtin/<app>/`),
listed in that app's `ToolProvider` (`<app>/<app>.dart`), whose id a part in
`phone_areas.dart` names; providers are
listed in `builtin_providers.dart`, and Linked apps shows each with the
real app that handles its `handlerIntent`, its runtime permissions and the
settings-screen access its tools need (`ToolProvider.access`, checked with
the `access` device operation).

How a tool reaches Android:

- **An activity to open** (alarm, calendar, dialer, maps, share): call
  `env.startIntent({...})` with `action`, `uri`, `type`, `extras`,
  `categories`, `package`, `chooser`. It answers which app took it, that
  none can, or that Android refused (`ToolIntents.kt`); `launchResult`
  turns that into the card. No Kotlin is needed.
- **A platform call** (flashlight, volume, calendar insert): add a branch
  to `DeviceOps.run` in Kotlin returning `{ok, text, data, problem}` and
  call `env.device('op', args)`. Report the state before a change in
  `data` so the outcome can offer Undo (`DeviceUndo`).
- **A permission**: return it from `Tool.permission`; Aithra asks the first
  time the tool runs and fails with an Allow fix if the user declines.
  Declare it in `AndroidManifest.xml`.

Arguments reach `run` already validated against `inputSchema`. The schema
subset is `string` (with `enum`, or `format` `date`, `local-time` or
`duration`), `integer`, `number`, `boolean`, and `array` of strings or of objects of this subset;
`minimum` and `maximum` apply to numbers. A call that does not match is
not run: the error goes back to the request that wrote it, which writes it
again. A tool can also settle its arguments against the phone before it is
proposed (`Tool.resolve`, returning `Resolved`, `Unresolved` or
`Ambiguous`): `open_app` matches the name to an installed app's label and,
without one, tells the model which installed apps the embedding model
finds related; `call` and `draft_text` look a name up in the contacts and,
with several matches, wait on the user's choice.

## What Aithra keeps, and what Android does not allow

- Clock apps show other apps none of their alarms or timers. Aithra keeps
  an encrypted ledger of those it set itself (`ActionLedger.kt`, its own
  Keystore key) and says its lists cover only those; `list_alarms` also
  reads the next alarm on the phone (`AlarmManager.getNextAlarmClock`).
- `SET_ALARM` takes no date: a one-time alarm rings the next time its hour
  comes round. The model names the day (`today`, `tonight`, `tomorrow`, a
  weekday or a date), `settleRing` works out when the alarm would ring, and
  refuses a day that is not that one. The card shows the day it rings.
- No intent edits an alarm: `update_alarm` turns the old one off
  (`DISMISS_ALARM`, by time or label) and sets the new one, on one card. On
  a repeating alarm `DISMISS_ALARM` skips only the next ring.
- A running timer can be cancelled only by the clock app:
  `DISMISS_TIMER` reaches timers that went off, so `cancel_timer` opens
  the timers screen for a running one.
- Reminders are Aithra's own: an exact alarm
  (`SCHEDULE_EXACT_ALARM`, granted under Alarms & reminders) raises a
  notification with Snooze and Done; they are kept in the ledger and set
  again after a restart, a clock change or the access being granted again.
- What is playing is visible only to an app with notification access
  (`MediaSessionManager.getActiveSessions`); play, pause and skip still
  work without it as media keys.
- Brightness needs Modify system settings (`Settings.System.canWrite`);
  Do Not Disturb and a silent ringer need Do Not Disturb access.
- Wi-Fi, Bluetooth, mobile data, NFC and location are switched by the
  user; `open_settings` opens the panel or screen.

## Tools from other apps

An app offers tools to Aithra with an exported bound service. Aithra finds
it, lists its tools, and shows the app in Settings → Linked apps; it is off
until the user switches it on, and then each call asks first unless the
user sets it to Auto.

Contract (`ToolProviders.kt`, `ProviderProtocol`):

- Service intent action `dev.abdullah.aithra.action.TOOL_PROVIDER`.
- The service is protected by `dev.abdullah.aithra.permission.PROVIDE_TOOLS`
  (`android:permission`); Aithra ignores services that are not. Aithra alone
  defines the permission (protection level `signature`). The provider names
  it on its service and must not declare it: two differently signed apps
  defining one permission cannot be installed together.
- Naming the permission is not enough: Android treats an undefined
  permission as unheld, and a third app could define it first. The service
  therefore checks its caller itself (see the snippet below).
- A `Messenger` interface. Request `what = 1` (list tools): reply `Bundle`
  with `json` = `{"tools":[{"name","description","inputSchema",
  "annotations"?,"summary"?}]}`, the shape of MCP's `tools/list`. Request
  `what = 2` (call): `Bundle` with `name` and `arguments` (a JSON object as
  a string); reply `json` =
  `{"content":[{"type":"text","text":"..."}],"isError":false,"_meta"?:{...}}`,
  the shape of MCP's `tools/call`.
- `annotations` are MCP's: `title` names the action on its card and in
  Linked apps; `readOnlyHint` and `destructiveHint` are shown to the user
  but never change how the action runs.
- `summary` is a template for the card's detail line, with `{argument}`
  placeholders: `"{title} in {list}"`. Without one, or when an argument it
  names is missing, the card lists the arguments.
- `_meta.card` shapes the result's card: `headline`, `detail`, `view` (an
  `intent:` URI into the provider app, opened by View), and `undo`
  (`{"name": <a tool of the same provider>, "arguments": {...}}`, called by
  Undo). Without it the card says "Done in <app>" and shows the text.
- While a call works, the provider may send `what = 3` messages with
  `json` = `{"progress": number, "total"?: number, "message"?: string}` to
  the call's `replyTo`; the card shows the message, or the percentage.
- `inputSchema` uses the subset above. A tool outside it is left out and
  reported on the app's page in Linked apps.
- Aithra waits for each reply until the provider answers, its process
  stops, or the user presses Stop.
- The model sees the tool as `<package with _>__<name>`.

Minimal provider:

```kotlin
class NotesToolService : Service() {
    private val handler = Handler(Looper.getMainLooper()) { m ->
        val reply = Message.obtain(null, m.what)
        reply.data = Bundle().apply {
            putString("json", when (m.what) {
                1 -> """{"tools":[{"name":"add_note","description":"Save a note",
                    "inputSchema":{"type":"object","properties":
                    {"text":{"type":"string"}},"required":["text"]}}]}"""
                else -> {
                    val text = JSONObject(m.data.getString("arguments")!!).getString("text")
                    // save the note ...
                    """{"content":[{"type":"text","text":"Saved"}],"isError":false}"""
                }
            })
        }
        m.replyTo.send(reply)
        true
    }
    override fun onBind(intent: Intent) = Messenger(handler).binder
}
```

Verify the caller in the handler, before anything runs. `Binder.getCallingUid()`
inside a `Messenger` handler is the sender's uid (use `Message.sendingUid`
for the same value); the caller must be Aithra, signed with Aithra's
certificate:

```kotlin
private fun callerIsAithra(uid: Int): Boolean {
    val pm = packageManager
    if (pm.getPackagesForUid(uid)?.contains("dev.abdullah.aithra") != true) return false
    // The SHA-256 of Aithra's signing certificate, published with each release.
    return pm.hasSigningCertificate(
        "dev.abdullah.aithra",
        AITHRA_CERT_SHA256,          // ByteArray of the digest
        PackageManager.CERT_INPUT_SHA256,
    )
}

// first line of the Handler callback:
if (!callerIsAithra(m.sendingUid)) return@Handler true
```

```xml
<service android:name=".NotesToolService" android:exported="true"
    android:permission="dev.abdullah.aithra.permission.PROVIDE_TOOLS">
    <intent-filter>
        <action android:name="dev.abdullah.aithra.action.TOOL_PROVIDER" />
    </intent-filter>
</service>
```

## Digital assistant

Aithra declares a `VoiceInteractionService`, so it can be chosen under
Settings → Default apps → Digital assistant app. Long-press power or a corner
swipe opens the Ask sheet over the current app with the screen's text and,
if the user allows screenshots for assistants, a screenshot (used when the
model reads images). Tools work in the sheet. The screen's content is held in
memory for that sheet only.
