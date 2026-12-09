import '../../tool.dart';
import 'share_text.dart';

class ShareProvider extends ToolProvider {
  const ShareProvider();

  @override
  String get id => 'share';
  @override
  String get title => 'Share';
  @override
  String get description => 'Send text to another app';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [ShareText()];
}
