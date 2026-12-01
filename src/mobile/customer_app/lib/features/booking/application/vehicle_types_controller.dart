import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/booking_repository.dart';
import '../domain/vehicle_type.dart';
import 'booking_draft_controller.dart';

/// Loads the bookable vehicle classes from the server once (kept alive after a
/// success; retried the next time a screen asks after a failure).
///
/// On success the shared [VehicleCatalog] is replaced, and the draft's chosen
/// vehicle is re-pointed at the matching server class so its passenger count
/// follows the class. On failure the built-in Saloon/MPV list stays in place so
/// booking is never blocked.
final vehicleTypesProvider = FutureProvider.autoDispose<List<VehicleType>>((
  ref,
) async {
  try {
    final classes = await ref
        .read(bookingRepositoryProvider)
        .fetchVehicleClasses();
    if (classes.isNotEmpty) {
      VehicleCatalog.replace(classes);
      ref.read(bookingDraftProvider.notifier).syncVehicle();
      ref.keepAlive();
    }
  } catch (_) {
    // Keep whatever list we already have (fallback or earlier server list).
  }
  return VehicleCatalog.all;
});
