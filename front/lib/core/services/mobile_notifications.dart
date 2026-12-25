import 'dart:ui' show DartPluginRegistrant;

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;

import '../models/social_models.dart';
import 'push_messaging.dart';

/// Push recibido con la app cerrada o en segundo plano. Corre en un isolate
/// aparte; el sistema ya mostró el aviso y aquí solo se programa el recordatorio.
@pragma('vm:entry-point')
Future<void> _onBackgroundPush(RemoteMessage message) async {
  DartPluginRegistrant.ensureInitialized();
  await MobileNotifications.instance.remindFromPush(message.data);
}

class MobileNotifications {
  MobileNotifications(this._plugin);

  static final instance = MobileNotifications(
    FlutterLocalNotificationsPlugin(),
  );
  static bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  final FlutterLocalNotificationsPlugin _plugin;
  final push = PushMessaging();
  static const _owner = 'mobileNotifications.owner';
  static const _seen = 'mobileNotifications.seen';
  static const _details = NotificationDetails(
    android: AndroidNotificationDetails(
      'social',
      'Reuniones e invitaciones',
      importance: Importance.high,
      priority: Priority.high,
    ),
    iOS: DarwinNotificationDetails(),
  );
  bool _ready = false;
  Future<void>? _tail;

  // Serializa los refrescos con la desactivación y el cierre de sesión. Con la
  // cola ociosa parte de un futuro nuevo en la zona actual, igual que
  // SessionManager._serializePersistence.
  Future<T> _run<T>(Future<T> Function(SharedPreferences) action) {
    final result = (_tail ?? Future<void>.value()).then((_) async {
      final prefs = await SharedPreferences.getInstance();
      return action(prefs);
    });
    late final Future<void> tail;
    tail = result
        .then<void>(
          (_) {},
          onError: (Object e) {
            debugPrint('Error de notificaciones móviles: ${e.runtimeType}');
          },
        )
        .whenComplete(() {
          if (identical(_tail, tail)) _tail = null;
        });
    _tail = tail;
    return result;
  }

  Future<void> _initialize() async {
    if (_ready) return;
    _ready =
        await _plugin.initialize(
          settings: const InitializationSettings(
            android: AndroidInitializationSettings('ic_notification'),
            iOS: DarwinInitializationSettings(
              requestAlertPermission: false,
              requestBadgePermission: false,
              requestSoundPermission: false,
            ),
          ),
          // Novedades, recordatorios y push en primer plano llevan a la bandeja.
          onDidReceiveNotificationResponse: (_) =>
              push.inboxRequested.value = true,
        ) ==
        true;
    if (!_ready) throw StateError('No se pudo iniciar el servicio de avisos.');
    await _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(
          const AndroidNotificationChannel(
            'social',
            'Reuniones e invitaciones',
            importance: Importance.high,
          ),
        );
  }

  Future<void> initializePush() async {
    await push.initialize((message) async {
      await _run((prefs) async {
        if (!prefs.containsKey(_owner)) return;
        await _initialize();
        await _plugin.show(
          id: 0,
          title: 'Sigma Academy',
          body: message.notification?.body ?? 'Tienes una notificación.',
          notificationDetails: _details,
          payload: 'inbox',
        );
      });
      await remindFromPush(message.data);
    }, _onBackgroundPush);
    try {
      await _run((prefs) async {
        if (!prefs.containsKey(_owner)) return;
        await _initialize();
        // El toque que abrió la app cerrada no llega por el callback.
        final launch = await _plugin.getNotificationAppLaunchDetails();
        if (launch?.didNotificationLaunchApp ?? false) {
          push.inboxRequested.value = true;
        }
      });
    } catch (_) {
      // Un fallo del sistema de avisos no debe impedir que la app arranque.
    }
  }

  Future<bool> enabled(String user) =>
      _run((prefs) async => prefs.getString(_owner) == user);

  Future<bool> enable(String user, {String? jwt}) => _run((prefs) async {
    await _initialize();
    final granted = defaultTargetPlatform == TargetPlatform.android
        ? await _plugin
              .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin
              >()
              ?.requestNotificationsPermission()
        : await _plugin
              .resolvePlatformSpecificImplementation<
                IOSFlutterLocalNotificationsPlugin
              >()
              ?.requestPermissions(alert: true, sound: true);
    if (granted != true) return false;
    if (prefs.getString(_owner) != user) {
      await _clear(prefs);
      await prefs.setString(_owner, user);
    }
    await push.register(prefs, jwt);
    return true;
  });

  Future<void> _clear(SharedPreferences prefs, {String? jwt}) async {
    if (prefs.containsKey(_owner)) {
      await push.unregister(prefs, jwt);
      await _initialize();
      await _plugin.cancelAll();
      await prefs.remove(_owner);
    }
    await prefs.remove(_seen);
  }

  Future<void> disable({String? jwt}) =>
      _run((prefs) => _clear(prefs, jwt: jwt));

  Future<void> clearOtherSession(String? user, {String? jwt}) async {
    if (!supported) return;
    try {
      await _run((prefs) async {
        if (prefs.getString(_owner) != user) await _clear(prefs, jwt: jwt);
      });
    } catch (_) {
      // Un fallo del sistema de avisos no debe bloquear el cierre de sesión.
    }
  }

  static String _reminderKey(String meetingId, DateTime start) =>
      '$meetingId:${start.millisecondsSinceEpoch}';

  // Conserva alarmas inexactas aún pendientes, sin crear avisos en el pasado.
  Future<bool> _remind(
    int id,
    String key,
    DateTime start,
    String body,
    DateTime now,
  ) async {
    final reminder = start.subtract(const Duration(minutes: 15));
    if (!reminder.isAfter(now)) return false;
    await _plugin.zonedSchedule(
      id: id,
      title: 'Reunión próxima',
      body: body,
      payload: key,
      scheduledDate: tz.TZDateTime.from(reminder, tz.UTC),
      notificationDetails: _details,
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    );
    return true;
  }

  /// Programa el recordatorio con los datos del push. La clave coincide con la
  /// de [sync], que lo reconoce y no lo duplica al abrir la app.
  Future<void> remindFromPush(Map<String, dynamic> data, {DateTime? now}) =>
      _run((prefs) async {
        final meeting = data['meeting_id'];
        final millis = int.tryParse('${data['starts_at']}');
        if (meeting is! String || meeting.isEmpty || millis == null) return;
        // El otro isolate pudo activar o desactivar los avisos.
        await prefs.reload();
        if (!prefs.containsKey(_owner)) return;
        await _initialize();
        final start = DateTime.fromMillisecondsSinceEpoch(millis);
        final key = _reminderKey(meeting, start);
        final pending = await _plugin.pendingNotificationRequests();
        if (pending.any((request) => request.payload == key)) return;
        // Rango propio: no pisa los identificadores que asigna sync a la vez.
        await _remind(
          0x40000000 | (key.hashCode & 0x3fffffff),
          key,
          start,
          'Tienes una reunión en 15 minutos.',
          now ?? DateTime.now(),
        );
      });

  Future<void> sync(
    String user,
    List<MeetingNotification> meetings,
    List<GroupInvitation> invitations, {
    DateTime? now,
    String? jwt,
  }) => _run((prefs) async {
    if (prefs.getString(_owner) != user) return;
    await _initialize();
    final pushActive = await push.register(prefs, jwt);
    final current = now ?? DateTime.now();
    final unread = {
      for (final m in meetings)
        if (!m.read && m.scheduledAt.isAfter(current)) 'm:${m.id}',
      for (final i in invitations) 'i:${i.id}',
    };
    // La primera consulta establece la base sin anunciar toda la bandeja.
    final previous = prefs.getStringList(_seen)?.toSet();
    final fresh = unread.difference(previous ?? unread);
    if (!pushActive && fresh.isNotEmpty) {
      final count = fresh.where((key) => key.startsWith('i:')).length;
      await _plugin.show(
        id: 0,
        title: 'Sigma Academy',
        body:
            'Reuniones nuevas: ${fresh.length - count} · Invitaciones: $count',
        notificationDetails: _details,
      );
    }
    if (!setEquals(previous, unread)) {
      await prefs.setStringList(_seen, unread.toList());
    }

    // Reserva hasta 60 solicitudes para las reuniones más próximas en iOS.
    final upcoming =
        meetings.where((m) => m.scheduledAt.isAfter(current)).toList()
          ..sort((a, b) => a.scheduledAt.compareTo(b.scheduledAt));
    final desired = {
      for (final m in upcoming.take(60))
        _reminderKey(m.meetingId, m.scheduledAt): m,
    };
    final used = <int>{};
    for (final request in await _plugin.pendingNotificationRequests()) {
      if (desired.remove(request.payload) == null) {
        await _plugin.cancel(id: request.id);
      } else {
        used.add(request.id);
      }
    }
    var id = 1;
    for (final entry in desired.entries) {
      while (used.contains(id)) {
        id++;
      }
      final meeting = entry.value;
      if (await _remind(
        id,
        entry.key,
        meeting.scheduledAt,
        meeting.title,
        current,
      )) {
        id++;
      }
    }
  });
}
