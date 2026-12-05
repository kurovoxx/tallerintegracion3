import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/profile_service.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/core/widgets/main_shell.dart';
import 'package:taller_integracion_front/features/admin/admin_api.dart';
import 'package:taller_integracion_front/features/admin/admin_panel_screen.dart';

const _meId = 'admin-me';

/// JWT con forma válida (sin firma real): currentUserId lee su user_id.
final _token = [
  base64Url.encode(utf8.encode('{"alg":"HS256"}')).replaceAll('=', ''),
  base64Url.encode(utf8.encode('{"user_id":"$_meId"}')).replaceAll('=', ''),
  'firma',
].join('.');

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Map<String, dynamic> _user(
  String id, {
  String role = 'user',
  String status = 'active',
  String? name,
}) => {
  'id': id,
  'email': '$id@uct.cl',
  'public_id': 'PUB$id',
  'display_name': name,
  'institution': 'UCT',
  'platform_role': role,
  'status': status,
  'email_verified': true,
  'suspended_at': null,
  'created_at': '2026-11-20T12:00:00Z',
};

/// Backend falso en memoria: registra las peticiones y aplica los PATCH.
class _FakeAdminBackend {
  _FakeAdminBackend({this.isAdmin = true});

  final bool isAdmin;
  final requests = <http.Request>[];
  final users = <String, Map<String, dynamic>>{
    _meId: _user(_meId, role: 'admin', name: 'Yo Admin'),
    'ana': _user('ana', name: 'Ana Pérez'),
    'boss': _user('boss', role: 'admin', name: 'Otra Admin'),
  };

  MockClient get client => MockClient((req) async {
    requests.add(req);
    final path = req.url.path;
    if (path == '/auth/me') {
      return _json({'user_id': _meId, 'platform_admin': isAdmin});
    }
    if (path == '/admin/overview') {
      return _json({
        'users': {
          'total': 3,
          'active': 3,
          'suspended': 0,
          'admins': 2,
          'verified': 3,
          'new_last_7d': 1,
          'new_last_30d': 2,
        },
        'platform': {
          'curricula': 4,
          'subjects': 37,
          'notes': null,
          'public_notes': null,
          'groups': 5,
        },
        'generated_at': '2026-12-05T10:00:00Z',
      });
    }
    if (path == '/admin/users' && req.method == 'GET') {
      final items = users.values.toList();
      return _json({
        'items': items,
        'total': items.length,
        'limit': 25,
        'offset': 0,
      });
    }
    if (path.startsWith('/admin/users/') && req.method == 'PATCH') {
      final id = path.split('/').last;
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      final u = users[id]!;
      for (final field in ['platform_role', 'status']) {
        if (body[field] != null) u[field] = body[field];
      }
      return _json(u);
    }
    if (path == '/admin/resources/notes') {
      return _json({
        'items': [
          {
            'id': 'n1',
            'title': 'Resumen Cálculo I',
            'author_id': 'ana',
            'author_email': 'ana@uct.cl',
            'author_name': 'Ana Pérez',
            'author_status': 'active',
            'likes_count': 7,
            'created_at': '2026-11-30T12:00:00Z',
          },
        ],
      });
    }
    if (path == '/admin/resources/groups') {
      return _json({'items': []});
    }
    return _json({'user_id': _meId}, 200);
  });
}

Future<void> _pumpPanel(WidgetTester tester, AdminApi api) async {
  tester.view.physicalSize = const Size(1280, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: AdminPanelScreen(api: api)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ProfileService.current.value = null;
    await SessionManager.saveSession(_token, {'id': _meId});
  });

  tearDown(() async {
    ProfileService.current.value = null;
    await SessionManager.clear();
  });

  group('AdminApi', () {
    test('overview conserva null en métricas no disponibles', () async {
      final api = AdminApi(client: _FakeAdminBackend().client, baseUrl: '');
      final ov = await api.overview();
      expect(ov.totalUsers, 3);
      expect(ov.admins, 2);
      expect(ov.subjects, 37);
      expect(ov.notes, isNull);
    });

    test('listUsers envía filtros y updateUser el cambio', () async {
      final backend = _FakeAdminBackend();
      final api = AdminApi(client: backend.client, baseUrl: '');
      final page = await api.listUsers(
        query: ' ana ',
        status: 'active',
        limit: 10,
      );
      final q = backend.requests.last.url.queryParameters;
      expect(q['q'], 'ana');
      expect(q['status'], 'active');
      expect(q.containsKey('role'), isFalse);
      expect(q['limit'], '10');
      expect(page.items, hasLength(3));
      expect(backend.requests.last.headers['Authorization'], 'Bearer $_token');

      final u = await api.updateUser('ana', status: 'suspended');
      expect(u.isSuspended, isTrue);
      expect(jsonDecode(backend.requests.last.body), {'status': 'suspended'});
    });

    test('errores del backend llegan con su código', () async {
      final api = AdminApi(
        client: MockClient(
          (_) async => _json({
            'error': {
              'code': 'cannot_suspend_admin',
              'message': 'Quita el rol de administrador antes',
            },
          }, 409),
        ),
        baseUrl: '',
      );
      await expectLater(
        api.updateUser('boss', status: 'suspended'),
        throwsA(
          isA<AdminApiException>()
              .having((e) => e.code, 'code', 'cannot_suspend_admin')
              .having((e) => e.statusCode, 'status', 409),
        ),
      );
    });

    test('isPlatformAdmin es false ante errores', () async {
      final api = AdminApi(
        client: MockClient((_) async => http.Response('boom', 500)),
        baseUrl: '',
      );
      expect(await api.isPlatformAdmin(), isFalse);
      final ok = AdminApi(client: _FakeAdminBackend().client, baseUrl: '');
      expect(await ok.isPlatformAdmin(), isTrue);
    });
  });

  group('AdminPanelScreen', () {
    testWidgets('resumen muestra métricas y — si no hay dato', (tester) async {
      await _pumpPanel(
        tester,
        AdminApi(client: _FakeAdminBackend().client, baseUrl: ''),
      );
      expect(find.text('PANEL DE ADMINISTRACIÓN'), findsOneWidget);
      expect(find.text('37'), findsOneWidget); // ramos
      expect(find.text('—'), findsNWidgets(2)); // apuntes y públicos
      expect(tester.takeException(), isNull);
    });

    testWidgets('usuarios: suspender pide confirmación y actualiza la fila', (
      tester,
    ) async {
      final backend = _FakeAdminBackend();
      await _pumpPanel(tester, AdminApi(client: backend.client, baseUrl: ''));
      await tester.tap(find.byKey(const Key('admin-tab-users')));
      await tester.pumpAndSettle();

      expect(find.text('Ana Pérez'), findsOneWidget);
      // La propia cuenta no tiene acciones.
      expect(find.byKey(const Key('admin-status-$_meId')), findsNothing);
      // Un admin no se puede suspender sin quitarle el rol (ver test siguiente).
      expect(
        find.text('Para suspender a un admin, primero quítale el rol.'),
        findsOneWidget,
      );

      await tester.ensureVisible(find.byKey(const Key('admin-status-ana')));
      await tester.tap(find.byKey(const Key('admin-status-ana')));
      await tester.pumpAndSettle();
      expect(find.text('SUSPENDER CUENTA'), findsOneWidget);
      await tester.tap(find.text('SUSPENDER').last);
      await tester.pumpAndSettle();

      final patch = backend.requests.lastWhere((r) => r.method == 'PATCH');
      expect(patch.url.path, '/admin/users/ana');
      expect(jsonDecode(patch.body), {'status': 'suspended'});
      expect(backend.users['ana']!['status'], 'suspended');
      expect(
        find.descendant(
          of: find.byKey(const Key('admin-user-ana')),
          matching: find.text('SUSPENDIDO'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('admin: tocar Suspender en otro admin no hace nada', (
      tester,
    ) async {
      final backend = _FakeAdminBackend();
      await _pumpPanel(tester, AdminApi(client: backend.client, baseUrl: ''));
      await tester.tap(find.byKey(const Key('admin-tab-users')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('admin-status-boss')));
      await tester.tap(find.byKey(const Key('admin-status-boss')));
      await tester.pumpAndSettle();
      expect(find.text('SUSPENDER CUENTA'), findsNothing);
      expect(backend.requests.where((r) => r.method == 'PATCH'), isEmpty);
    });

    testWidgets('recursos lista apuntes públicos con su autor', (tester) async {
      await _pumpPanel(
        tester,
        AdminApi(client: _FakeAdminBackend().client, baseUrl: ''),
      );
      await tester.tap(find.byKey(const Key('admin-tab-resources')));
      await tester.pumpAndSettle();
      expect(find.text('Resumen Cálculo I'), findsOneWidget);
      expect(find.textContaining('Autor: Ana Pérez'), findsOneWidget);
      await tester.tap(find.byKey(const Key('admin-resources-groups')));
      await tester.pumpAndSettle();
      expect(find.text('No hay grupos.'), findsOneWidget);
    });
  });

  group('MainShell', () {
    Future<void> pumpShell(WidgetTester tester, bool isAdmin) async {
      tester.view.physicalSize = const Size(1280, 1100);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final social = SocialService(
        client: MockClient(
          (req) async => req.url.path.endsWith('/notifications/me')
              ? _json({'data': []})
              : _json({
                  'user_id': _meId,
                  'sidebar': {'groups': []},
                  'groups': [],
                  'stats': {'groups_count': 0, 'admin_groups_count': 0},
                }),
        ),
      );
      addTearDown(social.dispose);
      final profiles = ProfileService(
        client: MockClient(
          (_) async => _json({'display_name': 'Yo', 'visibility': 'public'}),
        ),
      );
      addTearDown(profiles.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: MainShell(
            initialIndex: 6,
            service: social,
            profileService: profiles,
            adminApi: AdminApi(
              client: _FakeAdminBackend(isAdmin: isAdmin).client,
              baseUrl: '',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('muestra Administración solo a admins de plataforma', (
      tester,
    ) async {
      await pumpShell(tester, true);
      expect(find.text('Administración'), findsOneWidget);
      await tester.tap(find.text('Administración'));
      await tester.pumpAndSettle();
      expect(find.text('PANEL DE ADMINISTRACIÓN'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('usuario normal no ve el panel', (tester) async {
      await pumpShell(tester, false);
      expect(find.text('Administración'), findsNothing);
      expect(find.text('PANEL DE ADMINISTRACIÓN'), findsNothing);
    });
  });
}
