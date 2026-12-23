import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/core/widgets/task_title.dart';
import 'package:taller_integracion_front/features/workspace/sprint_sheet_screen.dart';

import 'support/service_uri.dart';

const _gid = '11111111-1111-1111-1111-111111111111';
const _anaId = 'bbbbbbbb-0000-4000-8000-000000000001';
const _betoId = 'bbbbbbbb-0000-4000-8000-000000000002';
const _taskId = 'dddddddd-0000-4000-8000-000000000001';
const _sheetId = 'cccccccc-0000-4000-8000-000000000001';

Map<String, dynamic> _taskJson(String title) => {
  'id': _taskId,
  'group_id': _gid,
  'sheet_id': _sheetId,
  'sheet_name': 'Sprint 1',
  'title': title,
  'assigned_to': _anaId,
  'priority': 'media',
  'status': 'sin_empezar',
  'estimated_hours': 2.0,
  'description': 'Detalle inicial',
};

class _SprintBackend {
  final List<Map<String, dynamic>> tasks = [_taskJson('Tarea Original')];
  final List<Map<String, dynamic>> posts = [];
  final List<Map<String, dynamic>> patches = [];
  var _created = 0;

  Future<http.Response> handle(http.Request request) async {
    final path = request.url.servicePath;
    if (request.method == 'GET' && path.endsWith('/workspace')) {
      return _json({
        'group': {'id': _gid, 'name': 'G', 'role': 'admin'},
        'kanban': {'todo': [], 'in_progress': [], 'done': []},
        'sprint_sheet': {
          'sheets': [
            {'id': _sheetId, 'name': 'Sprint 1'},
          ],
          'tasks': tasks,
        },
        'meetings': {'upcoming': []},
        'chat': {'provider': 'stream', 'token_endpoint': ''},
      });
    }
    if (request.method == 'GET' && path.endsWith('/members')) {
      return _json([
        {
          'id': 'm1',
          'group_id': _gid,
          'user_id': _anaId,
          'role': 'admin',
          'display_name': 'Ana',
        },
        {
          'id': 'm2',
          'group_id': _gid,
          'user_id': _betoId,
          'role': 'member',
          'display_name': 'Beto',
        },
      ]);
    }
    if (request.method == 'GET' && path.contains('/hours')) {
      return _json({'data': [], 'total_hours': 0});
    }
    if (request.method == 'POST' && path == '/groups/$_gid/sprint-sheet') {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      posts.add(body);
      final id = 'dddddddd-0000-4000-8000-00000000000${++_created + 1}';
      final created = {
        ..._taskJson(body['title'] as String),
        'id': id,
        'sheet_id': body['sheet_id'] ?? _sheetId,
        'assigned_to': body['assigned_to'],
        'priority': body['priority'],
        'status': body['status'],
        'estimated_hours': body['estimated_hours'],
        'description': body['description'],
      };
      tasks.add(created);
      return _json({'message': 'ok', 'data': created}, 201);
    }
    if (request.method == 'PATCH' &&
        path.startsWith('/groups/$_gid/sprint-sheet/')) {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      patches.add(body);
      final id = path.split('/').last;
      final task = tasks.firstWhere((item) => item['id'] == id);
      task.addAll(body);
      return _json({'message': 'ok', 'data': task});
    }
    return _json({}, 404);
  }

  http.Response _json(Object body, [int code = 200]) => http.Response(
    jsonEncode(body),
    code,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

String _fieldText(WidgetTester tester, Finder field) {
  return tester
      .widget<EditableText>(
        find.descendant(of: field, matching: find.byType(EditableText)),
      )
      .controller
      .text;
}

Future<void> _pumpSprint(WidgetTester tester, SocialService service) async {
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
}

Future<void> _tapDialogButton(WidgetTester tester, String label) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('RuneLengthLimitingTextInputFormatter', () {
    const formatter = RuneLengthLimitingTextInputFormatter(2);

    test('acepta textos dentro del límite sin cambios', () {
      const input = TextEditingValue(
        text: 'a😀',
        selection: TextSelection.collapsed(offset: 3),
      );
      expect(formatter.formatEditUpdate(TextEditingValue.empty, input), input);
    });

    test('trunca por runas Unicode y ajusta selección y composición', () {
      const input = TextEditingValue(
        text: 'a😀e\u0301',
        selection: TextSelection.collapsed(offset: 7),
        composing: TextRange(start: 1, end: 7),
      );
      final output = formatter.formatEditUpdate(TextEditingValue.empty, input);
      expect(output.text, 'a😀');
      expect(output.text.runes.length, 2);
      expect(output.selection.baseOffset, 3);
      expect(output.selection.extentOffset, 3);
      expect(output.composing, const TextRange(start: 1, end: 3));
    });
  });

  testWidgets('crear tarea en Sprint trunca a 300 runas al pegar y acepta 300',
      (tester) async {
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    final backend = _SprintBackend();
    final service = SocialService(client: MockClient(backend.handle));
    addTearDown(service.dispose);

    await _pumpSprint(tester, service);
    await tester.tap(find.byKey(const ValueKey('add-task-member-$_betoId')));
    await tester.pumpAndSettle();
    expect(find.text('NUEVA TAREA'), findsOneWidget);

    final titleField = find.byKey(const ValueKey('sprint-create-title'));
    expect(titleField, findsOneWidget);

    // Pegar 301 caracteres ASCII deja exactamente 300.
    await tester.enterText(titleField, 'x' * 301);
    await tester.pumpAndSettle();
    expect(_fieldText(tester, titleField), 'x' * 300);

    // 300 emojis son 300 runas (aunque ocupen 600 unidades UTF-16) y se
    // conservan; una runa extra se descarta como en el backend Go.
    final emoji = String.fromCharCode(0x1F600);
    final exact = emoji * 300;
    expect(exact.runes.length, 300);
    expect(exact.length, 600);
    await tester.enterText(titleField, '$exact$emoji');
    await tester.pumpAndSettle();
    expect(_fieldText(tester, titleField), exact);
    expect(_fieldText(tester, titleField).runes.length, 300);

    await _tapDialogButton(tester, 'CREAR');

    expect(find.text('NUEVA TAREA'), findsNothing);
    expect(backend.posts, hasLength(1));
    expect(backend.posts.single['title'], exact);
    expect(find.text(exact), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('editar tarea en Sprint trunca a 300 runas al pegar y conserva '
      'descripción', (tester) async {
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    final backend = _SprintBackend();
    final service = SocialService(client: MockClient(backend.handle));
    addTearDown(service.dispose);

    await _pumpSprint(tester, service);
    await tester.tap(find.text('Tarea Original').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('EDITAR TAREA'));
    await tester.pumpAndSettle();

    final titleField = find.byKey(const ValueKey('sprint-edit-title'));
    expect(titleField, findsOneWidget);

    // Pegar 301 caracteres deja exactamente 300.
    await tester.enterText(titleField, 'y' * 301);
    await tester.pumpAndSettle();
    final exact = 'y' * 300;
    expect(_fieldText(tester, titleField), exact);

    // Intentar añadir una runa más al alcanzar el límite no la incorpora.
    tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: '${exact}z',
        selection: const TextSelection.collapsed(offset: 301),
      ),
    );
    await tester.pumpAndSettle();
    expect(_fieldText(tester, titleField), exact);

    await _tapDialogButton(tester, 'GUARDAR');

    expect(find.text('EDITAR TAREA'), findsNothing);
    expect(backend.patches, hasLength(1));
    final payload = backend.patches.single;
    expect(payload['title'], exact);
    expect(payload['description'], 'Detalle inicial');
    expect(find.text(exact), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
