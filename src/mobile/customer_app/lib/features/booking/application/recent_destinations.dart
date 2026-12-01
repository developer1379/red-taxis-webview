import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/domain/place.dart';
import '../../activity/application/activity_controller.dart';

/// The customer's most recent distinct drop-off places, newest first, for
/// one-tap rebooking from Home. Only places with a postcode or coordinates are
/// offered, because a place without either can't be priced reliably.
final recentDestinationsProvider = Provider<List<Place>>((ref) {
  final bookings = ref.watch(activityControllerProvider).valueOrNull;
  if (bookings == null) return const [];

  final sorted = [...bookings]
    ..sort((a, b) => b.scheduledFor.compareTo(a.scheduledFor));

  final seen = <String>{};
  final out = <Place>[];
  for (final b in sorted) {
    final p = b.dropoff;
    final hasPostcode = (p.postcode ?? '').trim().isNotEmpty;
    final hasCoords = p.lat != null && p.lng != null;
    if (p.description.trim().isEmpty || !(hasPostcode || hasCoords)) continue;
    if (!seen.add(p.description.trim().toLowerCase())) continue;
    out.add(p);
    if (out.length == 3) break;
  }
  return out;
});
