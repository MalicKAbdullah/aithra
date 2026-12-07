# Tools

Aithra's model can act on the phone by calling tools. Everything runs on the
device. A tool is a name, a description, a JSON Schema for its arguments, a
risk level and an executor. Tools that change something wait for the user's
tap on a card in the chat; read-only tools run at once. The result goes back
to the model, which finishes its answer.

## How a call travels

- `.litertlm` models use LiteRT-LM's native tool calling: the declarations
  are passed in the conversation config and the calls arrive as structured
  messages (`engine/LiteRtEngine.kt`).
- `.gguf` models use a text protocol written into the system prompt: a call
  is a fenced block, `` ```tool `` followed by `{"name": ..., "arguments":
  {...}}`, and results come back as `tool_result` blocks
  (`lib/src/tools/tool_protocol.dart`).

Both read the same registry. Tools are offered on the full prompt tier only,
and only when Settings → Actions is on and the tool is switched on.

## Adding a built-in tool

One file, one registration line. A tool extends `Tool`
(`lib/src/tools/tool.dart`):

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
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema({});
  @override
  String summary(Map<String, Object?> args) => 'Vibrate once';
  @override
  Future<ToolResult> run(ToolEnv env, Map<String, Object?> args) =>
      env.device('vibrate', args);
}
```

List it in a `ToolProvider` (`lib/src/tools/builtin/*.dart`); providers are
listed in `builtin_providers.dart`. Settings → Actions picks it up.

How a tool reaches Android:

- **An activity to open** (alarm, calendar, dialer, maps, share): call
  `env.startIntent({...})` with `action`, `uri`, `type`, `extras`, `chooser`.
  No Kotlin is needed (`ToolIntents.kt`).
- **A platform call** (flashlight, volume, contacts): add a branch for the
  operation to `DeviceOps.run` in Kotlin and call `env.device('op', args)`.
- **A permission**: return it from `Tool.permission`; Aithra asks the first
  time the tool runs and fails the call, with an explanation to the model,
  if the user declines. Declare it in `AndroidManifest.xml`.

Arguments reach `run` already validated against `inputSchema`. The schema
subset is `string` (with `enum`, or `format: local-datetime`), `integer`,
`number`, `boolean` and `array` of strings; `minimum` and `maximum` apply to
numbers. A call that does not match is not run: the error text goes back to
the model as the tool's result.

## Tools from other apps

An app offers tools to Aithra with an exported bound service. Aithra finds
it, lists its tools, and shows them in Settings → Actions; the provider is
off until the user switches it on, and every call needs a tap on a card.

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
  with `json` = `{"tools":[{"name","description","inputSchema"}]}`, the shape
  of MCP's `tools/list`. Request `what = 2` (call): `Bundle` with `name` and
  `arguments` (a JSON object as a string); reply `json` =
  `{"content":[{"type":"text","text":"..."}],"isError":false}`, the shape of
  MCP's `tools/call`.
- `inputSchema` uses the subset above. A tool outside it is left out and
  reported in Settings.
- Aithra waits for each reply until the provider answers, its process
  stops, or the user presses Stop. A provider that works for long reports
  progress in its own UI and answers when done.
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
