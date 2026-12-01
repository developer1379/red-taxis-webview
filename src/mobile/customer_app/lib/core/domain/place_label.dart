import 'place.dart';

/// One-line, human-readable address for [p] with no repeated parts.
///
/// A resolved place carries its address twice: [Place.description] (the label)
/// and [Place.addressLine] (street, town). They usually overlap, sometimes with
/// different spellings ("32 Ridgeway Rd" vs "32 Ridgeway Road"), so joining
/// them naively prints the street two or three times.
String placeLabel(Place p) {
  final seen = <String>{};
  final parts = <String>[];

  void add(String raw) {
    for (final seg in raw.split(',')) {
      final text = seg.trim();
      if (text.isEmpty) continue;
      // Only exact repeats (after normalising Rd/Road etc.) are dropped. A town
      // name inside a place name ("Station, Gillingham") is a real, separate part.
      if (seen.add(_key(text))) parts.add(text);
    }
  }

  add(p.description);
  add(p.addressLine);
  return parts.join(', ');
}

const _abbrev = {
  'road': 'rd',
  'street': 'st',
  'avenue': 'ave',
  'lane': 'ln',
  'drive': 'dr',
  'close': 'cl',
  'court': 'ct',
  'place': 'pl',
  'terrace': 'ter',
};

String _key(String s) => s
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9 ]'), ' ')
    .split(RegExp(r'\s+'))
    .where((w) => w.isNotEmpty)
    .map((w) => _abbrev[w] ?? w)
    .join(' ');
