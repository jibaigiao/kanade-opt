import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../src/rust/api/music.dart' as api;
import '../ui/glass.dart';

/// 液态玻璃画质档位：
/// - [GlassQuality.premium]：高画质（完整折射透镜 + 粘连融合）
/// - [GlassQuality.standard]：轻量透镜（轻量着色器亮边，无 SDF 同步纹理开销）
/// - [GlassQuality.minimal]：精简毛玻璃（纯模糊回退，零自定义着色器）
class GlassQualityController extends ChangeNotifier {
  GlassQualityController() : mode = _parse(api.getPref(key: _key)) {
    KanadeGlass.preferredQuality = mode;
  }

  static const _key = 'glass_quality';

  GlassQuality mode;

  static GlassQuality _parse(String? v) => switch (v) {
    'standard' => GlassQuality.standard,
    'minimal' => GlassQuality.minimal,
    _ => GlassQuality.premium,
  };

  void setMode(GlassQuality q) {
    if (mode == q) return;
    mode = q;
    KanadeGlass.preferredQuality = q;
    api.setPref(key: _key, value: q.name);
    notifyListeners();
  }
}
