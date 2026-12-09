import '../../tool.dart';
import 'call.dart';

class PhoneProvider extends ToolProvider {
  const PhoneProvider();

  @override
  String get id => 'phone';
  @override
  String get title => 'Phone';
  @override
  String get description => 'Calls';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [Call()];
  @override
  Map<String, Object?> get handlerIntent => const {
    'action': 'android.intent.action.DIAL',
  };
  @override
  List<String> get permissions => const [callPhone];
}

const callPhone = 'android.permission.CALL_PHONE';
