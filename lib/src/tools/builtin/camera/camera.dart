import '../../tool.dart';
import 'open_camera.dart';

class CameraProvider extends ToolProvider {
  const CameraProvider();

  @override
  String get id => 'camera';
  @override
  String get title => 'Camera';
  @override
  String get description => 'Photos and videos';
  @override
  bool get builtIn => true;
  @override
  List<Tool> get tools => const [OpenCamera()];
  @override
  Map<String, Object?> get handlerIntent => stillCamera;
}

/// MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA and _VIDEO_CAMERA open the
/// camera app ready to shoot, saving to its own gallery.
const stillCamera = {'action': 'android.media.action.STILL_IMAGE_CAMERA'};
const videoCamera = {'action': 'android.media.action.VIDEO_CAMERA'};
