import '../../tool.dart';
import '../device/device.dart';
import 'do_not_disturb.dart';

class DndProvider extends ToolProvider {
  const DndProvider();

  @override
  String get id => 'dnd';
  @override
  String get title => 'Do Not Disturb';
  @override
  String get description => 'Silence the phone';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [DoNotDisturb()];
  @override
  List<SpecialAccess> get access => const [dndAccess];
}
