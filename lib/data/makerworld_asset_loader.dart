import 'package:flutter/services.dart';
import '../models/kumiko_project.dart';
import 'makerworld_templates.dart';

/// Loads and caches the official MakerWorld `.3mf` templates bundled in `assets/makerworld/`.
class MakerWorldAssetLoader {
  static final Map<String, Uint8List> _cache = {};

  static Future<Uint8List> loadAsset(String assetPath) async {
    final cached = _cache[assetPath];
    if (cached != null) return cached;
    final data = await rootBundle.load(assetPath);
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    _cache[assetPath] = bytes;
    return bytes;
  }

  static Future<Uint8List> loadFrameTemplate(PanelConfig config) {
    final spec = MakerWorldProfileSpec.forConfig(config);
    return loadAsset(spec.assetPath);
  }

  static Future<Uint8List> loadInsertsTemplate() {
    return loadAsset(MakerWorldInsertsSpec.assetPath);
  }

  /// Pre-seed cache (useful in pure-Dart tests reading directly from disk).
  static void seedCache(String assetPath, Uint8List bytes) {
    _cache[assetPath] = bytes;
  }
}
