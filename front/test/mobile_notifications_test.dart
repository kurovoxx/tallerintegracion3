import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/models/social_models.dart';
import 'package:taller_integracion_front/core/services/mobile_notifications.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/features/notifications/notification_inbox.dart';

class _EmptySocial extends Fake implements SocialService {
  @override
  Future<List<MeetingNotification>> myNotifications() async => [];
  @override
  Future<List<GroupInvitation>> listPendingInvitations() async => [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final now = DateTime.utc(2030, 1, 1);
  MeetingNotification meeting(int hour) => MeetingNotification(
    id: 'n',
    meetingId: 'm',
    groupId: 'g',
    title: 'Estudio',
    scheduledAt: now.add(Duration(hours: hour)),
    read: false,
    createdAt: now,
  );
  final calls = <String>[];
  final pending = <Map<dynamic, dynamic>>[];
  late MobileNotifications service;
  bool grant = true;
  bool launched = false;
  setUp(() {
    launched = false;
    calls.clear();
    pending.clear();
    grant = true;
    SharedPreferences.setMockInitialValues({});
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    service = MobileNotifications(FlutterLocalNotificationsPlugin());
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'initialize':
          return true;
        case 'requestNotificationsPermission':
          return grant;
        case 'getNotificationAppLaunchDetails':
          return {'notificationLaunchedApp': launched};
        case 'pendingNotificationRequests':
          return pending;
        case 'zonedSchedule':
          pending.add(call.arguments as Map);
        case 'cancelAll':
        case 'cancel':
          pending.clear();
      }
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  testWidgets('activa y desactiva desde la bandeja a 360x640', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await SessionManager.saveSession('a.eyJ1c2VyX2lkIjoidSJ9.b', {'id': 'u'});
    addTearDown(SessionManager.resetInMemory);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotificationInbox(service: _EmptySocial())),
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, isNot(contains('requestNotificationsPermission')));
    await tester.tap(find.text('ACTIVAR AVISOS MÓVILES'));
    await tester.pumpAndSettle();
    expect(calls, contains('requestNotificationsPermission'));
    await tester.tap(find.text('DESACTIVAR AVISOS'));
    await tester.pumpAndSettle();
    expect(calls, contains('cancelAll'));
    expect(tester.takeException(), isNull);
  });

  test(
    'el push programa el recordatorio y sincronizar no lo duplica',
    () async {
      final data = {
        'screen': 'inbox',
        'meeting_id': 'm',
        'starts_at': '${meeting(1).scheduledAt.millisecondsSinceEpoch}',
      };
      await service.remindFromPush(data, now: now);
      expect(pending, isEmpty, reason: 'avisos sin activar');

      await service.enable('u');
      for (var i = 0; i < 2; i++) {
        await service.remindFromPush(data, now: now);
      }
      expect(pending.single['scheduledDateTime'], contains('00:45'));
      expect(pending.single['title'], 'Reunión próxima');

      await service.sync('u', [meeting(1)], [], now: now);
      expect(calls.where((c) => c == 'zonedSchedule'), hasLength(1));
      expect(pending, hasLength(1));
    },
  );

  test('el push no programa recordatorios sin datos o ya vencidos', () async {
    await service.enable('u');
    final late = now.add(const Duration(minutes: 10)).millisecondsSinceEpoch;
    for (final data in [
      {'screen': 'inbox'},
      {'meeting_id': 'm', 'starts_at': 'x'},
      {'meeting_id': 'm', 'starts_at': '$late'},
    ]) {
      await service.remindFromPush(data, now: now);
    }
    expect(pending, isEmpty);
  });

  test('tocar un aviso con la app abierta lleva a la bandeja', () async {
    await service.enable('u');
    expect(service.push.inboxRequested.value, isFalse);
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        const MethodCall('didReceiveNotificationResponse', {
          'notificationId': 1,
          'payload': 'm:1',
          'notificationResponseType': 0,
        }),
      ),
      (_) {},
    );
    expect(service.push.inboxRequested.value, isTrue);
  });

  test('abrir la app desde un aviso lleva a la bandeja', () async {
    launched = true;
    await service.initializePush();
    expect(service.push.inboxRequested.value, isFalse, reason: 'sin activar');
    await service.enable('u');
    await service.initializePush();
    expect(service.push.inboxRequested.value, isTrue);
  });

  test('sin permiso no activa ni programa', () async {
    grant = false;
    expect(await service.enable('u'), isFalse);
    await service.sync('u', [meeting(1)], [], now: now);
    expect(pending, isEmpty);
  });

  test('programa una vez, reprograma y cancela al eliminar', () async {
    expect(await service.enable('u'), isTrue);
    for (final hour in [1, 1, 2]) {
      await service.sync('u', [meeting(hour)], [], now: now);
    }
    expect(calls.where((c) => c == 'zonedSchedule'), hasLength(2));
    expect(pending.single['scheduledDateTime'], contains('01:45'));
    expect(calls, isNot(contains('show')));
    await service.sync('u', [], [], now: now);
    expect(pending, isEmpty);
  });

  test('agrupa novedades, evita duplicados y limpia al salir', () async {
    await service.enable('u');
    await service.sync('u', [], [], now: now);
    final invitation = GroupInvitation(
      id: 'i',
      groupId: 'g',
      groupName: 'A',
      invitedByUserId: 'v',
      status: 'pending',
      createdAt: now,
    );
    for (final user in ['v', 'u', 'u']) {
      await service.sync(user, [meeting(1)], [invitation], now: now);
      if (user == 'v') expect(pending, isEmpty);
    }
    expect(calls.where((c) => c == 'show'), hasLength(1));
    await service.clearOtherSession(null);
    expect(pending, isEmpty);
    expect(await service.enabled('u'), isFalse);
  });
}
