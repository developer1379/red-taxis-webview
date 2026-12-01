import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/session/session_controller.dart';
import '../../activity/application/activity_controller.dart';
import '../../activity/data/activity_repository.dart';
import '../../activity/domain/booking_summary.dart';
import '../data/booking_repository.dart';
import '../domain/vehicle_type.dart';
import 'booking_draft_controller.dart';
import 'quote_controller.dart';

/// Result of a successful booking request.
class BookingSubmission {
  const BookingSubmission({required this.requestId, required this.summary});

  final String requestId;

  /// Local summary of what was booked; handed to the tracking screen so it can
  /// render instantly while live state loads.
  final BookingSummary summary;
}

/// Builds the request from the current draft, submits it and records it in the
/// activity list. Shared by the one-screen review flow. Throws whatever
/// [BookingRepository.createRequest] throws so the caller can offer a retry;
/// the draft is never reset on failure, so a retry re-sends identical details.
Future<BookingSubmission> submitBooking(WidgetRef ref) async {
  final draft = ref.read(bookingDraftProvider);
  final repo = ref.read(bookingRepositoryProvider);
  final user = ref.read(currentUserProvider);

  final body = <String, dynamic>{
    'pickup': {
      'description': draft.pickup?.description,
      'postcode': draft.pickup?.postcode,
      'lat': draft.pickup?.lat,
      'lng': draft.pickup?.lng,
    },
    'destination': {
      'description': draft.dropoff?.description,
      'postcode': draft.dropoff?.postcode,
      'lat': draft.dropoff?.lat,
      'lng': draft.dropoff?.lng,
    },
    'vias': draft.vias
        .map(
          (p) => {
            'description': p.description,
            'postcode': p.postcode,
            'lat': p.lat,
            'lng': p.lng,
          },
        )
        .toList(),
    // `vehicleId` keeps the old Saloon/MPV key; `vehicleClassId` is the exact
    // server class (e.g. Saloon Plus), so both are sent.
    'vehicleId': vehicleById(draft.vehicleId).legacyKey,
    if (vehicleById(draft.vehicleId).classId != null)
      'vehicleClassId': vehicleById(draft.vehicleId).classId,
    'passengers': draft.passengers,
    'scheduledFor': draft.scheduledFor?.toUtc().toIso8601String(),
    'asap': draft.isAsap,
    'paymentMethod': draft.paymentMethod,
    'accountNo': draft.paymentMethod == 'account'
        ? user?.username
        : kCashAccountNo,
    'quote': draft.quote == null
        ? null
        : {
            'priceCash': draft.quote!.priceCash,
            'priceAccount': draft.quote!.priceAccount,
          },
  };

  final result = await repo.createRequest(body);

  final summary = BookingSummary(
    id: result.requestId,
    pickup: draft.pickup!,
    dropoff: draft.dropoff!,
    scheduledFor: draft.scheduledFor ?? DateTime.now(),
    status: result.status.isNotEmpty ? result.status : 'requested',
    price:
        (draft.paymentMethod == 'account'
            ? draft.quote?.priceAccount
            : draft.quote?.priceCash) ??
        0.0,
    vehicleName: vehicleById(draft.vehicleId).name,
    passengers: draft.passengers,
    paymentMethod: draft.paymentMethod,
  );

  // Best effort: the booking already exists server-side, so a failure to cache
  // it locally must not surface as "booking failed".
  try {
    await ref.read(activityRepositoryProvider).recordBooking(summary);
    ref.invalidate(activityControllerProvider);
  } catch (_) {}

  return BookingSubmission(requestId: result.requestId, summary: summary);
}
