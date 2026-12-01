import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../domain/vehicle_type.dart';

/// A vehicle class's picture: the server-supplied SVG when there is one,
/// otherwise a Material glyph chosen from the class's icon key.
class VehicleIcon extends StatelessWidget {
  const VehicleIcon({super.key, required this.vehicle, this.height = 30});

  final VehicleType vehicle;
  final double height;

  @override
  Widget build(BuildContext context) {
    final svg = vehicle.iconSvg;
    if (svg != null) {
      // The server's icons are 120x60 side-on car drawings.
      return SvgPicture.string(
        svg,
        height: height,
        width: height * 2,
        fit: BoxFit.contain,
        placeholderBuilder: (_) => SizedBox(height: height, width: height * 2),
      );
    }
    return Icon(_fallback(vehicle.icon), size: height);
  }

  static IconData _fallback(String key) => switch (key) {
    'mpv' => Icons.airport_shuttle_outlined,
    'limousine' => Icons.local_taxi_outlined,
    'executive' => Icons.directions_car_filled,
    _ => Icons.directions_car_outlined,
  };
}
