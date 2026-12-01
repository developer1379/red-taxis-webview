import 'dart:convert';

import 'package:flutter/foundation.dart';

/// A bookable vehicle class. Pure Dart (no widget imports).
///
/// Classes come from `GET /api/v2/public/vehicle-classes` (see
/// `BookingRepository.fetchVehicleClasses`). [defaultVehicleTypes] is only the
/// fallback used until that call succeeds, or when the server can't be reached.
@immutable
class VehicleType {
  const VehicleType({
    required this.id,
    required this.name,
    required this.description,
    required this.capacity,
    required this.icon,
    this.classId,
    this.baseType = '',
    this.surchargePercent = 0,
    this.iconSvg,
  });

  /// Builds a class from one `vehicle-classes` item. Returns null for an item
  /// that is unusable (no id/name) so one bad row can't break the list.
  static VehicleType? fromApi(Map<String, dynamic> m) {
    final rawId = m['id'];
    final name = (m['name'] ?? '').toString().trim();
    if (rawId == null || name.isEmpty) return null;

    final classId = rawId is num ? rawId.toInt() : int.tryParse('$rawId');
    final max = (m['maxPassengers'] is num)
        ? (m['maxPassengers'] as num).toInt()
        : int.tryParse('${m['maxPassengers']}') ?? 4;
    final capacity = max < 1 ? 4 : max;
    final surcharge = (m['effectiveSurchargePercent'] is num)
        ? (m['effectiveSurchargePercent'] as num).toDouble()
        : double.tryParse('${m['effectiveSurchargePercent']}') ?? 0;

    return VehicleType(
      id: '$rawId',
      classId: classId,
      name: name,
      baseType: (m['baseType'] ?? '').toString().trim(),
      description: 'Up to $capacity passengers',
      capacity: capacity,
      icon: (m['iconKey'] ?? '').toString(),
      surchargePercent: surcharge,
      iconSvg: _decodeSvg((m['iconUrl'] ?? '').toString()),
    );
  }

  /// Stable identifier carried on the draft. For server classes this is the
  /// class id as a string; for the built-in fallback it is `saloon` / `mpv`.
  final String id;

  /// Server class id (`vehicle-classes[].id`), or null for the fallback list.
  final int? classId;

  /// Display name, e.g. "Saloon" or "Exclusive MPV".
  final String name;

  /// The base vehicle type this class is built on ("Saloon" / "MPV").
  final String baseType;

  /// One-line description, e.g. "Up to 4 passengers".
  final String description;

  /// Maximum passengers. The ride is quoted and booked for this many.
  final int capacity;

  /// Icon key (`saloon`, `mpv`, `limousine`, `executive`) for the Material
  /// fallback icon.
  final String icon;

  /// Total surcharge over the base fare, in percent (e.g. 50 = +50%).
  final double surchargePercent;

  /// Decoded SVG markup of the server-supplied icon, if any.
  final String? iconSvg;

  /// Value sent as the legacy `vehicleId` string: the base type in lower case
  /// (`saloon` / `mpv`), or [id] when there is none.
  String get legacyKey => baseType.isNotEmpty ? baseType.toLowerCase() : id;

  static String? _decodeSvg(String url) {
    const prefix = 'data:image/svg+xml;base64,';
    if (!url.startsWith(prefix)) return null;
    try {
      final svg = utf8.decode(base64.decode(url.substring(prefix.length)));
      return svg.contains('<svg') ? svg : null;
    } catch (_) {
      return null;
    }
  }
}

/// Fallback classes shown until the server list loads, or if it can't.
const List<VehicleType> defaultVehicleTypes = [
  VehicleType(
    id: 'saloon',
    name: 'Saloon',
    baseType: 'Saloon',
    description: 'Up to 4 passengers',
    capacity: 4,
    icon: 'saloon',
  ),
  VehicleType(
    id: 'mpv',
    name: 'MPV',
    baseType: 'MPV',
    description: 'Up to 6 passengers',
    capacity: 6,
    icon: 'mpv',
    surchargePercent: 50,
  ),
];

/// The current list of bookable classes: the server's once loaded, otherwise
/// [defaultVehicleTypes]. Kept here so the many synchronous lookups
/// ([vehicleById], [kVehicleTypes]) always see the latest list; screens watch
/// `vehicleTypesProvider` to rebuild when it changes.
class VehicleCatalog {
  VehicleCatalog._();

  static List<VehicleType> _all = defaultVehicleTypes;

  static List<VehicleType> get all => _all;

  /// True once a server list has replaced the fallback.
  static bool get isFromServer => !identical(_all, defaultVehicleTypes);

  static void replace(List<VehicleType> classes) {
    if (classes.isNotEmpty) _all = List.unmodifiable(classes);
  }

  static void resetToDefaults() => _all = defaultVehicleTypes;
}

/// The current bookable classes, in display order.
List<VehicleType> get kVehicleTypes => VehicleCatalog.all;

/// Finds a class by [VehicleType.id], also accepting the legacy `saloon` /
/// `mpv` key; returns the first class when nothing matches.
VehicleType vehicleById(String id) {
  final all = VehicleCatalog.all;
  for (final v in all) {
    if (v.id == id) return v;
  }
  final key = id.toLowerCase();
  for (final v in all) {
    if (v.legacyKey == key) return v;
  }
  return all.first;
}
