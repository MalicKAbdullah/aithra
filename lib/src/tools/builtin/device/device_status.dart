import '../../tool.dart';
import 'device.dart';

class DeviceStatus extends Tool {
  const DeviceStatus();

  @override
  String get name => 'device_status';
  @override
  String get description =>
      'Tells the battery level, charging, power saver and free storage.';
  @override
  String get title => 'Check the phone';
  @override
  String verb(Map<String, Object?> a) => 'Check';
  @override
  String get blurb => 'Check the battery, charging and storage.';
  @override
  ToolRisk get risk => ToolRisk.readOnly;
  @override
  Map<String, Object?> get inputSchema => objectSchema({});

  @override
  String summary(Map<String, Object?> a) => 'Battery and storage';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final r = await env.device('device.status', {});
    if (!r.ok) return deviceFailed(r, 'Couldn’t read the battery.');
    final d = r.data;
    return ToolResult.ok(
      r.text,
      Outcome(
        OutcomeKind.read,
        'Battery ${d['battery']}%',
        detail: [
          if (d['charging']! as bool) 'Charging',
          if (d['saver']! as bool) 'Power saver on',
          '${(d['freeGb']! as num).toStringAsFixed(1)} of '
              '${(d['totalGb']! as num).toStringAsFixed(0)} GB free',
        ].join(' · '),
      ),
    );
  }
}
