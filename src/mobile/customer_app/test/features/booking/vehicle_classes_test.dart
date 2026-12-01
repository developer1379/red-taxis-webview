import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:customer_app/features/booking/application/booking_draft_controller.dart';
import 'package:customer_app/features/booking/domain/vehicle_type.dart';

String _svgUri(String svg) =>
    'data:image/svg+xml;base64,${base64Encode(utf8.encode(svg))}';

/// Rows shaped like `GET /api/v2/public/vehicle-classes`.
List<VehicleType> _serverClasses() {
  Map<String, dynamic> row(int id, String name, String base, int max,
          double surcharge, String icon, int order) =>
      {
        'id': id,
        'name': name,
        'baseType': base,
        'minPassengers': 1,
        'maxPassengers': max,
        'effectiveSurchargePercent': surcharge,
        'iconKey': icon,
        'iconUrl': _svgUri('<svg xmlns="http://www.w3.org/2000/svg"/>'),
        'isActive': true,
        'sortOrder': order,
      };
  return [
    for (final r in [
      row(1, 'Saloon', 'Saloon', 4, 0, 'saloon', 0),
      row(2, 'MPV', 'MPV', 6, 50, 'mpv', 1),
      row(3, 'Exclusive MPV', 'MPV', 6, 140, 'limousine', 100),
      row(4, 'Saloon Plus', 'Saloon', 4, 20, 'executive', 100),
    ])
      VehicleType.fromApi(r)!,
  ];
}

void main() {
  tearDown(VehicleCatalog.resetToDefaults);

  test('API rows become classes with capacity, surcharge and SVG icon', () {
    final v = _serverClasses();
    expect(v.map((e) => e.name),
        ['Saloon', 'MPV', 'Exclusive MPV', 'Saloon Plus']);
    expect(v.map((e) => e.capacity), [4, 6, 6, 4]);
    expect(v[2].surchargePercent, 140);
    expect(v[2].classId, 3);
    expect(v[0].iconSvg, contains('<svg'));
    expect(v[2].description, 'Up to 6 passengers');
  });

  test('a row with no id or name is skipped, a bad icon is ignored', () {
    expect(VehicleType.fromApi({'name': 'No id'}), isNull);
    expect(VehicleType.fromApi({'id': 9, 'name': '  '}), isNull);
    final v = VehicleType.fromApi(
        {'id': 9, 'name': 'X', 'maxPassengers': 4, 'iconUrl': 'nope'})!;
    expect(v.iconSvg, isNull);
  });

  test('legacy saloon/mpv keys still find the right server class', () {
    VehicleCatalog.replace(_serverClasses());
    expect(vehicleById('saloon').classId, 1);
    expect(vehicleById('mpv').classId, 2);
    expect(vehicleById('3').name, 'Exclusive MPV');
    expect(vehicleById('unknown').classId, 1);
    // Exclusive MPV is still an MPV for the legacy key.
    expect(vehicleById('3').legacyKey, 'mpv');
  });

  test('passengers follow the chosen server class', () {
    VehicleCatalog.replace(_serverClasses());
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(bookingDraftProvider.notifier);

    n.setVehicle('2');
    expect(c.read(bookingDraftProvider).passengers, 6);
    n.setVehicle('4');
    expect(c.read(bookingDraftProvider).passengers, 4);
    expect(c.read(bookingDraftProvider).vehicleId, '4');
  });

  test('a pick made before the list loaded is kept after it loads', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(bookingDraftProvider.notifier);

    n.setVehicle('mpv'); // fallback list
    VehicleCatalog.replace(_serverClasses());
    n.syncVehicle();

    final d = c.read(bookingDraftProvider);
    expect(d.vehicleId, '2');
    expect(d.passengers, 6);
  });
}
