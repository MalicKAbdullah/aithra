import '../../tool.dart';
import 'calculate.dart';

class InfoProvider extends ToolProvider {
  const InfoProvider();

  @override
  String get id => 'info';
  @override
  String get title => 'Calculator';
  @override
  String get description => 'Exact sums';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [Calculate()];
}
