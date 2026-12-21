import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/features/workspace/sprint_sheet_screen.dart';
import 'package:taller_integracion_front/features/workspace/sprint_template.dart';

import 'support/service_uri.dart';

const _gid = '11111111-1111-1111-1111-111111111111';
const _sheetId = 'cccccccc-0000-4000-8000-000000000001';

Map<String, dynamic> _workspace() => {
  'group': {'id': _gid, 'name': 'G', 'role': 'admin'},
  'kanban': {'todo': [], 'in_progress': [], 'done': []},
  'sprint_sheet': {
    'sheets': [
      {'id': _sheetId, 'name': 'Sprint 1'},
    ],
    'tasks': [],
  },
  'meetings': {'upcoming': []},
  'chat': {'provider': 'stream', 'token_endpoint': ''},
};

const _members = [
  {
    'id': 'm1',
    'group_id': _gid,
    'user_id': 'u-ana',
    'role': 'admin',
    'display_name': 'Ana Muñoz',
    'email': 'ana@uct.cl',
  },
  {
    'id': 'm2',
    'group_id': _gid,
    'user_id': 'u-beto',
    'role': 'member',
    'display_name': 'Beto Rojas',
    'email': 'beto@uct.cl',
  },
];

/// Backend simulado: registra cada POST de tarea y responde 201, salvo los
/// títulos de [failTitles] (500) o todo si [forbidden] (403).
SocialService _service(
  List<Map<String, dynamic>> posted, {
  Set<String> failTitles = const {},
  bool forbidden = false,
}) {
  return SocialService(
    client: MockClient((request) async {
      final path = request.url.servicePath;
      http.Response json(Object body, [int status = 200]) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json'},
      );
      if (request.method == 'POST' && path == '/groups/$_gid/sprint-sheet') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (forbidden) {
          return json({'error': 'forbidden', 'message': 'no'}, 403);
        }
        if (failTitles.contains(body['title'])) {
          return json({'error': 'internal', 'message': 'x'}, 500);
        }
        posted.add(body);
        return json({
          'message': 'ok',
          'data': {
            'id': 'dddddddd-0000-4000-8000-00000000000${posted.length}',
            'group_id': _gid,
            'sheet_id': _sheetId,
            'title': body['title'],
            'assigned_to': body['assigned_to'],
            'priority': body['priority'],
            'status': body['status'],
            'estimated_hours': body['estimated_hours'],
          },
        }, 201);
      }
      if (path == '/groups/$_gid/members') return json(_members);
      return json(_workspace());
    }),
  );
}

Uint8List _csv(String text) => Uint8List.fromList(utf8.encode(text));

Future<void> _pump(
  WidgetTester tester,
  SocialService service,
  Uint8List bytes, {
  String name = 'sprint.csv',
  SprintTemplateLoader? templateLoader,
  SprintTemplateSaver? templateSaver,
}) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: SprintSheetScreen(
        groupId: _gid,
        service: service,
        pickSpreadsheet: () async => (name: name, bytes: bytes),
        templateLoader: templateLoader,
        templateSaver: templateSaver,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openImport(WidgetTester tester) async {
  final excel = find.byKey(const ValueKey('sprint-excel-button'));
  await tester.ensureVisible(excel);
  await tester.tap(excel);
  await tester.pumpAndSettle();
  final button = find.byKey(const ValueKey('import-sprint-tasks'));
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SessionManager.saveSession('jwt-test', {'id': 'u-ana'});
  });
  tearDown(SessionManager.clear);

  testWidgets('vista previa muestra válidas y errores; confirmar crea solo '
      'las válidas con el contrato del backend', (tester) async {
    final posted = <Map<String, dynamic>>[];
    final service = _service(posted);
    addTearDown(service.dispose);
    await _pump(
      tester,
      service,
      _csv(
        'Tarea;Integrante;Estado;Prioridad;Horas\n'
        'Diseñar login;ana@uct.cl;En proceso;Alta;2,5\n'
        ';;;;\n'
        'Escribir tests;Beto Rojas;;;3\n'
        'Fantasma;Nadie;;;1\n',
      ),
    );

    await _openImport(tester);

    expect(find.byKey(const ValueKey('sprint-import-preview')), findsOneWidget);
    expect(
      find.text('2 válidas · 1 con errores · 1 vacías omitidas'),
      findsOneWidget,
    );
    expect(find.text('Tarea → col. A'), findsOneWidget);
    expect(find.text('Horas → col. E'), findsOneWidget);
    expect(find.text('Diseñar login'), findsOneWidget);
    expect(
      find.text('Fila 5: "Nadie" no es integrante del grupo.'),
      findsOneWidget,
    );
    expect(posted, isEmpty, reason: 'nada se crea antes de confirmar');

    await tester.tap(find.text('IMPORTAR 2 TAREAS'));
    await tester.pumpAndSettle();

    expect(posted, [
      {
        'title': 'Diseñar login',
        'sheet_id': _sheetId,
        'assigned_to': 'u-ana',
        'priority': 'alta',
        'status': 'en_proceso',
        'estimated_hours': 2.5,
      },
      {
        'title': 'Escribir tests',
        'sheet_id': _sheetId,
        'assigned_to': 'u-beto',
        'priority': 'media',
        'status': 'sin_empezar',
        'estimated_hours': 3.0,
      },
    ]);
    expect(find.text('2 tareas importadas.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancelar la vista previa no crea tareas', (tester) async {
    final posted = <Map<String, dynamic>>[];
    final service = _service(posted);
    addTearDown(service.dispose);
    await _pump(tester, service, _csv('Tarea,Integrante\nA,Beto Rojas\n'));

    await _openImport(tester);
    await tester.tap(find.text('CANCELAR'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('sprint-import-preview')), findsNothing);
    expect(posted, isEmpty);
  });

  testWidgets('planilla sin encabezados no ofrece importar', (tester) async {
    final posted = <Map<String, dynamic>>[];
    final service = _service(posted);
    addTearDown(service.dispose);
    await _pump(tester, service, _csv('Nombre,Fecha\nx,y\n'));

    await _openImport(tester);

    expect(
      find.textContaining('No se encontró la fila de encabezados'),
      findsOneWidget,
    );
    expect(find.textContaining(RegExp(r'^IMPORTAR \d')), findsNothing);
    await tester.tap(find.text('CERRAR'));
    await tester.pumpAndSettle();
    expect(posted, isEmpty);
  });

  testWidgets('archivo .xls muestra error claro sin abrir vista previa', (
    tester,
  ) async {
    final posted = <Map<String, dynamic>>[];
    final service = _service(posted);
    addTearDown(service.dispose);
    await _pump(tester, service, _csv('x'), name: 'viejo.xls');

    await _openImport(tester);

    expect(find.byKey(const ValueKey('sprint-import-preview')), findsNothing);
    expect(
      find.textContaining('.xls antiguo no es compatible'),
      findsOneWidget,
    );
  });

  testWidgets('fallos parciales del backend se informan por fila', (
    tester,
  ) async {
    final posted = <Map<String, dynamic>>[];
    final service = _service(posted, failTitles: {'B'});
    addTearDown(service.dispose);
    await _pump(
      tester,
      service,
      _csv('Tarea,Integrante\nA,Beto Rojas\nB,Beto Rojas\nC,Beto Rojas\n'),
    );

    await _openImport(tester);
    await tester.tap(find.text('IMPORTAR 3 TAREAS'));
    await tester.pumpAndSettle();

    expect(posted.map((p) => p['title']), ['A', 'C']);
    expect(
      find.text('2 tareas importadas. Fallaron las filas 3.'),
      findsOneWidget,
    );
  });

  testWidgets('sin permisos corta la importación en el primer 403', (
    tester,
  ) async {
    final posted = <Map<String, dynamic>>[];
    final service = _service(posted, forbidden: true);
    addTearDown(service.dispose);
    await _pump(
      tester,
      service,
      _csv('Tarea,Integrante\nA,Beto Rojas\nB,Beto Rojas\n'),
    );

    await _openImport(tester);
    await tester.tap(find.text('IMPORTAR 2 TAREAS'));
    await tester.pumpAndSettle();

    expect(posted, isEmpty);
    expect(find.textContaining('No tienes permisos'), findsOneWidget);
  });

  testWidgets('descarga el excel de ejemplo con nombre y MIME de .xlsx', (
    tester,
  ) async {
    final service = _service([]);
    addTearDown(service.dispose);
    Uint8List? cargado;
    String? nombreGuardado;
    String? mimeGuardado;
    await _pump(
      tester,
      service,
      _csv('x'),
      templateLoader: () async {
        cargado = Uint8List.fromList([1, 2, 3]);
        return cargado!;
      },
      templateSaver: (bytes, name, mime) async {
        expect(bytes, [1, 2, 3]);
        nombreGuardado = name;
        mimeGuardado = mime;
        return name;
      },
    );

    final excel = find.byKey(const ValueKey('sprint-excel-button'));
    await tester.ensureVisible(excel);
    await tester.tap(excel);
    await tester.pumpAndSettle();
    final button = find.byKey(const ValueKey('download-sprint-template'));
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(cargado, isNotNull);
    expect(nombreGuardado, kSprintTemplateFileName);
    expect(mimeGuardado, kSprintTemplateMimeType);
    expect(
      find.textContaining('Planilla de ejemplo descargada'),
      findsOneWidget,
    );
  });

  testWidgets('si la descarga falla avisa sin mostrar códigos', (
    tester,
  ) async {
    final service = _service([]);
    addTearDown(service.dispose);
    await _pump(
      tester,
      service,
      _csv('x'),
      templateLoader: () async => Uint8List.fromList([1]),
      templateSaver: (_, _, _) async => null,
    );

    final excel = find.byKey(const ValueKey('sprint-excel-button'));
    await tester.ensureVisible(excel);
    await tester.tap(excel);
    await tester.pumpAndSettle();
    final button = find.byKey(const ValueKey('download-sprint-template'));
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(
      find.textContaining('No se pudo descargar la planilla de ejemplo'),
      findsOneWidget,
    );
  });
}
