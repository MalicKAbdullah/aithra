import '../../tool.dart';

class SaveNote extends Tool {
  const SaveNote();

  @override
  String get name => 'save_note';
  @override
  String get description => 'Save text as a file in a place the user picks.';
  @override
  String get title => 'Save as a file';
  @override
  String verb(Map<String, Object?> a) => 'Save';
  @override
  String get blurb => 'Save text as a file in a folder you choose.';
  @override
  ToolRisk get risk => ToolRisk.confirm;
  @override
  Map<String, Object?> get inputSchema => objectSchema(
    {
      'file_name': stringProp('File name, for example shopping.txt.'),
      'text': stringProp('The text to save.'),
    },
    required: ['file_name', 'text'],
  );

  @override
  String summary(Map<String, Object?> a) => '${a['file_name']}';

  @override
  Future<ToolResult> run(
    ToolEnv env,
    Map<String, Object?> a,
    RunContext context,
  ) async {
    final r = await env.device('note.save', a);
    if (!r.ok) {
      return ToolResult.failed(
        r.text,
        Failure(
          r.problem == 'cancelled' ? 'Not saved' : 'Couldn’t save the file.',
          retry: true,
        ),
      );
    }
    return ToolResult.ok(
      r.text,
      Outcome(OutcomeKind.completed, 'Saved ${a['file_name']}'),
    );
  }
}
