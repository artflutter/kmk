import 'dart:ui';

class FilamentPreset {
  final String name;
  final String brand;
  final Color color;
  const FilamentPreset({required this.name, required this.brand, required this.color});
  String get hex => '#${color.toARGB32().toRadixString(16).substring(2).toUpperCase()}';
}

/// Recommended Bambu Lab PLA Matte filament colors from the Kumiko guide
const List<FilamentPreset> kBambuMattePresets = [
  FilamentPreset(name: 'Latte Brown', brand: 'Bambu PLA Matte', color: Color(0xFFD3B7A7)),
  FilamentPreset(name: 'Caramel', brand: 'Bambu PLA Matte', color: Color(0xFFAE835B)),
  FilamentPreset(name: 'Dark Brown', brand: 'Bambu PLA Matte', color: Color(0xFF543E30)),
  FilamentPreset(name: 'Terracotta', brand: 'Bambu PLA Matte', color: Color(0xFF9E492C)),
  FilamentPreset(name: 'Dark Red', brand: 'Bambu PLA Matte', color: Color(0xFF8C2D2B)),
  FilamentPreset(name: 'Marine Blue', brand: 'Bambu PLA Matte', color: Color(0xFF0078BF)),
  FilamentPreset(name: 'Dark Blue', brand: 'Bambu PLA Matte', color: Color(0xFF1E3A5F)),
  FilamentPreset(name: 'Ivory White', brand: 'Bambu PLA Matte', color: Color(0xFFF3EFE6)),
  FilamentPreset(name: 'Charcoal Black', brand: 'Bambu PLA Matte', color: Color(0xFF1F1F21)),
  FilamentPreset(name: 'Sakura Pink', brand: 'Bambu PLA Matte', color: Color(0xFFE8AFCF)),
  FilamentPreset(name: 'Desert Tan', brand: 'Bambu PLA Matte', color: Color(0xFFE8DBB7)),
  FilamentPreset(name: 'Dark Green', brand: 'Bambu PLA Matte', color: Color(0xFF3E6B48)),
  FilamentPreset(name: 'Lemon Yellow', brand: 'Bambu PLA Matte', color: Color(0xFFE8C840)),
  FilamentPreset(name: 'Ash Gray', brand: 'Bambu PLA Matte', color: Color(0xFF9B9EA0)),
];

/// Full wood & kumiko color swatch palette ported from kumikodesigner.com
const List<Color> kKumikoSwatches = [
  Color(0xFF574D47),
  Color(0xFF6E635C),
  Color(0xFF847870),
  Color(0xFF9B8E85),
  Color(0xFFB1A39A),
  Color(0xFFC8B9AE),
  Color(0xFFDECEC3),
  Color(0xFF797745),
  Color(0xFF8B8853),
  Color(0xFF9D9961),
  Color(0xFFAFAA70),
  Color(0xFFC0BA7E),
  Color(0xFFD2CB8C),
  Color(0xFFE4DC9A),
  Color(0xFFCAA90D),
  Color(0xFFD3B62C),
  Color(0xFFDCC34C),
  Color(0xFFE5D16B),
  Color(0xFFEDDE8A),
  Color(0xFFF6EBAA),
  Color(0xFFFFF8C9),
  Color(0xFFAF6C0E),
  Color(0xFFBA802B),
  Color(0xFFC69448),
  Color(0xFFD1A866),
  Color(0xFFDCBC83),
  Color(0xFFE8D0A0),
  Color(0xFFF3E4BD),
  Color(0xFF9E492C),
  Color(0xFFAB603B),
  Color(0xFFB8764A),
  Color(0xFFC58D59),
  Color(0xFFD1A468),
  Color(0xFFDEBA77),
  Color(0xFFEBD186),
  Color(0xFF884764),
  Color(0xFF985A6E),
  Color(0xFFA86D78),
  Color(0xFFB88082),
  Color(0xFFC8928C),
  Color(0xFFD8A596),
  Color(0xFFE8B8A0),
  Color(0xFF543E30),
  Color(0xFF644836),
  Color(0xFF74523B),
  Color(0xFF855C41),
  Color(0xFF956647),
  Color(0xFFA5704C),
  Color(0xFFB57A52),
  Color(0xFF2D1E16),
  Color(0xFF3C281E),
  Color(0xFF4B3225),
  Color(0xFF5A3C2D),
  Color(0xFF694635),
  Color(0xFF78503C),
  Color(0xFF875A44),
  Color(0xFF55231E),
  Color(0xFF69352C),
  Color(0xFF7D463A),
  Color(0xFF915849),
  Color(0xFFA56957),
  Color(0xFFB97B65),
  Color(0xFFCD8C73),
  Color(0xFF6B6058),
  Color(0xFF7F736A),
  Color(0xFF93867C),
  Color(0xFFA79A8F),
  Color(0xFFBBADA1),
  Color(0xFFD0C1B4),
  Color(0xFF8D8A57),
  Color(0xFFA19D69),
  Color(0xFFB5B07C),
  Color(0xFFC9C38E),
  Color(0xFFDDD6A0),
  Color(0xFFF1EAB3),
  Color(0xFFD5B632),
  Color(0xFFDFC357),
  Color(0xFFEAD07C),
  Color(0xFFF4DDA1),
  Color(0xFFFBE8C0),
  Color(0xFFFFF3DF),
  Color(0xFFC1863A),
  Color(0xFFD2A468),
  Color(0xFFDDB483),
  Color(0xFFE7C69F),
  Color(0xFFF0D9BB),
  Color(0xFFB35E3F),
  Color(0xFFC87453),
  Color(0xFFDD8A67),
  Color(0xFFEAA482),
  Color(0xFFF0BC9D),
  Color(0xFFF6D5B8),
  Color(0xFFAD6F80),
  Color(0xFFC28492),
  Color(0xFFD799A4),
  Color(0xFFE4B0B8),
  Color(0xFFEFC7CC),
  Color(0xFFF8DFE0),
  Color(0xFF6B4E3D),
  Color(0xFF856B53),
  Color(0xFFA07B5F),
  Color(0xFFBB8C6B),
  Color(0xFFD69E77),
  Color(0xFFEEB083),
  Color(0xFF3C2A20),
  Color(0xFF4B362A),
  Color(0xFF5A4234),
  Color(0xFF694E3E),
  Color(0xFF785A48),
  Color(0xFF876652),
  Color(0xFF6D342C),
  Color(0xFF85453A),
  Color(0xFF9D5648),
  Color(0xFFB56756),
  Color(0xFFCD7864),
  Color(0xFFE58972),
];

String colorToHex(Color c) => '#${c.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';

Color colorFromHex(String hex, {Color fallback = const Color(0xFF543E30)}) {
  final clean = hex.replaceAll('#', '').trim();
  if (clean.length == 6) {
    final v = int.tryParse('FF$clean', radix: 16);
    if (v != null) return Color(v);
  } else if (clean.length == 8) {
    final v = int.tryParse(clean, radix: 16);
    if (v != null) return Color(v);
  }
  return fallback;
}

String nearestFilamentName(Color c) {
  FilamentPreset best = kBambuMattePresets.first;
  double bestDist = double.infinity;
  for (final p in kBambuMattePresets) {
    final dr = (c.r - p.color.r) * 255;
    final dg = (c.g - p.color.g) * 255;
    final db = (c.b - p.color.b) * 255;
    final d = dr * dr + dg * dg + db * db;
    if (d < bestDist) { bestDist = d; best = p; }
  }
  return bestDist < 1200 ? best.name : colorToHex(c);
}
