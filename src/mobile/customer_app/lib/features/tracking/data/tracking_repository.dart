import 'dart:async';
import 'package:flutter/foundation.dart';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pusher_channels_flutter/pusher_channels_flutter.dart';

import 'track_log.dart';
import '../../../core/config/app_config.dart';
import '../../../core/network/dio_client.dart';
import '../../../core/session/session_controller.dart';
import '../../../core/domain/driver_directory.dart';
import '../../../core/logging/remote_logger.dart';
import '../../../core/domain/driver_fields.dart';
import '../domain/booking_status.dart';
import '../domain/tracking_state.dart';

/// Tolerant numeric parsing: backends return numbers as num, numeric strings
/// ("51.4"), or null depending on the endpoint. Never throws.
double? _asDouble(dynamic v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.trim());
  return null;
}

int? _asInt(dynamic v) {
  if (v is num) return v.toInt();
  if (v is String) {
    final t = v.trim();
    return int.tryParse(t) ?? double.tryParse(t)?.toInt();
  }
  return null;
}

/// Accepts an ARGB int, a numeric string, or a CSS-style hex ("#2E90FA",
/// "0xFF2E90FA", "2E90FA"). Falls back to the default azure.
int _asColor(dynamic v) {
  const fallback = 0xFF2E90FA;
  if (v is num) {
    final n = v.toInt();
    return n <= 0xFFFFFF ? (0xFF000000 | n) : n;
  }
  if (v is String) {
    var t = v.trim().toLowerCase();
    if (t.isEmpty) return fallback;
    if (t.startsWith('#')) t = t.substring(1);
    if (t.startsWith('0x')) t = t.substring(2);
    final n = int.tryParse(t, radix: 16);
    if (n != null && t.length <= 8) {
      return t.length <= 6 ? (0xFF000000 | n) : n;
    }
  }
  return fallback;
}

/// Source of live booking-tracking updates.
///
/// Real-time (B5/B6): subscribes to the customer's Pusher private channel
/// `private-customer-{userId}` (authed via `POST /api/v2/pusher/auth`) and folds
/// inbound `booking-status` events onto [TrackingState]. The initial state is
/// fetched from `GET /api/v2/customers/me/bookings/{id}`.
///
/// Live driver-GPS movement (B7) is published by the driver app and arrives on
/// the same channel as `driver` data once that integration lands; the UI already
/// renders it when present.
///
/// In the CORS-blocked web preview (`PREVIEW_MOCKS=true`) [watch] emits a
/// realistic time-based progression instead so the screen is demoable offline.
class TrackingRepository {
  TrackingRepository(this._ref);

  final Ref _ref;

  Dio get _dio => _ref.read(dioProvider);

  PusherChannelsFlutter? _pusher;
  Future<void>? _connecting;
  StreamController<Map<String, dynamic>>? _events;

  /// Broadcast stream of decoded `booking-status` event payloads.
  Stream<Map<String, dynamic>> get _statusEvents {
    _events ??= StreamController<Map<String, dynamic>>.broadcast();
    return _events!.stream;
  }

  /// Streams [TrackingState] updates for [bookingId].
  ///
  /// Polls the backend server every 5 seconds for live status updates, driver
  /// assignment, and vehicle telemetry while also listening for real-time Pusher
  /// channel events.
  Stream<TrackingState> watch(String bookingId) async* {
    if (AppConfig.previewMocks) {
      yield* _mockProgression(bookingId);
      return;
    }

    // 1. Fetch current status from the server immediately. A failure here
    // shows "Requested" and lets the 5 s poll fill in the real state, instead
    // of throwing the user onto an error screen.
    TrackLog.step('watch: first fetch');
    var current = await fetchBookingState(bookingId).catchError((
      Object e,
      StackTrace st,
    ) {
      TrackLog.error('watch: first fetch', e, st);
      return TrackingState(
        bookingId: bookingId,
        status: BookingStatus.requested,
      );
    });
    TrackLog.step(
      'watch: first state status=${current.status.name} '
      'driver=${current.driver != null}',
    );
    yield current;

    // Terminal states never change again.
    if (current.status == BookingStatus.completed ||
        current.status == BookingStatus.cancelled) {
      TrackLog.step('watch: already ${current.status.name}, not polling');
      return;
    }

    // 2. Connect Pusher in the background (best effort for immediate push events).
    unawaited(_ensureConnected().catchError((_) {}));

    // Listen for incoming Pusher status events and queue them.
    final pusherQueue = <TrackingState>[];
    StreamSubscription? pusherSub;
    try {
      pusherSub = _statusEvents.listen((data) {
        try {
          final evt = (data['bookingId'] ?? data['BookingId'] ?? '').toString();
          final req = (data['requestId'] ?? data['RequestId'] ?? '').toString();
          if (evt != bookingId && req != bookingId) return;

          DriverDirectory.remember(bookingId, DriverFields.from(data));
          final status = _mapStatus(data['status'] ?? data['Status']);
          TrackLog.step(
            'push: booking-status -> ${status?.name ?? 'unmapped'}',
          );
          if (status != null) {
            current = current.copyWith(
              status: status,
              driver:
                  _parseDriver(data['driver'] ?? data['Driver'], data) ??
                  current.driver,
              etaMinutes:
                  _asInt(data['etaMinutes'] ?? data['eta']) ??
                  current.etaMinutes,
            );
            pusherQueue.add(current);
          }
        } catch (e, st) {
          // A malformed push must never break tracking; the 5s poll recovers.
          TrackLog.error('push: handling event', e, st);
        }
      });

      // 3. Poll backend every 5 seconds until terminal status.
      var pollFailures = 0;
      while (true) {
        await Future<void>.delayed(const Duration(seconds: 5));

        // Flush any Pusher events that arrived during the wait.
        while (pusherQueue.isNotEmpty) {
          final next = pusherQueue.removeAt(0);
          yield next;
          if (next.status == BookingStatus.completed ||
              next.status == BookingStatus.cancelled) {
            return;
          }
        }

        // Active server query every 5 seconds.
        try {
          final serverState = await fetchBookingState(bookingId);
          if (pollFailures > 0) {
            TrackLog.step('poll: recovered after $pollFailures failure(s)');
            pollFailures = 0;
          }
          if (serverState.status != current.status ||
              serverState.driver != current.driver ||
              serverState.etaMinutes != current.etaMinutes) {
            TrackLog.step(
              'poll: ${current.status.name} -> ${serverState.status.name} '
              'driver=${serverState.driver != null} '
              'eta=${serverState.etaMinutes != null}',
            );
            current = serverState;
            yield current;
          }
        } catch (e, st) {
          // Best-effort polling; ignore transient network drops. Log the first
          // failure and then roughly once a minute, not every 5 seconds.
          pollFailures++;
          if (pollFailures == 1 || pollFailures % 12 == 0) {
            TrackLog.error('poll #$pollFailures', e, st);
          }
        }

        if (current.status == BookingStatus.completed ||
            current.status == BookingStatus.cancelled) {
          return;
        }
      }
    } finally {
      TrackLog.step('watch: ended (status=${current.status.name})');
      await pusherSub?.cancel();
    }
  }

  /// Fetches the booking's latest status and driver assignment from the server.
  /// Tries the single-booking endpoint, the customer booking list, and the
  /// core FindById endpoint to ensure resilient resolution across all backend variants.
  Future<TrackingState> fetchBookingState(String bookingId) async {
    Map<String, dynamic>? data;
    String via = 'none';

    // 1. Primary: /api/v2/customers/me/bookings/$bookingId
    try {
      final res = await _dio.get<dynamic>(
        '/api/v2/customers/me/bookings/$bookingId',
      );
      if (res.data != null) {
        if (res.data is Map && res.data['data'] is Map) {
          data = Map<String, dynamic>.from(res.data['data'] as Map);
        } else if (res.data is Map && res.data['value'] is Map) {
          data = Map<String, dynamic>.from(res.data['value'] as Map);
        } else if (res.data is Map) {
          data = Map<String, dynamic>.from(res.data as Map);
        }
      }
      if (data != null && data.isNotEmpty) via = 'booking';
    } catch (e) {
      // Fall through to list or FindById
      TrackLog.warn('fetch: booking endpoint ${_why(e)}');
    }

    // 2. Secondary: search in customer's bookings list /api/v2/customers/me/bookings
    if (data == null || data.isEmpty) {
      try {
        final res = await _dio.get<dynamic>('/api/v2/customers/me/bookings');
        final body = res.data;
        List? list;
        if (body is List) {
          list = body;
        } else if (body is Map) {
          list = (body['data'] is List)
              ? body['data'] as List
              : (body['bookings'] is List
                    ? body['bookings'] as List
                    : (body['value'] is List ? body['value'] as List : null));
        }
        if (list != null) {
          for (final item in list) {
            if (item is Map) {
              final id =
                  (item['id'] ?? item['bookingId'] ?? item['BookingId'] ?? '')
                      .toString();
              if (id == bookingId) {
                data = Map<String, dynamic>.from(item);
                via = 'list';
                break;
              }
            }
          }
        }
      } catch (e) {
        TrackLog.warn('fetch: list endpoint ${_why(e)}');
      }
    }

    // 3. Fallback: /api/Bookings/FindById?bookingId=
    if (data == null || data.isEmpty) {
      try {
        final res = await _dio.get<dynamic>(
          '/api/Bookings/FindById',
          queryParameters: {'bookingId': bookingId},
        );
        if (res.data != null) {
          if (res.data is Map && res.data['data'] is Map) {
            data = Map<String, dynamic>.from(res.data['data'] as Map);
          } else if (res.data is Map) {
            data = Map<String, dynamic>.from(res.data as Map);
          }
          if (data != null && data.isNotEmpty) via = 'findById';
        }
      } catch (e) {
        TrackLog.warn('fetch: findById endpoint ${_why(e)}');
      }
    }

    if (data == null || data.isEmpty) {
      TrackLog.warn(
        'fetch: no endpoint returned the booking; showing requested',
      );
    }

    if (data != null && data.isNotEmpty) {
      try {
        final rawStatus =
            data['status'] ??
            data['Status'] ??
            data['bookingStatus'] ??
            data['BookingStatus'] ??
            data['jobStatus'] ??
            data['JobStatus'];

        final mapped = _mapStatus(rawStatus);
        if (mapped == null) {
          TrackLog.warn('fetch: unknown status value "$rawStatus" via $via');
        }
        final status = mapped ?? BookingStatus.requested;
        var driver = _parseDriver(data['driver'] ?? data['Driver'], data);
        if (_driverStatuses.contains(status)) {
          // The booking payload carries no driver; the dedicated endpoint does.
          final fetched = await fetchDriverDetails(bookingId);
          if (fetched != null) driver = fetched;
        }
        _logDriverShape(bookingId, rawStatus, data, driver);
        DriverDirectory.remember(bookingId, DriverFields.from(data));
        final eta = _asInt(
          data['etaMinutes'] ?? data['eta'] ?? data['durationMinutes'],
        );

        return TrackingState(
          bookingId: bookingId,
          status: status,
          driver: driver,
          etaMinutes: eta,
        );
      } catch (e) {
        // Unexpected payload shape: fall back to "requested"; the next poll
        // retries. Tracking must never throw out of here.
        debugPrint('[Tracking] could not read booking $bookingId: $e');
        TrackLog.error('fetch: reading booking payload (via $via)', e);
      }
    }

    return TrackingState(bookingId: bookingId, status: BookingStatus.requested);
  }

  /// Short, non-personal reason for a failed call: HTTP status or error type.
  static String _why(Object e) {
    if (e is DioException) {
      final code = e.response?.statusCode;
      return code != null ? 'failed HTTP $code' : 'failed ${e.type.name}';
    }
    return 'failed ${e.runtimeType}';
  }

  /// Statuses where a driver exists on the booking (not yet requested/confirmed,
  /// not cancelled).
  static const _driverStatuses = {
    BookingStatus.allocated,
    BookingStatus.arriving,
    BookingStatus.arrived,
    BookingStatus.inProgress,
    BookingStatus.completed,
  };

  /// Fetches the assigned driver via
  /// `GET /api/v2/customers/me/bookings/{id}/driver` and records the details
  /// (phone, plate, vehicle, rating, photo) in the [DriverDirectory].
  ///
  /// Returns the driver (with live position when the API sends one), or null
  /// when no driver is assigned yet or the call fails. Never throws.
  Future<DriverInfo?> fetchDriverDetails(String bookingId) async {
    try {
      final res = await _dio.get<dynamic>(
        '/api/v2/customers/me/bookings/$bookingId/driver',
      );
      final body = res.data;
      Map<String, dynamic>? data;
      if (body is Map && body['data'] is Map) {
        data = Map<String, dynamic>.from(body['data'] as Map);
      } else if (body is Map && body['name'] != null) {
        data = Map<String, dynamic>.from(body);
      }
      if (data == null || data.isEmpty) {
        TrackLog.step('driver: none returned');
        return null;
      }

      final fields = DriverFields.from(<String, dynamic>{'driver': data});
      if (!fields.hasName) {
        TrackLog.warn('driver: response had no readable name');
        return null;
      }
      DriverDirectory.remember(bookingId, fields);

      return DriverInfo(
        name: fields.name!.trim(),
        vehicle: (fields.vehicleMake ?? '').trim().isNotEmpty
            ? fields.vehicleMake!.trim()
            : 'Taxi',
        plate: (fields.plate ?? '').trim(),
        lat: _asDouble(data['lat'] ?? data['latitude']) ?? 0.0,
        lng: _asDouble(data['lng'] ?? data['longitude'] ?? data['lon']) ?? 0.0,
        colorValue: _asColor(data['colorValue'] ?? data['colorCode']),
      );
    } catch (e) {
      debugPrint('[Driver] driver details unavailable for $bookingId: $e');
      TrackLog.warn('driver: details unavailable (${_why(e)})');
      return null;
    }
  }

  final Set<String> _driverShapeLogged = {};

  /// One-off diagnostic: when a booking is past "requested" but no driver could
  /// be read from it, log the payload's FIELD NAMES (never values) so the
  /// backend's driver field names can be matched. Once per booking.
  void _logDriverShape(
    String bookingId,
    dynamic rawStatus,
    Map<String, dynamic> data,
    DriverInfo? driver,
  ) {
    try {
      if (driver != null || _driverShapeLogged.contains(bookingId)) return;
      final status = _mapStatus(rawStatus);
      if (status == null ||
          status == BookingStatus.requested ||
          status == BookingStatus.confirmed) {
        return;
      }
      _driverShapeLogged.add(bookingId);
      final keys = <String>[];
      data.forEach((k, v) {
        if (v is Map) {
          keys.add('$k{${v.keys.join(',')}}');
        } else if (v is List) {
          keys.add('$k[]');
        } else {
          keys.add(k);
        }
      });
      final line =
          'Booking $bookingId status=$rawStatus has no readable driver. Fields: ${keys.join(', ')}';
      debugPrint('[DriverShape] $line');
      RemoteLogger.warn('Driver', line);
    } catch (_) {}
  }

  int? _connectedUserId;

  /// Initialises Pusher once per signed-in user and subscribes to that user's
  /// private channel. A failed attempt is forgotten so the next tracking
  /// screen can retry instead of being stuck with a dead connection.
  Future<void> _ensureConnected() {
    final userId = _ref.read(currentUserProvider)?.userId;
    if (_connecting != null && _connectedUserId != userId) {
      // A different account signed in: drop the old connection first.
      _connecting = null;
      unawaited(_pusher?.disconnect().catchError((_) {}));
    }
    _connectedUserId = userId;
    return _connecting ??= _connect().catchError((Object e, StackTrace st) {
      _connecting = null;
      debugPrint('[Pusher] connect failed: $e');
      TrackLog.error('pusher: connect', e, st);
    });
  }

  /// Turns the backend's `/pusher/auth` reply into the exact shape the native
  /// plugin accepts, or null when it can't be trusted.
  ///
  /// This matters on iOS: the plugin force-casts the reply to
  /// `[String: String]` and force-unwraps `auth`, so an error, an empty map or
  /// any non-string value crashes the whole app. Returning null makes it fail
  /// the subscription quietly instead (the 5 s poll still tracks the trip).
  @visibleForTesting
  static Map<String, String>? safeAuthPayload(dynamic data) {
    try {
      var body = data;
      if (body is String) body = jsonDecode(body);
      if (body is! Map) return null;
      final auth = body['auth'];
      if (auth is! String || auth.isEmpty) return null;
      final out = <String, String>{'auth': auth};
      for (final key in const ['channel_data', 'shared_secret']) {
        final v = body[key];
        if (v == null) continue;
        out[key] = v is String ? v : jsonEncode(v);
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  /// Why [safeAuthPayload] rejected a reply, using only key names / types.
  static String _authRejectReason(dynamic data) {
    try {
      var body = data;
      if (body is String) {
        if (body.isEmpty) return 'empty string';
        body = jsonDecode(body);
      }
      if (body is! Map) return 'reply is ${body.runtimeType}, not a map';
      final auth = body['auth'];
      if (auth == null) {
        return 'no "auth" key (keys: ${body.keys.take(8).join(',')})';
      }
      if (auth is! String) return '"auth" is ${auth.runtimeType}';
      if (auth.isEmpty) return '"auth" is empty';
      return 'unknown';
    } catch (e) {
      return 'unreadable (${e.runtimeType})';
    }
  }

  Future<void> _connect() async {
    final userId = _ref.read(currentUserProvider)?.userId;
    if (userId == null) {
      TrackLog.warn('pusher: not signed in, skipping realtime');
      return; // not signed in — nothing to subscribe to.
    }
    TrackLog.step('pusher: init');

    final config = AppConfig.fromEnvironment();
    final pusher = PusherChannelsFlutter.getInstance();
    _pusher = pusher;

    await pusher.init(
      apiKey: config.pusherKey,
      cluster: config.pusherCluster,
      onEvent: _onEvent,
      onConnectionStateChange: (previous, current) {
        TrackLog.step('pusher: $previous -> $current');
      },
      onSubscriptionSucceeded: (channelName, data) {
        TrackLog.step('pusher: subscribed');
      },
      onError: (message, code, error) {
        debugPrint('[Pusher] error: $message ($code) $error');
        TrackLog.warn('pusher: error code=$code ${_clip(message)}');
      },
      onSubscriptionError: (message, error) {
        debugPrint('[Pusher] subscription error: $message $error');
        TrackLog.warn('pusher: subscription error ${_clip(message)}');
      },
      onAuthorizer: (channelName, socketId, options) async {
        // Must never throw or return a bad shape — see [safeAuthPayload].
        TrackLog.step('pusher: auth request');
        try {
          final res = await _dio.post<dynamic>(
            '/api/v2/pusher/auth',
            data: {'socketId': socketId, 'channelName': channelName},
          );
          final payload = safeAuthPayload(res.data);
          if (payload == null) {
            TrackLog.warn(
              'pusher: auth reply rejected: ${_authRejectReason(res.data)} '
              '(HTTP ${res.statusCode}); subscription skipped',
            );
          } else {
            TrackLog.step('pusher: auth ok');
          }
          return payload;
        } catch (e) {
          debugPrint('[Pusher] auth failed: $e');
          TrackLog.warn('pusher: auth call ${_why(e)}; subscription skipped');
          return null;
        }
      },
    );

    TrackLog.step('pusher: subscribe + connect');
    await pusher.subscribe(channelName: 'private-customer-$userId');
    await pusher.connect();
    TrackLog.step('pusher: connect called');
  }

  static String _clip(String s) {
    final t = s.replaceAll('\n', ' ');
    return t.length > 120 ? '${t.substring(0, 120)}…' : t;
  }

  void _onEvent(PusherEvent event) {
    // Event names only (never the payload): they show what the server sends.
    if (!event.eventName.startsWith('pusher_internal')) {
      TrackLog.step('pusher: event ${event.eventName}');
    }
    if (event.eventName != 'booking-status') return;
    final raw = event.data;
    if (raw == null || (raw is String && raw.isEmpty)) return;
    try {
      final map = raw is String
          ? jsonDecode(raw) as Map<String, dynamic>
          : Map<String, dynamic>.from(raw as Map);
      _events?.add(map);
    } catch (e, st) {
      // Ignore malformed payloads.
      TrackLog.error('pusher: decoding booking-status', e, st);
    }
  }

  /// Submits a cancellation for the tracked booking (B4).
  Future<void> cancelBooking(String id) async {
    await _dio.post<dynamic>('/api/v2/customers/me/bookings/$id/cancel');
  }

  /// Releases the Pusher connection (called when tracking is no longer needed).
  Future<void> dispose() async {
    TrackLog.step('pusher: disconnect');
    try {
      await _pusher?.disconnect();
    } catch (e) {
      /* best-effort */
      TrackLog.warn('pusher: disconnect ${_why(e)}');
    }
    await _events?.close();
    _events = null;
    _connecting = null;
  }

  BookingStatus? _mapStatus(dynamic raw) {
    if (raw == null) return null;
    final s = raw.toString().trim().toLowerCase();

    // Handle numeric status codes (Ace Taxis / server enum values)
    final n = int.tryParse(s);
    if (n != null) {
      if (n == 0 || n == 100) return BookingStatus.requested;
      if (n == 1) return BookingStatus.confirmed;
      if (n == 2 || n == 2000) return BookingStatus.allocated;
      if (n == 3005) return BookingStatus.arrived;
      if (n == 3006) return BookingStatus.inProgress;
      if (n == 3) return BookingStatus.arrived;
      if (n == 4) return BookingStatus.inProgress;
      if (n == 5 || n == 6) return BookingStatus.completed;
      if (n == -1 || n == 7 || n == 8) return BookingStatus.cancelled;
    }

    if (s == 'requested' ||
        s == 'request_sent' ||
        s == 'pending' ||
        s == 'new' ||
        s.contains('request')) {
      return BookingStatus.requested;
    }
    if (s == 'confirmed' || s == 'accepted') {
      return BookingStatus.confirmed;
    }
    if (s == 'allocated' ||
        s.contains('allocat') ||
        s == 'driver_assigned' ||
        s == 'assigned' ||
        s == 'dispatched') {
      return BookingStatus.allocated;
    }
    if (s == 'arriving' ||
        s == 'on_the_way' ||
        s == 'on_way' ||
        s.contains('en_route') ||
        s.contains('enroute') ||
        s.contains('heading')) {
      return BookingStatus.arriving;
    }
    if (s == 'arrived' || s == 'at_pickup' || s == 'waiting') {
      return BookingStatus.arrived;
    }
    if (s == 'inprogress' ||
        s == 'in_progress' ||
        s == 'in-progress' ||
        s == 'on_trip' ||
        s == 'ontrip' ||
        s == 'pob' ||
        s == 'picked_up' ||
        s.contains('trip')) {
      return BookingStatus.inProgress;
    }
    if (s == 'completed' || s == 'finished' || s == 'done' || s == 'complete') {
      return BookingStatus.completed;
    }
    if (s == 'cancelled' ||
        s == 'canceled' ||
        s == 'rejected' ||
        s == 'declined' ||
        s == 'void') {
      return BookingStatus.cancelled;
    }
    return null;
  }

  DriverInfo? _parseDriver(dynamic d, [Map<String, dynamic>? parent]) {
    String? name;
    String vehicle = '';
    String plate = '';
    double lat = 0.0;
    double lng = 0.0;
    int colorValue = 0xFF2E90FA;

    if (d is Map) {
      final m = Map<String, dynamic>.from(d);
      name =
          m['name']?.toString() ??
          m['fullName']?.toString() ??
          m['fullname']?.toString() ??
          m['FullName']?.toString();
      vehicle =
          (m['vehicle'] ??
                  m['vehicleModel'] ??
                  m['VehicleModel'] ??
                  m['model'] ??
                  '')
              .toString();
      plate =
          (m['plate'] ??
                  m['vehicleReg'] ??
                  m['VehicleReg'] ??
                  m['regNumber'] ??
                  m['RegNumber'] ??
                  '')
              .toString();
      lat = _asDouble(m['lat'] ?? m['latitude']) ?? 0.0;
      lng = _asDouble(m['lng'] ?? m['longitude'] ?? m['lon']) ?? 0.0;
      colorValue = _asColor(
        m['colorValue'] ?? m['colorCode'] ?? m['ColorCode'] ?? m['color'],
      );
    }

    if ((name == null || name.isEmpty) && parent != null) {
      name =
          parent['driverName']?.toString() ??
          parent['driver_name']?.toString() ??
          parent['DriverName']?.toString() ??
          parent['driver']?.toString();
      if (name != null && name.startsWith('{')) {
        name = null;
      }
      vehicle =
          (parent['vehicleModel'] ??
                  parent['VehicleModel'] ??
                  parent['vehicle'] ??
                  parent['vehicleName'] ??
                  parent['vehicleType'] ??
                  '')
              .toString();
      plate =
          (parent['vehicleReg'] ??
                  parent['VehicleReg'] ??
                  parent['plate'] ??
                  parent['registration'] ??
                  parent['regNumber'] ??
                  '')
              .toString();
      lat =
          _asDouble(
            parent['driverLat'] ?? parent['driver_lat'] ?? parent['DriverLat'],
          ) ??
          lat;
      lng =
          _asDouble(
            parent['driverLng'] ?? parent['driver_lng'] ?? parent['DriverLng'],
          ) ??
          lng;
    }

    if (name == null || name.trim().isEmpty) return null;

    return DriverInfo(
      name: name.trim(),
      vehicle: vehicle.isNotEmpty ? vehicle.trim() : 'Saloon Taxi',
      plate: plate.trim(),
      lat: lat,
      lng: lng,
      colorValue: colorValue,
    );
  }

  // ── Preview-only mock progression (PREVIEW_MOCKS=true) ────────────────────
  static const double _pickupLat = 51.0058;
  static const double _pickupLng = -2.1916;
  static const DriverInfo _mockDriver = DriverInfo(
    name: 'James Carter',
    vehicle: 'Toyota Prius',
    plate: 'AC21 TXI',
    lat: 51.0142,
    lng: -2.2080,
    colorValue: 0xFF2E90FA,
  );

  Stream<TrackingState> _mockProgression(String bookingId) async* {
    yield TrackingState(bookingId: bookingId, status: BookingStatus.requested);
    await Future<void>.delayed(const Duration(seconds: 2));
    yield TrackingState(bookingId: bookingId, status: BookingStatus.confirmed);
    await Future<void>.delayed(const Duration(seconds: 2));
    yield TrackingState(
      bookingId: bookingId,
      status: BookingStatus.allocated,
      driver: _mockDriver,
      etaMinutes: 6,
    );
    await Future<void>.delayed(const Duration(seconds: 2));
    yield TrackingState(
      bookingId: bookingId,
      status: BookingStatus.arriving,
      driver: _mockDriver.copyWith(lat: _pickupLat, lng: _pickupLng),
      etaMinutes: 1,
    );
    await Future<void>.delayed(const Duration(seconds: 2));
    yield TrackingState(
      bookingId: bookingId,
      status: BookingStatus.arrived,
      driver: _mockDriver.copyWith(lat: _pickupLat, lng: _pickupLng),
      etaMinutes: 0,
    );
  }
}

/// Singleton repository provider.
final trackingRepositoryProvider = Provider<TrackingRepository>(
  (ref) => TrackingRepository(ref),
);
