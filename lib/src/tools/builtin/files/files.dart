import '../../tool.dart';
import 'save_note.dart';

class FilesProvider extends ToolProvider {
  const FilesProvider();

  @override
  String get id => 'files';
  @override
  String get title => 'Files';
  @override
  String get description => 'Save text as a file';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [SaveNote()];
  @override
  Map<String, Object?> get handlerIntent => const {
    'action': 'android.intent.action.CREATE_DOCUMENT',
    'type': 'text/plain',
    'categories': ['android.intent.category.OPENABLE'],
  };
}
