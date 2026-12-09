import '../../tool.dart';
import 'draft_email.dart';

class EmailProvider extends ToolProvider {
  const EmailProvider();

  @override
  String get id => 'email';
  @override
  String get title => 'Email';
  @override
  String get description => 'Emails';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [DraftEmail()];
  @override
  Map<String, Object?> get handlerIntent => const {
    'action': 'android.intent.action.SENDTO',
    'uri': 'mailto:',
  };
}
