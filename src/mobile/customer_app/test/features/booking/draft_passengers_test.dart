import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:customer_app/features/booking/application/booking_draft_controller.dart';

void main() {
  test('passenger count follows the vehicle: Saloon 4, MPV 6', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(bookingDraftProvider.notifier);

    // Default vehicle is Saloon, priced for 4.
    expect(c.read(bookingDraftProvider).vehicleId, 'saloon');
    expect(c.read(bookingDraftProvider).passengers, 4);

    n.setVehicle('mpv');
    expect(c.read(bookingDraftProvider).passengers, 6);

    n.setVehicle('saloon');
    expect(c.read(bookingDraftProvider).passengers, 4);
  });

  test('reset returns to Saloon with 4 passengers', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(bookingDraftProvider.notifier);

    n.setVehicle('mpv');
    n.reset();

    expect(c.read(bookingDraftProvider).vehicleId, 'saloon');
    expect(c.read(bookingDraftProvider).passengers, 4);
  });

  test('changing vehicle clears the old quote so it is re-fetched', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final n = c.read(bookingDraftProvider.notifier);

    n.setVehicle('mpv');
    expect(c.read(bookingDraftProvider).quote, isNull);
  });
}
