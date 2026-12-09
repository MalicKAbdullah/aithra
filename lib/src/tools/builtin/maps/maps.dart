import '../../tool.dart';
import 'find_place.dart';
import 'navigate.dart';

class MapsProvider extends ToolProvider {
  const MapsProvider();

  @override
  String get id => 'maps';
  @override
  String get title => 'Maps';
  @override
  String get description => 'Places and directions';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [Navigate(), FindPlace()];
  @override
  Map<String, Object?> get handlerIntent => geoSearch('0');
}

/// A geo URI search, which every maps app takes
/// (developer.android.com/guide/components/intents-common#Maps).
Map<String, Object?> geoSearch(String query) => {
  'action': 'android.intent.action.VIEW',
  'uri': 'geo:0,0?q=${Uri.encodeComponent(query)}',
};
