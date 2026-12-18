import 'support/service_uri.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/features/groups/group_detail_screen.dart';

const _gid = '11111111-1111-1111-1111-111111111111';

Future<void> _pumpDetail(WidgetTester tester, SocialService service) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: GroupDetailScreen(
        group: const <String, dynamic>{
          'id': _gid,
          'name': 'Nombre Navegación (no actualizado)',
          'subject': 'NAV',
          'members': 99,
          'role': 'member',
        },
        service: service,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  for (final role in ['admin', 'member']) {
    testWidgets('barra global de grupo para $role mantiene la pestaña activa', (
      tester,
    ) async {
      SessionManager.saveSession('jwt-test', {'id': 'u'});
      addTearDown(SessionManager.clear);
      var headers = 0;
      var workspaces = 0;
      final defaults = <String, dynamic>{};
      final patches = <dynamic>[];
      final service = SocialService(
        client: MockClient((request) async {
          final path = request.url.servicePath;
          final group = {'id': _gid, 'name': 'Grupo', 'role': role};
          if (path == '/groups/$_gid') {
            headers++;
            return http.Response(
              jsonEncode({...group, 'member_count': headers}),
              200,
            );
          }
          if (path.endsWith('/permissions')) {
            if (request.method == 'PATCH') {
              patches.add(jsonDecode(request.body));
              defaults.addAll(patches.last as Map<String, dynamic>);
            }
            return http.Response(jsonEncode(defaults), 200);
          }
          if (path.endsWith('/workspace')) {
            workspaces++;
            return http.Response(
              jsonEncode({
                'group': group,
                'kanban': {'todo': [], 'in_progress': [], 'done': []},
                'sprint_sheet': {'sheets': [], 'tasks': []},
                'meetings': {'upcoming': []},
              }),
              200,
            );
          }
          if (path.endsWith('/members')) return http.Response('[]', 200);
          return http.Response('{}', 404);
        }),
      );
      addTearDown(service.dispose);
      await _pumpDetail(tester, service);
      final permission = find.text('PERMISOS GLOBALES');
      final reload = find.text('RECARGAR');
      expect(
        find.ancestor(of: reload, matching: find.byType(AppBar)),
        findsOneWidget,
      );
      expect(permission, role == 'admin' ? findsOneWidget : findsNothing);
      if (role == 'admin') {
        expect(
          find.ancestor(of: permission, matching: find.byType(AppBar)),
          findsOneWidget,
        );
        await tester.tap(permission);
        await tester.pumpAndSettle();
        expect(find.byType(Switch), findsNWidgets(3));
        for (var index = 0; index < 3; index++) {
          await tester.tap(find.byType(Switch).at(index));
          await tester.pumpAndSettle();
        }
        await tester.tapAt(const Offset(12, 280));
        await tester.pumpAndSettle();
        expect(patches, [
          {'can_edit_kanban': true},
          {'can_create_meetings': true},
          {'can_share_notes': true},
        ]);
      }
      await tester.tap(find.text('HOJA SPRINT'));
      await tester.pumpAndSettle();
      expect(reload, findsOneWidget);
      expect(find.text('TODOS PUEDEN EDITAR TAREAS'), findsNothing);
      final previousHeaders = headers;
      final previousWorkspaces = workspaces;
      await tester.tap(reload);
      await tester.pumpAndSettle();
      expect(headers, previousHeaders + 1);
      expect(workspaces, previousWorkspaces + 1);
      expect(find.text('HOJA DE SPRINT'), findsNothing);
      expect(find.byKey(const ValueKey('create-sprint-task')), findsOneWidget);
      await tester.tap(find.text('KANBAN'));
      await tester.pumpAndSettle();
      expect(reload, findsOneWidget);
      expect(find.text('TODOS PUEDEN MODIFICAR'), findsNothing);
      tester.view.physicalSize = const Size(360, 640);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Recargar grupo'), findsOneWidget);
      expect(permission, role == 'admin' ? findsOneWidget : findsNothing);
      if (role == 'admin') {
        await tester.tap(permission);
        await tester.pumpAndSettle();
        expect(find.byType(Switch), findsNWidgets(3));
        expect(
          tester.widgetList<Switch>(find.byType(Switch)).every((s) => s.value),
          isTrue,
        );
        await tester.tapAt(const Offset(12, 600));
        await tester.pumpAndSettle();
      }
      final beforeMobileRefresh = workspaces;
      await tester.tap(find.byTooltip('Recargar grupo'));
      await tester.pumpAndSettle();
      expect(workspaces, beforeMobileRefresh + 1);
      expect(find.text('TABLERO KANBAN'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('cabecera muestra GET /groups/:id real, no el Map', (
    tester,
  ) async {
    SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    final service = SocialService(
      client: MockClient((request) async {
        if (request.method == 'GET' &&
            request.url.servicePath == '/groups/$_gid') {
          return http.Response(
            jsonEncode(<String, dynamic>{
              'id': _gid,
              'name': 'Grupo Real Backend',
              'description': 'Desc real',
              'owner_user_id': 'u',
              'notes_restricted_to_staff': false,
              'created_at': '2026-08-11T12:00:00Z',
              'role': 'admin',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        // Tabs (workspace) no se navegan en este test; respuesta mínima.
        return http.Response(
          jsonEncode(<String, dynamic>{
            'group': {
              'id': _gid,
              'name': 'Grupo Real Backend',
              'role': 'admin',
            },
            'kanban': {'todo': [], 'in_progress': [], 'done': []},
            'sprint_sheet': {'sheets': [], 'tasks': []},
            'meetings': {'upcoming': []},
            'chat': {'provider': 'stream', 'token_endpoint': ''},
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(service.dispose);

    await _pumpDetail(tester, service);

    expect(find.text('GRUPO REAL BACKEND'), findsOneWidget);
    // Cabecera: conteo real de integrantes, sin descripción ni rol.
    expect(find.textContaining('integrante'), findsOneWidget);
    expect(find.textContaining('Desc real'), findsNothing);
    expect(find.textContaining('admin'), findsNothing);
    expect(find.text('Nombre Navegación (no actualizado)'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cabecera con error muestra reintento real', (tester) async {
    SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    final service = SocialService(
      client: MockClient((request) async {
        return http.Response(
          jsonEncode({
            'error': {'code': 'forbidden', 'message': 'denegado'},
          }),
          403,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(service.dispose);

    await _pumpDetail(tester, service);

    expect(find.text('NO SE PUDO CARGAR EL GRUPO'), findsOneWidget);
    expect(find.text('REINTENTAR'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
