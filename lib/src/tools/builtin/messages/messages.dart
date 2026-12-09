import '../../tool.dart';
import 'draft_text.dart';

class MessagesProvider extends ToolProvider {
  const MessagesProvider();

  @override
  String get id => 'messages';
  @override
  String get title => 'Messages';
  @override
  String get description => 'Texts';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [DraftText()];
  @override
  Map<String, Object?> get handlerIntent => const {
    'action': 'android.intent.action.MAIN',
    'categories': ['android.intent.category.APP_MESSAGING'],
  };
  @override
  List<String> get permissions => const [sendSms];
}

const sendSms = 'android.permission.SEND_SMS';
