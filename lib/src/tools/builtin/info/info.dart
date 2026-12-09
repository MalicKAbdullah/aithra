import '../../tool.dart';
import 'calculate.dart';
import 'get_datetime.dart';

class InfoProvider extends ToolProvider {
  const InfoProvider();

  @override
  String get id => 'info';
  @override
  String get title => 'Math and time';
  @override
  String get description => 'Exact sums, the date and time';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [Calculate(), GetDateTime()];
}
