import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:go_router/go_router.dart';

import '../../../core/config/app_config.dart';
import '../../../core/domain/place.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/router/route_paths.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/utils/format.dart';
import '../../../core/widgets/widgets.dart';
import '../../payment/presentation/payment_routes.dart';
import '../application/booking_draft_controller.dart';
import '../application/booking_submitter.dart';
import '../application/quote_controller.dart';
import '../application/vehicle_types_controller.dart';
import '../data/route_service.dart';
import '../domain/booking_draft.dart';
import '../domain/quote.dart';
import '../domain/vehicle_type.dart';
import 'widgets/payment_options.dart';
import 'widgets/widgets.dart';

/// One-screen confirm: route map, vehicle class, schedule, payment method and
/// fare quote. "Book now" submits the request straight from here (no separate
/// payment step) and drops ASAP rides directly onto live tracking.
class BookingReviewScreen extends ConsumerStatefulWidget {
  const BookingReviewScreen({super.key});

  @override
  ConsumerState<BookingReviewScreen> createState() =>
      _BookingReviewScreenState();
}

class _BookingReviewScreenState extends ConsumerState<BookingReviewScreen> {
  GoogleMapController? _mapController;
  Set<Polyline> _polylines = {};
  List<LatLng> _routePoints = [];
  bool _booking = false;

  @override
  void initState() {
    super.initState();
    // Fetch quote and road driving route once first frame is up
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(quoteControllerProvider.notifier).refresh();
      _loadRoute();
    });
  }

  Future<void> _loadRoute() async {
    final draft = ref.read(bookingDraftProvider);
    if (!draft.hasRoute) return;

    const routeService = RouteService();
    final p = routeService.resolvePlaceDetails(draft.pickup!);
    final d = routeService.resolvePlaceDetails(draft.dropoff!);

    final start = LatLng(p.lat ?? 51.0382, p.lng ?? -2.2718);
    final end = LatLng(d.lat ?? 51.4414, d.lng ?? -2.5973);

    final routeData = await routeService.fetchRoute(start, end);
    if (!mounted) return;

    setState(() {
      _routePoints = routeData.points;
      _polylines = {
        Polyline(
          polylineId: const PolylineId('ride_route'),
          points: routeData.points,
          color: const Color(0xFFFE2020), // First Taxis Brand Red
          width: 5,
          startCap: Cap.roundCap,
          endCap: Cap.roundCap,
          jointType: JointType.round,
        ),
      };
    });

    _fitMapBounds(routeData.points);
  }

  void _fitMapBounds(List<LatLng> points) {
    if (_mapController == null || points.isEmpty) return;

    double minLat = points.first.latitude;
    double maxLat = points.first.latitude;
    double minLng = points.first.longitude;
    double maxLng = points.first.longitude;

    for (final pt in points) {
      if (pt.latitude < minLat) minLat = pt.latitude;
      if (pt.latitude > maxLat) maxLat = pt.latitude;
      if (pt.longitude < minLng) minLng = pt.longitude;
      if (pt.longitude > maxLng) maxLng = pt.longitude;
    }

    final bounds = LatLngBounds(
      southwest: LatLng(minLat, minLng),
      northeast: LatLng(maxLat, maxLng),
    );

    // Pickup and destination can be (almost) the same point; fitting bounds to a
    // zero-size box over-zooms into blank tiles, so centre on it at street level.
    final tiny =
        (maxLat - minLat).abs() < 0.0005 && (maxLng - minLng).abs() < 0.0005;
    try {
      if (tiny) {
        _mapController!.animateCamera(
          CameraUpdate.newLatLngZoom(
            LatLng((minLat + maxLat) / 2, (minLng + maxLng) / 2),
            15,
          ),
        );
      } else {
        _mapController!.animateCamera(
          CameraUpdate.newLatLngBounds(bounds, 48.0),
        );
      }
    } catch (_) {
      // The map can report a zero size while the screen is still animating in.
    }
  }

  void _onMapCreated(GoogleMapController controller) {
    _mapController = controller;
    if (_routePoints.isNotEmpty) {
      Future.delayed(const Duration(milliseconds: 300), () {
        if (mounted) _fitMapBounds(_routePoints);
      });
    }
  }

  CameraPosition _initialCamera(BookingDraft draft) {
    const routeService = RouteService();
    final p = draft.pickup != null
        ? routeService.resolvePlaceDetails(draft.pickup!)
        : null;
    final d = draft.dropoff != null
        ? routeService.resolvePlaceDetails(draft.dropoff!)
        : null;

    if (p?.lat != null && d?.lat != null) {
      final centerLat = (p!.lat! + d!.lat!) / 2;
      final centerLng = (p.lng! + d.lng!) / 2;
      final dist = RouteService.haversineDistanceMiles(
        p.lat!,
        p.lng!,
        d.lat!,
        d.lng!,
      );
      final zoom = dist > 35 ? 8.5 : (dist > 15 ? 10.5 : 12.5);
      return CameraPosition(target: LatLng(centerLat, centerLng), zoom: zoom);
    }

    return const CameraPosition(target: LatLng(51.0058, -2.1916), zoom: 12);
  }

  void _selectVehicle(String id) {
    ref.read(bookingDraftProvider.notifier).setVehicle(id);
    ref.read(quoteControllerProvider.notifier).refresh();
  }

  Future<void> _pickSchedule() async {
    final draft = ref.read(bookingDraftProvider);
    final now = DateTime.now();
    final initial = draft.scheduledFor ?? now.add(const Duration(minutes: 30));

    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: now,
      lastDate: now.add(const Duration(days: 90)),
    );
    if (date == null || !mounted) return;

    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (time == null || !mounted) return;

    var scheduled = DateTime(
      date.year,
      date.month,
      date.day,
      time.hour,
      time.minute,
    );
    // Guard against a past time on today's date.
    if (scheduled.isBefore(now)) {
      scheduled = now.add(const Duration(minutes: 15));
    }

    ref.read(bookingDraftProvider.notifier).setSchedule(scheduled);
    ref.read(quoteControllerProvider.notifier).refresh();
  }

  void _setAsap() {
    ref.read(bookingDraftProvider.notifier).setSchedule(null);
    ref.read(quoteControllerProvider.notifier).refresh();
  }

  /// Submits the booking and lands on live tracking (ASAP) or the confirmation
  /// summary (scheduled). Details stay on the draft if anything fails, so Retry
  /// re-sends exactly what the customer entered.
  Future<void> _book() async {
    if (_booking) return;
    final messenger = ScaffoldMessenger.of(context);
    final router = GoRouter.of(context);
    setState(() => _booking = true);
    try {
      final draft = ref.read(bookingDraftProvider);
      final result = await submitBooking(ref);
      if (!mounted) return;

      // Pre-pay at booking for card / Apple Pay. Cash + account skip checkout.
      // If payment isn't completed the request still stands; the customer can
      // settle it from their bookings.
      final method = draft.paymentMethod;
      if (method == 'card' || method == 'applePay') {
        final paid = await context.push<bool>(
          paymentCheckoutPath,
          extra: PaymentCheckoutArgs(
            bookingRef: result.requestId,
            amount: draft.quote?.priceCash ?? 0,
            method: method == 'applePay'
                ? PaymentMethodKind.applePay
                : PaymentMethodKind.card,
          ),
        );
        if (!mounted) return;
        if (paid != true) {
          messenger.showSnackBar(
            const SnackBar(
              content: Text(
                'Payment not completed. You can pay from your bookings.',
              ),
            ),
          );
        }
      }

      if (draft.isAsap) {
        ref.read(bookingDraftProvider.notifier).reset();
        // Home underneath, tracking on top, so Back returns to Home.
        router.go(Routes.home);
        router.push(
          '${Routes.tracking}/${result.requestId}',
          extra: result.summary,
        );
      } else {
        router.go(Routes.bookingConfirm, extra: result.requestId);
      }
    } catch (e) {
      if (!mounted) return;
      if (e is ApiException && e.isNetwork) {
        final retry = await showConfirmDialog(
          context,
          title: "Couldn't send your booking",
          message:
              'We could not reach the office. Your details are saved. '
              'Check your connection and try again.',
          confirmLabel: 'Retry',
          cancelLabel: 'Not now',
        );
        if (retry && mounted) {
          setState(() => _booking = false);
          await _book();
          return;
        }
      } else {
        final msg = e is ApiException && e.message.isNotEmpty
            ? e.message
            : "Couldn't send your booking. Please try again.";
        messenger.showSnackBar(SnackBar(content: Text(msg)));
      }
    } finally {
      if (mounted) setState(() => _booking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(vehicleTypesProvider);
    final draft = ref.watch(bookingDraftProvider);
    final quoteAsync = ref.watch(quoteControllerProvider);
    final theme = Theme.of(context);
    final config = AppConfig.fromEnvironment();
    final whenHour = (draft.scheduledFor ?? DateTime.now()).hour;
    final outOfHours = config.isOutsideOperatingHours(whenHour);

    return AppScaffold(
      title: 'Confirm ride',
      leading: IconButton(
        icon: const Icon(Icons.arrow_back),
        tooltip: MaterialLocalizations.of(context).backButtonTooltip,
        onPressed: () {
          if (context.canPop()) {
            context.pop();
          } else {
            context.go(Routes.home);
          }
        },
      ),
      padded: false,
      body: ListView(
        children: [
          // Route map with live route polyline and pickup/destination markers
          SizedBox(
            height: 170,
            child: MapView(
              markers: _markers(draft),
              polylines: _polylines,
              initial: _initialCamera(draft),
              onMapCreated: _onMapCreated,
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _RouteSummary(
                  draft: draft,
                  onEditPickup: () =>
                      context.push(Routes.addressSearch, extra: 'pickup'),
                  onEditDropoff: () =>
                      context.push(Routes.addressSearch, extra: 'dropoff'),
                ),
                const SizedBox(height: AppSpacing.xl),

                _VehicleTile(
                  selectedId: draft.vehicleId,
                  onSelect: _selectVehicle,
                ),
                const SizedBox(height: AppSpacing.xl),

                Text('When', style: theme.textTheme.titleMedium),
                const SizedBox(height: AppSpacing.md),
                _ScheduleSelector(
                  scheduledFor: draft.scheduledFor,
                  onAsap: _setAsap,
                  onPick: _pickSchedule,
                ),
                if (outOfHours) ...[
                  const SizedBox(height: AppSpacing.md),
                  const OutOfHoursNote(),
                ],
                const SizedBox(height: AppSpacing.xl),

                _QuoteCard(
                  quoteAsync: quoteAsync,
                  paymentMethod: draft.paymentMethod,
                  officePhone: config.supportPhone,
                  onRetry: () =>
                      ref.read(quoteControllerProvider.notifier).refresh(),
                ),
              ],
            ),
          ),
        ],
      ),
      bottomBar: Builder(
        builder: (context) {
          final quote = quoteAsync.valueOrNull;
          final price = quote == null
              ? null
              : (draft.paymentMethod == 'account'
                    ? quote.priceAccount
                    : quote.priceCash);
          final vehicle = vehicleById(draft.vehicleId).name;
          final label = price == null
              ? 'Book $vehicle'
              : '${draft.isAsap ? 'Book $vehicle now' : 'Schedule $vehicle'}'
                    ' · ${Fmt.money(price)}';
          // Payment sits right above the button so it is always visible, never
          // scrolled out of sight before the customer books.
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PaymentMethodTile(enabled: !_booking),
              const SizedBox(height: AppSpacing.sm),
              AppButton(
                label: label,
                onPressed: quote == null || _booking ? null : _book,
                isLoading: quoteAsync.isLoading || _booking,
              ),
            ],
          );
        },
      ),
    );
  }

  Set<Marker> _markers(BookingDraft draft) {
    const routeService = RouteService();
    final p = draft.pickup != null
        ? routeService.resolvePlaceDetails(draft.pickup!)
        : null;
    final d = draft.dropoff != null
        ? routeService.resolvePlaceDetails(draft.dropoff!)
        : null;

    final markers = <Marker>{};
    if (p?.lat != null && p?.lng != null) {
      markers.add(
        Marker(
          markerId: const MarkerId('pickup'),
          position: LatLng(p!.lat!, p.lng!),
          icon: BitmapDescriptor.defaultMarkerWithHue(
            BitmapDescriptor.hueGreen,
          ),
          infoWindow: InfoWindow(title: 'Pickup', snippet: p.description),
        ),
      );
    }
    if (d?.lat != null && d?.lng != null) {
      markers.add(
        Marker(
          markerId: const MarkerId('dropoff'),
          position: LatLng(d!.lat!, d.lng!),
          icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed),
          infoWindow: InfoWindow(title: 'Destination', snippet: d.description),
        ),
      );
    }
    return markers;
  }
}

class _RouteSummary extends StatelessWidget {
  const _RouteSummary({
    required this.draft,
    required this.onEditPickup,
    required this.onEditDropoff,
  });

  final BookingDraft draft;
  final VoidCallback onEditPickup;
  final VoidCallback onEditDropoff;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppCard(
      child: Column(
        children: [
          _routeRow(
            theme,
            icon: Icons.my_location,
            label: 'Pickup',
            place: draft.pickup,
            onEdit: onEditPickup,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: Divider(height: 1, color: theme.colorScheme.outlineVariant),
          ),
          _routeRow(
            theme,
            icon: Icons.location_on,
            label: 'Destination',
            place: draft.dropoff,
            onEdit: onEditDropoff,
          ),
        ],
      ),
    );
  }

  Widget _routeRow(
    ThemeData theme, {
    required IconData icon,
    required String label,
    required Place? place,
    required VoidCallback onEdit,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: theme.colorScheme.primary),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: theme.textTheme.labelSmall),
              const SizedBox(height: AppSpacing.xs),
              Text(
                place?.description ?? 'Not set',
                style: theme.textTheme.bodyMedium,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        IconButton(
          icon: const Icon(Icons.edit_outlined, size: 20),
          tooltip: 'Edit ${label.toLowerCase()}',
          visualDensity: VisualDensity.compact,
          onPressed: onEdit,
        ),
      ],
    );
  }
}

/// Compact "Saloon · Up to 4 passengers  Change" row. The vehicle was already
/// chosen on Home, so Confirm only offers a quick change via a bottom sheet.
class _VehicleTile extends StatelessWidget {
  const _VehicleTile({
    required this.selectedId,
    required this.onSelect,
  });

  final String selectedId;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final v = vehicleById(selectedId);
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.md),
      onTap: () async {
        final picked = await showModalBottomSheet<String>(
          context: context,
          showDragHandle: true,
          builder: (ctx) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final o in kVehicleTypes)
                  ListTile(
                    leading: VehicleIcon(vehicle: o, height: 26),
                    title: Text(o.name),
                    subtitle: Text(o.description),
                    trailing: o.id == v.id
                        ? const Icon(Icons.check_circle)
                        : null,
                    onTap: () => Navigator.of(ctx).pop(o.id),
                  ),
                const SizedBox(height: AppSpacing.sm),
              ],
            ),
          ),
        );
        if (picked != null && picked != v.id) onSelect(picked);
      },
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Row(
          children: [
            VehicleIcon(vehicle: v, height: 28),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    v.name,
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  Text(v.description, style: theme.textTheme.bodySmall),
                ],
              ),
            ),
            Text('Change', style: theme.textTheme.labelMedium),
            const Icon(Icons.chevron_right, size: 20),
          ],
        ),
      ),
    );
  }
}


class _ScheduleSelector extends StatelessWidget {
  const _ScheduleSelector({
    required this.scheduledFor,
    required this.onAsap,
    required this.onPick,
  });

  final DateTime? scheduledFor;
  final VoidCallback onAsap;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    final isAsap = scheduledFor == null;
    return Row(
      children: [
        Expanded(
          child: _ScheduleChip(label: 'Now', selected: isAsap, onTap: onAsap),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          flex: 2,
          child: _ScheduleChip(
            icon: Icons.schedule,
            label: isAsap ? 'Schedule for later' : Fmt.dateTime(scheduledFor!),
            selected: !isAsap,
            onTap: onPick,
          ),
        ),
      ],
    );
  }
}

class _ScheduleChip extends StatelessWidget {
  const _ScheduleChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.md,
        ),
        decoration: BoxDecoration(
          color: selected
              ? scheme.primary.withValues(alpha: 0.08)
              : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(
            color: selected ? scheme.primary : Colors.transparent,
            width: selected ? 1.5 : 0,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 18, color: scheme.primary),
              const SizedBox(width: AppSpacing.sm),
            ],
            Flexible(
              child: Text(
                label,
                style: theme.textTheme.labelMedium,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuoteCard extends StatelessWidget {
  const _QuoteCard({
    required this.quoteAsync,
    required this.paymentMethod,
    required this.officePhone,
    required this.onRetry,
  });

  final AsyncValue<Quote?> quoteAsync;
  final String paymentMethod;
  final String officePhone;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // A genuine quote failure (network/server/no-postcode) blocks booking and
    // offers a "Call office" fallback — not just a retry row.
    return quoteAsync.when(
      loading: () => const AppCard(
        child: SizedBox(
          height: 72,
          child: LoadingView(message: 'Getting your fare…'),
        ),
      ),
      error: (err, _) =>
          QuoteUnavailableCard(officePhone: officePhone, onRetry: onRetry),
      data: (quote) {
        if (quote == null) {
          return AppCard(
            child: _QuoteError(
              message:
                  'No fare yet. Set pickup and destination to get a price.',
              onRetry: onRetry,
            ),
          );
        }
        return AppCard(child: _buildFare(theme, quote));
      },
    );
  }

  Widget _buildFare(ThemeData theme, Quote quote) {
    final price = paymentMethod == 'account'
        ? quote.priceAccount
        : quote.priceCash;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Estimated fare', style: theme.textTheme.labelSmall),
              const SizedBox(height: AppSpacing.xs),
              Text(Fmt.money(price), style: theme.textTheme.displayMedium),
              const SizedBox(height: AppSpacing.xs),
              Text(
                [
                  if (quote.durationText.isNotEmpty) quote.durationText,
                  if (quote.mileageText.isNotEmpty) quote.mileageText,
                ].join('  •  '),
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
        Icon(Icons.receipt_long_outlined, color: theme.colorScheme.primary),
      ],
    );
  }
}

class _QuoteError extends StatelessWidget {
  const _QuoteError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(Icons.error_outline, color: theme.colorScheme.error),
        const SizedBox(width: AppSpacing.md),
        Expanded(child: Text(message, style: theme.textTheme.bodySmall)),
        TextButton(onPressed: onRetry, child: const Text('Retry')),
      ],
    );
  }
}
