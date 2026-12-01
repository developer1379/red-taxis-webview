import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/domain/place.dart';
import '../domain/booking_draft.dart';
import '../domain/quote.dart';
import '../domain/vehicle_type.dart';

/// Holds the in-progress [BookingDraft] for the whole flow. Every booking
/// screen watches `bookingDraftProvider` and mutates it through these setters —
/// the draft is the single source of truth threaded from Home → confirm.
class BookingDraftController extends Notifier<BookingDraft> {
  @override
  BookingDraft build() => _initial();

  void setPickup(Place place) =>
      state = state.copyWith(pickup: place, quote: null);

  void setDropoff(Place place) =>
      state = state.copyWith(dropoff: place, quote: null);

  void setVias(List<Place> vias) =>
      state = state.copyWith(vias: vias, quote: null);

  /// Selecting a different vehicle invalidates the current quote (price varies
  /// by class) so the review screen refetches.
  ///
  /// The passenger count is not entered by the customer: it is the vehicle's
  /// capacity (Saloon 4, MPV 6), so the quote and booking are priced for a full
  /// vehicle of that class.
  void setVehicle(String vehicleId) {
    final v = vehicleById(vehicleId);
    state = state.copyWith(
      vehicleId: v.id,
      passengers: v.capacity,
      quote: null,
    );
  }

  /// Re-points the chosen vehicle at the current class list (after the server
  /// list loads, `saloon` becomes class `1`) without losing the customer's pick.
  void syncVehicle() => setVehicle(state.vehicleId);

  void setPassengers(int passengers) =>
      state = state.copyWith(passengers: passengers.clamp(1, 8), quote: null);

  /// [scheduledFor] null = ASAP. Changing the time invalidates the quote.
  void setSchedule(DateTime? scheduledFor) =>
      state = state.copyWith(scheduledFor: scheduledFor, quote: null);

  void setPaymentMethod(String method) =>
      state = state.copyWith(paymentMethod: method);

  void setQuote(Quote quote) => state = state.copyWith(quote: quote);

  /// Clears the draft — called after a booking is submitted or abandoned.
  void reset() => state = _initial();

  static BookingDraft _initial() => BookingDraft(
    vehicleId: kVehicleTypes.first.id,
    passengers: kVehicleTypes.first.capacity,
  );
}

final bookingDraftProvider =
    NotifierProvider<BookingDraftController, BookingDraft>(
      BookingDraftController.new,
    );
