import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:intl/intl.dart';

import '../../../core/domain/place.dart';
import '../../../core/domain/place_label.dart';
import '../../../core/location/location_service.dart';
import '../../../core/location/reverse_geocoder.dart';
import '../../../core/router/route_paths.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/widgets.dart';
import '../../activity/application/activity_controller.dart';
import '../../activity/domain/booking_summary.dart';
import '../application/booking_draft_controller.dart';
import '../application/recent_destinations.dart';
import '../application/vehicle_types_controller.dart';
import '../domain/booking_draft.dart';
import '../domain/vehicle_type.dart';
import 'booking_routes.dart';
import 'widgets/home_drawer.dart';
import 'widgets/vehicle_icon.dart';
import '../../tracking/data/track_log.dart';

/// Home: a full-screen map with the booking sheet on top. Pick a vehicle, say
/// when, set pickup and drop-off (search, current location or map pin), then
/// continue to the review step. The hamburger opens the account drawer.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  static const _fallbackCenter = LatLng(51.0382, -2.2718); // Gillingham

  final _scaffoldKey = GlobalKey<ScaffoldState>();
  GoogleMapController? _map;
  bool _locating = false;
  bool _locationFailed = false;

  @override
  void initState() {
    super.initState();
    // Like Uber/Rapido: work out where the customer is straight away so the
    // only thing left to ask is "Where to?".
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ref.read(bookingDraftProvider).pickup == null) {
        _useCurrentLocation(silent: true);
      }
    });
  }

  @override
  void dispose() {
    _map?.dispose();
    super.dispose();
  }

  void _moveCameraTo(Place? place) {
    if (place?.lat == null || place?.lng == null) return;
    _map?.animateCamera(
      CameraUpdate.newLatLngZoom(LatLng(place!.lat!, place.lng!), 15),
    );
  }

  Set<Marker> _markers(Place? pickup, Place? dropoff) {
    Marker? marker(String id, Place? p, double hue) {
      if (p?.lat == null || p?.lng == null) return null;
      return Marker(
        markerId: MarkerId(id),
        position: LatLng(p!.lat!, p.lng!),
        icon: BitmapDescriptor.defaultMarkerWithHue(hue),
      );
    }

    final pickupMarker = marker('pickup', pickup, BitmapDescriptor.hueGreen);
    final dropoffMarker = marker('dropoff', dropoff, BitmapDescriptor.hueRed);
    return {
      if (pickupMarker != null) pickupMarker,
      if (dropoffMarker != null) dropoffMarker,
    };
  }

  Future<void> _useCurrentLocation({bool silent = false}) async {
    if (_locating) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _locating = true);
    try {
      final result = await ref.read(locationServiceProvider).currentPosition();
      if (!mounted) return;
      if (!result.isGranted) {
        setState(() => _locationFailed = true);
        if (silent) return;
        final blocked = result.status == LocationStatus.deniedForever;
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              blocked
                  ? 'Location is turned off for First Taxis. Enable it in Settings, or enter your pickup address.'
                  : 'Location is unavailable. Enter your pickup address instead.',
            ),
            action: blocked
                ? SnackBarAction(
                    label: 'Settings',
                    onPressed: () =>
                        ref.read(locationServiceProvider).openSettings(),
                  )
                : null,
          ),
        );
        return;
      }
      final pos = result.position!;
      final place =
          await reverseGeocode(pos.latitude, pos.longitude) ??
          Place(
            description: 'Current location',
            addressLine:
                '${pos.latitude.toStringAsFixed(5)}, ${pos.longitude.toStringAsFixed(5)}',
            lat: pos.latitude,
            lng: pos.longitude,
          );
      if (!mounted) return;
      setState(() => _locationFailed = false);
      ref.read(bookingDraftProvider.notifier).setPickup(place);
    } catch (_) {
      if (mounted) setState(() => _locationFailed = true);
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  /// One tap on a recent destination: set it and jump to the confirm screen
  /// (or ask for pickup first when location is off).
  void _useRecent(Place place) {
    final notifier = ref.read(bookingDraftProvider.notifier);
    notifier.setDropoff(place);
    if (ref.read(bookingDraftProvider).pickup == null) {
      context.push(Routes.addressSearch, extra: 'pickup');
    } else {
      context.push(Routes.bookingReview);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(vehicleTypesProvider);
    final draft = ref.watch(bookingDraftProvider);
    final theme = Theme.of(context);

    ref.listen(bookingDraftProvider.select((d) => d.pickup), (prev, next) {
      if (next != null && next != prev) _moveCameraTo(next);
    });

    return Scaffold(
      key: _scaffoldKey,
      drawer: const HomeDrawer(),
      body: Stack(
        children: [
          Positioned.fill(
            child: MapView(
              initial: const CameraPosition(target: _fallbackCenter, zoom: 13),
              markers: _markers(draft.pickup, draft.dropoff),
              onMapCreated: (c) {
                _map = c;
                _moveCameraTo(draft.pickup);
              },
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Material(
                    color: Colors.white,
                    shape: const CircleBorder(),
                    elevation: 3,
                    child: IconButton(
                      icon: const Icon(Icons.menu, color: Colors.black),
                      tooltip: 'Menu',
                      onPressed: () => _scaffoldKey.currentState?.openDrawer(),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Material(
                    color: Colors.white,
                    shape: const CircleBorder(),
                    elevation: 3,
                    child: IconButton(
                      icon: const Icon(Icons.receipt_long_outlined,
                          color: Colors.black),
                      tooltip: 'My bookings',
                      onPressed: () => context.push(Routes.activity),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: _BookingSheet(
              draft: draft,
              locating: _locating,
              locationFailed: _locationFailed,
              recents: ref.watch(recentDestinationsProvider),
              active: ref.watch(currentBookingsProvider),
              onOpenBooking: (b) {
                if (b.isOngoing) {
                  TrackLog.tapped(b.id, 'home', status: b.status);
                  context.push('${Routes.tracking}/${b.id}', extra: b);
                } else {
                  context.push('${Routes.bookingDetail}/${b.id}');
                }
              },
              onAllBookings: () => context.push(Routes.activity),
              onVehicle: (id) =>
                  ref.read(bookingDraftProvider.notifier).setVehicle(id),
              onWhereTo: () =>
                  context.push(Routes.addressSearch, extra: 'dropoff'),
              onEditPickup: () =>
                  context.push(Routes.addressSearch, extra: 'pickup'),
              onCurrentLocation: _useCurrentLocation,
              onChooseOnMap: () => context.push(
                kPickOnMapPath,
                extra: draft.pickup == null ? 'pickup' : 'dropoff',
              ),
              onRecent: _useRecent,
              theme: theme,
            ),
          ),
        ],
      ),
    );
  }
}

class _ActiveBookingCard extends StatelessWidget {
  const _ActiveBookingCard({required this.booking, required this.onTap});

  final BookingSummary booking;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final when = booking.isOngoing
        ? booking.statusLabel
        : '${booking.statusLabel} · '
            '${DateFormat('EEE d MMM, HH:mm').format(booking.scheduledFor)}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: AppColors.lightAccentTint,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.brand, width: 1.5),
            ),
            child: Row(
              children: [
                const Icon(Icons.local_taxi, color: Colors.black),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        when,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: Colors.black,
                        ),
                      ),
                      Text(
                        'To ${booking.dropoff.description}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: Colors.black87),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  booking.isOngoing ? 'Track' : 'View',
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: Colors.black,
                  ),
                ),
                const Icon(Icons.chevron_right, color: Colors.black),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BookingSheet extends StatelessWidget {
  const _BookingSheet({
    required this.draft,
    required this.locating,
    required this.locationFailed,
    required this.recents,
    required this.active,
    required this.onOpenBooking,
    required this.onAllBookings,
    required this.onVehicle,
    required this.onWhereTo,
    required this.onEditPickup,
    required this.onCurrentLocation,
    required this.onChooseOnMap,
    required this.onRecent,
    required this.theme,
  });

  final BookingDraft draft;
  final bool locating;
  final bool locationFailed;
  final List<Place> recents;
  final List<BookingSummary> active;
  final ValueChanged<BookingSummary> onOpenBooking;
  final VoidCallback onAllBookings;
  final ValueChanged<String> onVehicle;
  final VoidCallback onWhereTo;
  final VoidCallback onEditPickup;
  final VoidCallback onCurrentLocation;
  final VoidCallback onChooseOnMap;
  final ValueChanged<Place> onRecent;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    final Place? pickup = draft.pickup;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.62;

    final pickupText = pickup != null
        ? _text(pickup)
        : locating
        ? 'Finding your location…'
        : locationFailed
        ? 'Set your pickup location'
        : 'Pickup location';

    return Container(
      width: double.infinity,
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x33000000),
            blurRadius: 18,
            offset: Offset(0, -4),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Live and upcoming bookings come first so a customer who just
              // booked can always find and track them from Home.
              for (final b in active.take(1))
                _ActiveBookingCard(booking: b, onTap: () => onOpenBooking(b)),
              if (active.length > 1)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: onAllBookings,
                    child: Text('View all ${active.length} active bookings'),
                  ),
                ),
              // The one thing the customer has to do: say where to.
              Material(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(16),
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: onWhereTo,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 16,
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.search, color: Colors.black, size: 26),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Where to?',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        InkWell(
                          onTap: onChooseOnMap,
                          borderRadius: BorderRadius.circular(20),
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.map_outlined, size: 20),
                                const SizedBox(width: 4),
                                Text(
                                  'Map',
                                  style: theme.textTheme.labelLarge?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              _AddressRow(
                iconColor: AppColors.success,
                value: pickupText,
                loading: locating,
                onTap: onEditPickup,
                onLocate: onCurrentLocation,
              ),
              const SizedBox(height: 6),
              _VehicleRow(
                vehicles: kVehicleTypes,
                selectedId: vehicleById(draft.vehicleId).id,
                onSelect: onVehicle,
              ),
              if (recents.isNotEmpty) ...[
                const SizedBox(height: 10),
                for (final p in recents)
                  InkWell(
                    onTap: () => onRecent(p),
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Row(
                        children: [
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.history, size: 20),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              p.description,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  static String _text(Place p) => placeLabel(p);
}

/// Vehicle choices. Two classes share the width; more scroll sideways so names
/// like "Exclusive MPV" never get squeezed.
class _VehicleRow extends StatelessWidget {
  const _VehicleRow({
    required this.vehicles,
    required this.selectedId,
    required this.onSelect,
  });

  final List<VehicleType> vehicles;
  final String selectedId;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    Widget card(VehicleType v) => _VehicleCard(
          vehicle: v,
          selected: v.id == selectedId,
          onTap: () => onSelect(v.id),
        );

    if (vehicles.length <= 2) {
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final v in vehicles)
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(right: v == vehicles.last ? 0 : 8),
                  child: card(v),
                ),
              ),
          ],
        ),
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final v in vehicles)
              Padding(
                padding: EdgeInsets.only(right: v == vehicles.last ? 0 : 8),
                child: SizedBox(width: 132, child: card(v)),
              ),
          ],
        ),
      ),
    );
  }
}

class _VehicleCard extends StatelessWidget {
  const _VehicleCard({
    required this.vehicle,
    required this.selected,
    required this.onTap,
  });

  final VehicleType vehicle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.lightAccentTint
              : theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? AppColors.brand : theme.colorScheme.outline,
            width: selected ? 2 : 1,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            VehicleIcon(vehicle: vehicle, height: 30),
            const SizedBox(height: 4),
            Text(
              vehicle.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            Text(
              vehicle.description,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 8.5, height: 1.15),
            ),
          ],
        ),
      ),
    );
  }
}

class _AddressRow extends StatelessWidget {
  const _AddressRow({
    required this.iconColor,
    required this.value,
    required this.loading,
    required this.onTap,
    required this.onLocate,
  });

  final Color iconColor;
  final String value;
  final bool loading;
  final VoidCallback onTap;
  final VoidCallback onLocate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Row(
          children: [
            Icon(Icons.circle, size: 14, color: iconColor),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (loading)
              const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.black,
                ),
              )
            else
              IconButton(
                icon: const Icon(Icons.my_location, size: 20),
                tooltip: 'Use my current location',
                visualDensity: VisualDensity.compact,
                onPressed: onLocate,
              ),
          ],
        ),
      ),
    );
  }
}
