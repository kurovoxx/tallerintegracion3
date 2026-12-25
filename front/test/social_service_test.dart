import 'support/service_uri.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/models/social_models.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('getOverview parsea contrato real GET /me/overview', () async {
    SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    final service = SocialService(
      client: MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.servicePath, '/me/overview');
        expect(request.headers['Authorization'], 'Bearer jwt-test');
        return http.Response(
          jsonEncode(<String, dynamic>{
            'user_id': 'u',
            'sidebar': {
              'groups': [
                {'group_id': 'g1', 'name': 'G1', 'role': 'admin'},
              ],
            },
            'groups': [
              {
                'group_id': 'g1',
                'name': 'G1',
                'description': 'D1',
                'role': 'admin',
                'member_count': 5,
                'joined_at': '2026-08-11T12:00:00Z',
              },
            ],
            'stats': {'groups_count': 1, 'admin_groups_count': 1},
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(service.dispose);

    final ov = await service.getOverview();
    expect(ov.userId, 'u');
    expect(ov.groups, hasLength(1));
    expect(ov.groups.single.memberCount, 5);
    expect(ov.sidebarGroups.single.name, 'G1');
    expect(ov.groupsCount, 1);
    expect(ov.adminGroupsCount, 1);
  });

  test(
    'getOverview y listPendingInvitations comparten la petición en vuelo',
    () async {
      SessionManager.saveSession('jwt-test', {'id': 'u'});
      addTearDown(SessionManager.clear);
      var overviewCalls = 0;
      var invitationCalls = 0;
      final gate = Completer<void>();
      final service = SocialService(
        client: MockClient((request) async {
          final path = request.url.servicePath;
          if (path == '/me/overview') {
            overviewCalls++;
            await gate.future;
            return http.Response(
              jsonEncode(<String, dynamic>{
                'user_id': 'u',
                'sidebar': {'groups': []},
                'groups': [],
                'stats': {'groups_count': 0, 'admin_groups_count': 0},
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (path == '/group-invitations/pending') {
            invitationCalls++;
            await gate.future;
            return http.Response(
              jsonEncode({'data': []}),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('{}', 404);
        }),
      );
      addTearDown(service.dispose);

      final firstOverview = service.getOverview();
      final secondOverview = service.getOverview();
      final firstInvitations = service.listPendingInvitations();
      final secondInvitations = service.listPendingInvitations();
      gate.complete();
      final results = await Future.wait<Object>([
        firstOverview,
        secondOverview,
        firstInvitations,
        secondInvitations,
      ]);
      expect(results, hasLength(4));
      expect(overviewCalls, 1);
      expect(invitationCalls, 1);

      // Terminada la petición, la siguiente vuelve a consultar al backend.
      await service.getOverview();
      await service.listPendingInvitations();
      expect(overviewCalls, 2);
      expect(invitationCalls, 2);
    },
  );

  test('un fallo en vuelo no queda cacheado y permite reintentar', () async {
    SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    var calls = 0;
    final service = SocialService(
      client: MockClient((request) async {
        calls++;
        if (calls == 1) {
          await Future<void>.delayed(Duration.zero);
          return http.Response('{"error":{"message":"boom"}}', 500);
        }
        return http.Response(
          jsonEncode(<String, dynamic>{
            'user_id': 'u',
            'sidebar': {'groups': []},
            'groups': [],
            'stats': {'groups_count': 0, 'admin_groups_count': 0},
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(service.dispose);

    final first = service.getOverview();
    final shared = service.getOverview();
    expect(first, same(shared));
    await expectLater(first, throwsA(isA<SocialApiException>()));
    await expectLater(shared, throwsA(isA<SocialApiException>()));

    final retry = await service.getOverview();
    expect(retry.userId, 'u');
    expect(calls, 2);
  });

  test('kickMember/banMember/leaveGroup envían cleanup_shared_notes', () async {
    SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    const gid = '11111111-1111-1111-1111-111111111111';
    const uid = '22222222-2222-4222-8222-222222222222';
    Map<String, dynamic>? lastBody;
    final service = SocialService(
      client: MockClient((request) async {
        expect(request.method, 'POST');
        lastBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response('', 204);
      }),
    );
    addTearDown(service.dispose);

    await service.kickMember(
      groupId: gid,
      userId: uid,
      cleanupSharedNotes: true,
    );
    expect(lastBody?['cleanup_shared_notes'], isTrue);
    await service.kickMember(groupId: gid, userId: uid);
    expect(lastBody?['cleanup_shared_notes'], isFalse);

    await service.banMember(
      groupId: gid,
      userId: uid,
      cleanupSharedNotes: true,
    );
    expect(lastBody?['cleanup_shared_notes'], isTrue);

    await service.leaveGroup(gid, cleanupSharedNotes: true);
    expect(lastBody?['cleanup_shared_notes'], isTrue);
    await service.leaveGroup(gid);
    expect(lastBody?['cleanup_shared_notes'], isFalse);
  });

  test('createMeeting envía POST real con scheduled_at RFC3339', () async {
    SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    const gid = '11111111-1111-1111-1111-111111111111';
    var checked = false;
    final service = SocialService(
      client: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.servicePath, '/groups/$gid/meetings');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['title'], 'Daily');
        expect(body['link'], 'https://meet.google.com/abc');
        expect(body['scheduled_at'], contains('T'));
        expect(body.containsKey('members'), isFalse);
        checked = true;
        return http.Response(
          jsonEncode({'meeting_id': 'm1'}),
          201,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(service.dispose);

    final id = await service.createMeeting(
      groupId: gid,
      title: 'Daily',
      link: 'https://meet.google.com/abc',
      scheduledAtUtc: DateTime.utc(2026, 9, 30, 15),
    );
    expect(id, 'm1');
    expect(checked, isTrue);
  });

  test(
    'listMeetings envía from UTC cuando se solicita un día completo',
    () async {
      SessionManager.saveSession('jwt-test', {'id': 'u'});
      addTearDown(SessionManager.clear);
      const gid = '11111111-1111-1111-1111-111111111111';
      final from = DateTime(2026, 9, 30);
      final service = SocialService(
        client: MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.url.servicePath, '/groups/$gid/meetings');
          expect(
            request.url.queryParameters['from'],
            from.toUtc().toIso8601String(),
          );
          return http.Response(
            jsonEncode({
              'data': [
                {
                  'id': 'm1',
                  'title': 'Daily',
                  'scheduled_at': '2026-09-30T09:00:00Z',
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(service.dispose);

      final meetings = await service.listMeetings(gid, from: from);
      expect(meetings, hasLength(1));
      expect(meetings.single.title, 'Daily');
    },
  );

  test('getGroup parsea contrato real GET /groups/:id', () async {
    SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    const gid = '11111111-1111-1111-1111-111111111111';
    final service = SocialService(
      client: MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.servicePath, '/groups/$gid');
        return http.Response(
          jsonEncode(<String, dynamic>{
            'id': gid,
            'name': 'Grupo Real',
            'description': 'Desc real',
            'owner_user_id': 'u',
            'notes_restricted_to_staff': false,
            'created_at': '2026-08-11T12:00:00Z',
            'role': 'admin',
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(service.dispose);

    final d = await service.getGroup(gid);
    expect(d.name, 'Grupo Real');
    expect(d.role, 'admin');
    expect(d.description, 'Desc real');
  });

  test('createTodo/updateTodo/createSprintTask/updateSprintTask envían description', () async {
    SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    const gid = '11111111-1111-1111-1111-111111111111';
    const tid = '22222222-2222-4222-8222-222222222222';
    final bodies = <Map<String, dynamic>>[];
    final service = SocialService(
      client: MockClient((request) async {
        bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
        final task = {
          'id': tid,
          'group_id': gid,
          'board_id': 'board',
          'board_name': 'General',
          'sheet_id': 'sheet',
          'title': 'T',
          'status': 'todo',
          'assigned_to': 'u',
          'description': null,
        };
        return http.Response(
          jsonEncode({'data': task}),
          request.method == 'POST' ? 201 : 200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(service.dispose);

    final todo = await service.createTodo(
      groupId: gid,
      title: 'T',
      description: '  Detalle kanban  ',
    );
    expect(todo.description, isNull);
    expect(bodies.last['description'], 'Detalle kanban');

    await service.createTodo(groupId: gid, title: 'T');
    expect(bodies.last.containsKey('description'), isFalse);

    await service.updateTodo(
      groupId: gid,
      taskId: tid,
      status: 'done',
      description: '',
    );
    expect(bodies.last['status'], 'done');
    expect(bodies.last['description'], '');

    await service.updateTodo(groupId: gid, taskId: tid, status: 'todo');
    expect(bodies.last.containsKey('description'), isFalse);

    await service.createSprintTask(
      groupId: gid,
      title: 'T',
      assignedTo: 'u',
      description: '  Detalle sprint  ',
    );
    expect(bodies.last['description'], 'Detalle sprint');

    await service.createSprintTask(
      groupId: gid,
      title: 'T',
      assignedTo: 'u',
    );
    expect(bodies.last.containsKey('description'), isFalse);

    await service.updateSprintTask(
      groupId: gid,
      taskId: tid,
      title: 'Otro',
      description: '  Nuevo  ',
    );
    expect(bodies.last['title'], 'Otro');
    expect(bodies.last['description'], 'Nuevo');

    await service.updateSprintTask(
      groupId: gid,
      taskId: tid,
      title: 'Otro',
    );
    expect(bodies.last.containsKey('description'), isFalse);
  });

  test('errores con code raíz se propagan con mensaje del backend', () async {
    SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    const gid = '11111111-1111-1111-1111-111111111111';
    var calls = 0;
    final service = SocialService(
      client: MockClient((request) async {
        calls++;
        const headers = {'content-type': 'application/json; charset=utf-8'};
        if (calls == 1) {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'error': 'El título no puede superar los 300 caracteres.',
              'code': 'title_too_long',
            }),
            400,
            headers: headers,
          );
        }
        if (calls == 2) {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'error': 'El título es obligatorio.',
              'code': 'invalid_title',
            }),
            400,
            headers: headers,
          );
        }
        if (calls == 3) {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'error': 'sin permiso',
              'code': 'forbidden',
            }),
            403,
            headers: headers,
          );
        }
        return http.Response(
          jsonEncode(<String, dynamic>{
            'error': {'code': 'nested_code', 'message': 'Error anidado'},
          }),
          400,
          headers: headers,
        );
      }),
    );
    addTearDown(service.dispose);

    await expectLater(
      service.createTodo(groupId: gid, title: 'T', description: 'D'),
      throwsA(
        isA<SocialApiException>()
            .having((e) => e.statusCode, 'statusCode', 400)
            .having((e) => e.code, 'code', 'title_too_long')
            .having(
              (e) => e.message,
              'message',
              'El título no puede superar los 300 caracteres.',
            ),
      ),
    );
    await expectLater(
      service.updateTodo(groupId: gid, taskId: 't1', title: 'T'),
      throwsA(
        isA<SocialApiException>()
            .having((e) => e.statusCode, 'statusCode', 400)
            .having((e) => e.code, 'code', 'invalid_title')
            .having((e) => e.message, 'message', 'El título es obligatorio.'),
      ),
    );
    await expectLater(
      service.createTodo(groupId: gid, title: 'T'),
      throwsA(
        isA<SocialApiException>()
            .having((e) => e.statusCode, 'statusCode', 403)
            .having((e) => e.code, 'code', 'forbidden')
            .having(
              (e) => e.message,
              'message',
              'Acceso denegado (403). Debes ser miembro del grupo.',
            ),
      ),
    );
    await expectLater(
      service.createTodo(groupId: gid, title: 'T'),
      throwsA(
        isA<SocialApiException>()
            .having((e) => e.statusCode, 'statusCode', 400)
            .having((e) => e.code, 'code', 'nested_code')
            .having((e) => e.message, 'message', 'Error anidado'),
      ),
    );
  });

  test('sin sesión lanza no_session sin hacer HTTP', () async {
    SessionManager.clear();
    var calls = 0;
    final service = SocialService(
      client: MockClient((request) async {
        calls++;
        return http.Response('{}', 200);
      }),
    );
    addTearDown(service.dispose);

    expect(() => service.getOverview(), throwsA(isA<SocialApiException>()));
    expect(calls, 0);
  });
}
