import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/features/workspace/kanban_screen.dart';

import 'support/service_uri.dart';

const _gid = '11111111-1111-1111-1111-111111111111';
const _withDescId = 'aaaaaaaa-0000-4000-8000-000000000001';
const _legacyId = 'aaaaaaaa-0000-4000-8000-000000000002';
const _createdId = 'aaaaaaaa-0000-4000-8000-000000000101';
final String _longDescription = List.generate(
  5,
  (i) => 'Paso ${i + 1}: revisar el detalle completo de la tarea y anotar hallazgos.',
).join(' ');

class _FakeBoard {
  _FakeBoard() {
    tasks.addAll([
      {
        'id': _withDescId,
        'group_id': _gid,
        'board_id': 'bbbbbbbb-0000-4000-8000-000000000001',
        'board_name': 'General',
        'title': 'Tarea con descripción',
        'status': 'todo',
        'assigned_to': null,
        'due_date': null,
        'description': _longDescription,
        'created_at': '2026-09-01T12:00:00Z',
        'updated_at': '2026-09-01T12:00:00Z',
      },
      {
        'id': _legacyId,
        'group_id': _gid,
        'board_id': 'bbbbbbbb-0000-4000-8000-000000000001',
        'board_name': 'General',
        'title': 'Tarea antigua sin descripción',
        'status': 'todo',
        'assigned_to': null,
        'due_date': null,
        // Compatibilidad: tarea antigua sin clave description.
        'created_at': '2026-09-01T12:00:00Z',
        'updated_at': '2026-09-01T12:00:00Z',
      },
    ]);
  }

  final List<Map<String, dynamic>> tasks = [];
  final List<Map<String, dynamic>> mutations = [];
  final List<Map<String, dynamic>> members = [
    {
      'id': 'm1',
      'group_id': _gid,
      'user_id': 'u1',
      'role': 'admin',
      'display_name': 'Ana Soto',
    },
  ];
  int postAttempts = 0;
  int patchAttempts = 0;
  bool failTitleTooLong = false;
  bool failInvalidTitle = false;

  Future<http.Response> handle(http.Request r) async {
    final path = r.url.servicePath;
    if (r.method == 'GET' && path.endsWith('/workspace')) {
      List<Map<String, dynamic>> byStatus(String status) => tasks
          .where((t) => t['status'] == status)
          .map((t) => Map<String, dynamic>.from(t))
          .toList();
      return _json({
        'group': {'id': _gid, 'name': 'G', 'role': 'admin'},
        'kanban': {
          'todo': byStatus('todo'),
          'in_progress': byStatus('in_progress'),
          'done': byStatus('done'),
        },
        'sprint_sheet': {'sheets': [], 'tasks': []},
        'meetings': {'upcoming': []},
        'chat': {'provider': 'stream', 'token_endpoint': ''},
      });
    }
    if (r.method == 'GET' && path.endsWith('/members')) {
      return _json(members);
    }
    if (r.method == 'POST' && path.endsWith('/todo')) {
      postAttempts++;
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      if (failTitleTooLong ||
          (body['title'] as String? ?? '').runes.length > 300) {
        return _json({
          'error': 'El título no puede superar los 300 caracteres.',
          'code': 'title_too_long',
        }, 400);
      }
      if (failInvalidTitle ||
          (body['title'] as String? ?? '').trim().isEmpty) {
        return _json({
          'error': 'El título es obligatorio.',
          'code': 'invalid_title',
        }, 400);
      }
      mutations.add({'method': 'POST', 'path': path, 'body': body});
      final task = <String, dynamic>{
        'id': _createdId,
        'group_id': _gid,
        'board_id': 'bbbbbbbb-0000-4000-8000-000000000001',
        'board_name': 'General',
        'title': body['title'],
        'status': body['status'] ?? 'todo',
        'assigned_to': body['assigned_to'],
        'due_date': null,
        'description': body['description'],
        'created_at': '2026-09-02T12:00:00Z',
        'updated_at': '2026-09-02T12:00:00Z',
      };
      tasks.add(task);
      return _json({'data': task}, 201);
    }
    if (r.method == 'PATCH' && path.contains('/todo/')) {
      patchAttempts++;
      final body = jsonDecode(r.body) as Map<String, dynamic>;
      if (failTitleTooLong ||
          ((body['title'] as String?)?.runes.length ?? 0) > 300) {
        return _json({
          'error': 'El título no puede superar los 300 caracteres.',
          'code': 'title_too_long',
        }, 400);
      }
      if (failInvalidTitle ||
          (body.containsKey('title') &&
              (body['title'] as String).trim().isEmpty)) {
        return _json({
          'error': 'El título es obligatorio.',
          'code': 'invalid_title',
        }, 400);
      }
      mutations.add({'method': 'PATCH', 'path': path, 'body': body});
      final taskId = path.split('/').last;
      final task = tasks.firstWhere((t) => t['id'] == taskId);
      // PATCH parcial: solo cambia las claves presentes.
      if (body.containsKey('title')) task['title'] = body['title'];
      if (body.containsKey('status')) task['status'] = body['status'];
      if (body.containsKey('assigned_to')) {
        task['assigned_to'] = body['assigned_to'];
      }
      if (body.containsKey('description')) {
        final desc = (body['description'] as String?)?.trim() ?? '';
        task['description'] = desc.isEmpty ? null : desc;
      }
      return _json({'data': task});
    }
    return _json({}, 404);
  }

  http.Response _json(Object body, [int code = 200]) => http.Response(
    jsonEncode(body),
    code,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

Future<_FakeBoard> _pumpBoard(
  WidgetTester tester, {
  _FakeBoard? board,
  Size size = const Size(1440, 900),
}) async {
  SessionManager.saveSession('jwt-test', {'id': 'u'});
  addTearDown(SessionManager.clear);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final fake = board ?? _FakeBoard();
  final service = SocialService(client: MockClient(fake.handle));
  addTearDown(service.dispose);
  await tester.pumpWidget(
    MaterialApp(home: KanbanScreen(groupId: _gid, service: service)),
  );
  await tester.pumpAndSettle();
  return fake;
}

String _titleFieldText(WidgetTester tester, Finder field) {
  return tester
      .widget<EditableText>(
        find.descendant(of: field, matching: find.byType(EditableText)),
      )
      .controller
      .text;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    'ficha muestra descripción larga desde backend y "Sin descripción" en tarea antigua',
    (tester) async {
      await _pumpBoard(tester);

      expect(find.byKey(const ValueKey('kanban-desc-body-$_withDescId')), findsNothing);
      final withDescToggle = find.byKey(
        const ValueKey('kanban-desc-$_withDescId'),
      );
      final legacyToggle = find.byKey(const ValueKey('kanban-desc-$_legacyId'));
      expect(withDescToggle, findsOneWidget);
      expect(legacyToggle, findsOneWidget);
      expect(
        find.descendant(
          of: withDescToggle,
          matching: find.byIcon(Icons.notes_rounded),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: legacyToggle,
          matching: find.byIcon(Icons.notes_rounded),
        ),
        findsNothing,
      );

      await tester.tap(withDescToggle);
      await tester.pumpAndSettle();
      expect(find.text(_longDescription), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(withDescToggle);
      await tester.pumpAndSettle();
      expect(find.text(_longDescription), findsNothing);

      await tester.tap(legacyToggle);
      await tester.pumpAndSettle();
      expect(find.text('Sin descripción'), findsOneWidget);
      await tester.tap(legacyToggle);
      await tester.pumpAndSettle();
      expect(find.text('Sin descripción'), findsNothing);
    },
  );

  testWidgets(
    'detalle muestra descripción completa y editar otro campo la conserva',
    (tester) async {
      final board = await _pumpBoard(tester);

      await tester.tap(find.byIcon(Icons.more_vert_rounded).at(0));
      await tester.pumpAndSettle();
      expect(find.text('VER DETALLE'), findsOneWidget);
      await tester.tap(find.text('VER DETALLE'));
      await tester.pumpAndSettle();

      expect(find.text('KANBAN / DETALLE DE TAREA'), findsOneWidget);
      expect(find.text('DESCRIPCIÓN'), findsOneWidget);
      expect(find.text(_longDescription), findsOneWidget);

      await tester.tap(find.text('EDITAR TAREA'));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(2));
      expect(
        tester.widget<TextField>(fields.at(1)).controller?.text,
        _longDescription,
      );

      // Editar solo el título: la descripción se mantiene y se envía igual.
      await tester.enterText(fields.at(0), 'Título editado');
      await tester.tap(find.text('GUARDAR'));
      await tester.pumpAndSettle();

      final patch = board.mutations.last;
      expect(patch['method'], 'PATCH');
      final payload = patch['body'] as Map<String, dynamic>;
      expect(payload['title'], 'Título editado');
      expect(payload['description'], _longDescription);
      expect(find.text('Título editado'), findsOneWidget);

      // La ficha conserva la descripción tras recargar y editar otro campo.
      await tester.tap(
        find.byKey(const ValueKey('kanban-desc-$_withDescId')),
      );
      await tester.pumpAndSettle();
      expect(find.text(_longDescription), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('detalle de tarea antigua muestra "Sin descripción"', (
    tester,
  ) async {
    await _pumpBoard(tester);

    await tester.tap(find.byIcon(Icons.more_vert_rounded).at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('VER DETALLE'));
    await tester.pumpAndSettle();

    expect(find.text('KANBAN / DETALLE DE TAREA'), findsOneWidget);
    expect(find.text('Sin descripción'), findsOneWidget);
    expect(find.text('Tarea antigua sin descripción'), findsWidgets);

    await tester.tap(find.byKey(const Key('dialog-close')));
    await tester.pumpAndSettle();
    expect(find.text('KANBAN / DETALLE DE TAREA'), findsNothing);
  });

  testWidgets('crear tarea envía descripción al backend y la muestra', (
    tester,
  ) async {
    final board = await _pumpBoard(tester);

    await tester.tap(find.byTooltip('Agregar ficha').first);
    await tester.pumpAndSettle();
    expect(find.text('NUEVA TAREA'), findsOneWidget);

    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.at(0), 'Nueva tarea');
    await tester.enterText(fields.at(1), '  Detalle breve creado  ');
    await tester.tap(find.text('CREAR'));
    await tester.pumpAndSettle();

    final post = board.mutations.firstWhere((m) => m['method'] == 'POST');
    final payload = post['body'] as Map<String, dynamic>;
    expect(payload['title'], 'Nueva tarea');
    expect(payload['description'], 'Detalle breve creado');
    expect(find.text('Nueva tarea'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('kanban-desc-$_createdId')));
    await tester.pumpAndSettle();
    expect(find.text('Detalle breve creado'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'crear valida título obligatorio y limita a 300 runas con contador',
    (tester) async {
      final board = await _pumpBoard(tester);

      await tester.tap(find.byTooltip('Agregar ficha').first);
      await tester.pumpAndSettle();
      final titleField = find.byKey(const ValueKey('kanban-create-title'));
      expect(titleField, findsOneWidget);
      expect(find.text('0/300'), findsOneWidget);

      // Vacío: error de obligatorio, sin cerrar ni enviar.
      await tester.tap(find.text('CREAR'));
      await tester.pumpAndSettle();
      expect(find.text('NUEVA TAREA'), findsOneWidget);
      expect(find.text('El título es obligatorio.'), findsOneWidget);
      expect(board.postAttempts, 0);

      // Pegar 301 runas trunca a 300; el contador refleja el texto real.
      final tooLong = 'a' * 301;
      await tester.enterText(titleField, tooLong);
      await tester.pumpAndSettle();
      expect(_titleFieldText(tester, titleField), 'a' * 300);
      expect(find.text('300/300'), findsOneWidget);
      expect(
        find.text('El título no puede superar los 300 caracteres.'),
        findsNothing,
      );

      // Escribir una runa extra al alcanzar el límite no supera 300.
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: '${'a' * 300}b',
          selection: const TextSelection.collapsed(offset: 301),
        ),
      );
      await tester.pumpAndSettle();
      expect(_titleFieldText(tester, titleField), 'a' * 300);
      expect(find.text('300/300'), findsOneWidget);

      // 300 runas (150 grafemas combinados + 1 extra): corta por runas,
      // coherente con len([]rune(title)) del backend.
      final exact = 'e\u0301' * 150;
      expect(exact.runes.length, 300);
      await tester.enterText(titleField, '${exact}x');
      await tester.pumpAndSettle();
      expect(_titleFieldText(tester, titleField), exact);
      expect(find.text('300/300'), findsOneWidget);
      expect(
        find.text('El título no puede superar los 300 caracteres.'),
        findsNothing,
      );

      await tester.tap(find.text('CREAR'));
      await tester.pumpAndSettle();

      expect(find.text('NUEVA TAREA'), findsNothing);
      expect(board.postAttempts, 1);
      final post = board.mutations.singleWhere((m) => m['method'] == 'POST');
      expect((post['body'] as Map)['title'], exact);
      expect(find.text(exact), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'editar valida título obligatorio y limita a 300 runas conservando descripción',
    (tester) async {
      final board = await _pumpBoard(tester);

      await tester.tap(find.byIcon(Icons.more_vert_rounded).at(0));
      await tester.pumpAndSettle();
      await tester.tap(find.text('VER DETALLE'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('EDITAR TAREA'));
      await tester.pumpAndSettle();

      final titleField = find.byKey(const ValueKey('kanban-edit-title'));
      expect(titleField, findsOneWidget);

      // Vacío / solo espacios: bloqueado.
      await tester.enterText(titleField, '   ');
      await tester.pumpAndSettle();
      await tester.tap(find.text('GUARDAR'));
      await tester.pumpAndSettle();
      expect(find.text('EDITAR TAREA'), findsOneWidget);
      expect(find.text('El título es obligatorio.'), findsOneWidget);
      expect(board.patchAttempts, 0);

      // Pegar 301 runas se limita a 300 exactas; no aparece error de máximo.
      await tester.enterText(titleField, 'b' * 301);
      await tester.pumpAndSettle();
      final exact = 'b' * 300;
      expect(_titleFieldText(tester, titleField), exact);
      expect(find.text('300/300'), findsOneWidget);
      expect(
        find.text('El título no puede superar los 300 caracteres.'),
        findsNothing,
      );

      // Las 300 runas resultantes son válidas: guarda y conserva descripción.
      await tester.tap(find.text('GUARDAR'));
      await tester.pumpAndSettle();

      expect(find.text('EDITAR TAREA'), findsNothing);
      expect(board.patchAttempts, 1);
      final patch = board.mutations.singleWhere((m) => m['method'] == 'PATCH');
      final payload = patch['body'] as Map<String, dynamic>;
      expect(payload['title'], exact);
      expect(payload['description'], _longDescription);
      expect(find.text(exact), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('traduce title_too_long e invalid_title del backend', (
    tester,
  ) async {
    final board = _FakeBoard()..failTitleTooLong = true;
    await _pumpBoard(tester, board: board);

    await tester.tap(find.byTooltip('Agregar ficha').first);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('kanban-create-title')),
      'Título válido',
    );
    await tester.tap(find.text('CREAR'));
    await tester.pumpAndSettle();

    expect(find.text('NUEVA TAREA'), findsNothing);
    expect(board.postAttempts, 1);
    expect(
      find.text('El título no puede superar los 300 caracteres.'),
      findsOneWidget,
    );
    expect(find.text('OK'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    board.failTitleTooLong = false;
    board.failInvalidTitle = true;
    await tester.tap(find.byTooltip('Agregar ficha').first);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('kanban-create-title')),
      'Otro título',
    );
    await tester.tap(find.text('CREAR'));
    await tester.pumpAndSettle();

    expect(board.postAttempts, 2);
    expect(find.text('El título es obligatorio.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
