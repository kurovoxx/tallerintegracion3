import 'support/service_uri.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/features/workspace/sprint_sheet_screen.dart';

const _gid = '11111111-1111-1111-1111-111111111111';
const _member = 'bbbbbbbb-0000-4000-8000-000000000001';
const _taskId = 'dddddddd-0000-4000-8000-000000000001';
const _sheetId = 'cccccccc-0000-4000-8000-000000000001';

Map<String, dynamic> _taskJson() => {
  'id': _taskId,
  'group_id': _gid,
  'sheet_id': _sheetId,
  'sheet_name': 'Sprint 1',
  'title': 'Tarea Silenciosa',
  'assigned_to': _member,
  'priority': 'media',
  'status': 'sin_empezar',
  'estimated_hours': 2.0,
};

Map<String, dynamic> _workspaceJson() => {
  'group': {'id': _gid, 'name': 'G', 'role': 'admin'},
  'kanban': {'todo': [], 'in_progress': [], 'done': []},
  'sprint_sheet': {
    'sheets': [
      {'id': _sheetId, 'name': 'Sprint 1'},
    ],
    'tasks': [_taskJson()],
  },
  'meetings': {'upcoming': []},
  'chat': {'provider': 'stream', 'token_endpoint': ''},
};

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('al guardar una tarea la tabla sigue visible mientras recarga', (
    tester,
  ) async {
    SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);

    // La segunda lectura del workspace queda retenida: así se puede comprobar
    // el estado intermedio de la recarga silenciosa.
    final refreshGate = Completer<void>();
    var workspaceCalls = 0;

    final service = SocialService(
      client: MockClient((request) async {
        final path = request.url.servicePath;
        if (request.method == 'GET' && path.endsWith('/workspace')) {
          workspaceCalls++;
          if (workspaceCalls > 1) await refreshGate.future;
          return http.Response(
            jsonEncode(_workspaceJson()),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'GET' && path.endsWith('/members')) {
          return http.Response(
            jsonEncode([
              {
                'id': 'm1',
                'group_id': _gid,
                'user_id': _member,
                'role': 'member',
                'display_name': 'Ana',
              },
            ]),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'GET' && path.contains('/hours')) {
          return http.Response(
            jsonEncode({'data': [], 'total_hours': 0}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'PATCH' && path.contains('/sprint-sheet/')) {
          return http.Response(
            jsonEncode({'message': 'ok', 'data': _taskJson()}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(service.dispose);

    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: SprintSheetScreen(groupId: _gid, service: service),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Tarea Silenciosa'), findsOneWidget);

    // Detalle de la tarea -> editar -> guardar.
    await tester.tap(find.textContaining('Tarea Silenciosa').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('EDITAR TAREA'));
    await tester.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.tap(find.text('GUARDAR'));

    // PATCH inmediato, pero la recarga posterior queda pendiente.
    await tester.pump();
    // Deja terminar la animación de cierre del diálogo sin usar
    // pumpAndSettle (la barra de progreso anima indefinidamente).
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('GUARDAR'), findsNothing);
    // La tabla NO se reemplaza por la pantalla de carga.
    expect(find.textContaining('Tarea Silenciosa'), findsOneWidget);
    expect(find.text('REGISTRO DE TAREAS'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('No se pudo cargar la hoja de sprint.'), findsNothing);

    refreshGate.complete();
    await tester.pumpAndSettle();

    expect(find.textContaining('Tarea Silenciosa'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
