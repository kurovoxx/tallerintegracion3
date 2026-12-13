import 'support/service_uri.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/features/workspace/sprint_burndown_widgets.dart';
import 'package:taller_integracion_front/features/workspace/sprint_sheet_screen.dart';

/// El Burndown de una hoja solo debe considerar a los responsables que tienen
/// tareas en ESA hoja: ni el resto del grupo ni las tareas de otras hojas.
const _group = '11111111-1111-1111-1111-111111111111';
const _sheet1 = 'cccccccc-0000-4000-8000-000000000001';
const _sheet2 = 'cccccccc-0000-4000-8000-000000000002';

// Integrantes del grupo (5): solo algunos tienen tareas.
const _ana = 'bbbbbbbb-0000-4000-8000-000000000001';
const _beto = 'bbbbbbbb-0000-4000-8000-000000000002';
const _carla = 'bbbbbbbb-0000-4000-8000-000000000003';
const _dani = 'bbbbbbbb-0000-4000-8000-000000000004';
const _eva = 'bbbbbbbb-0000-4000-8000-000000000005';

Map<String, dynamic> _member(String id, String name) => {
  'id': 'm-$id',
  'group_id': _group,
  'user_id': id,
  'role': 'member',
  'display_name': name,
};

Map<String, dynamic> _task(
  String id,
  String sheet,
  String who,
  String title,
  double est,
) => {
  'id': id,
  'group_id': _group,
  'sheet_id': sheet,
  'sheet_name': sheet == _sheet1 ? 'Sprint 1' : 'Sprint 2',
  'title': title,
  'assigned_to': who,
  'priority': 'media',
  'status': 'en_proceso',
  'estimated_hours': est,
};

// Sprint 1: Ana (2 tareas), Beto (1), Carla (tarea de 0 h con horas).
// Sprint 2: Dani (1 tarea sin horas). Eva no tiene tareas.
final _tasks = [
  _task('t1', _sheet1, _ana, 'Ana A', 5), // 7 h  -> +2 excedidas
  _task('t2', _sheet1, _ana, 'Ana B', 4), // 1 h  -> 3 pendientes
  _task('t3', _sheet1, _beto, 'Beto A', 8), // 6 h  -> 2 pendientes
  _task('t4', _sheet1, _carla, 'Carla A', 0), // 1.5 h -> 1,5 excedidas
  _task('t5', _sheet2, _dani, 'Dani A', 6), // sin horas
];

const _hours = {
  't1': [
    {'log_date': '2026-09-28', 'hours': 4.0},
    {'log_date': '2026-09-29', 'hours': 3.0},
  ],
  't2': [
    {'log_date': '2026-09-28', 'hours': 1.0},
  ],
  't3': [
    {'log_date': '2026-09-30', 'hours': 6.0},
  ],
  't4': [
    {'log_date': '2026-10-01', 'hours': 1.5},
  ],
};

http.Response _ok(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

SocialService _service({required bool sheet2First}) {
  final sheets = [
    {
      'id': _sheet1,
      'name': 'Sprint 1',
      'period_start': '2026-09-28',
      'period_end': '2026-10-02',
    },
    {
      'id': _sheet2,
      'name': 'Sprint 2',
      'period_start': '2026-10-05',
      'period_end': '2026-10-09',
    },
  ];
  return SocialService(
    client: MockClient((request) async {
      final path = request.url.servicePath;
      if (request.method == 'GET' && path.endsWith('/workspace')) {
        return _ok({
          'group': {'id': _group, 'name': 'G', 'role': 'admin'},
          'kanban': {'todo': [], 'in_progress': [], 'done': []},
          'sprint_sheet': {
            'sheets': sheet2First ? sheets.reversed.toList() : sheets,
            'tasks': _tasks,
          },
          'meetings': {'upcoming': []},
          'chat': {'provider': 'stream', 'token_endpoint': ''},
        });
      }
      if (request.method == 'GET' && path.endsWith('/members')) {
        return _ok([
          _member(_ana, 'Ana'),
          _member(_beto, 'Beto'),
          _member(_carla, 'Carla'),
          _member(_dani, 'Dani'),
          _member(_eva, 'Eva'),
        ]);
      }
      if (request.method == 'GET' && path.contains('/hours')) {
        final id = path.split('/').reversed.skip(1).first;
        final rows = _hours[id] ?? const [];
        return _ok({
          'data': [
            for (final r in rows) {'task_id': id, ...r},
          ],
          'total_hours': rows.fold<double>(
            0,
            (a, r) => a + (r['hours'] as double),
          ),
        });
      }
      return http.Response('{}', 404);
    }),
  );
}

Future<void> _open(WidgetTester tester, SocialService service) async {
  tester.view.physicalSize = const Size(1280, 1400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: SprintSheetScreen(groupId: _group, service: service),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('VER GRÁFICO BURNDOWN'));
  await tester.pumpAndSettle();
}

/// Texto dentro del panel de avisos (la tabla del sprint repite los nombres).
Finder _inPanel(Finder f) =>
    find.descendant(of: find.byType(BurndownHoursPanel), matching: f);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('Sprint 1: solo sus 3 responsables; sin Dani ni Eva', (
    tester,
  ) async {
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    final service = _service(sheet2First: false);
    addTearDown(service.dispose);
    await _open(tester, service);

    // Pendientes: Ana 3 h (de 9 asignadas), Beto 2 h. Total 5 h, 2 responsables.
    expect(find.text('HORAS PENDIENTES (2)'), findsOneWidget);
    expect(find.text('3h pendientes de 9h asignadas'), findsOneWidget);
    expect(find.text('2h pendientes de 8h asignadas'), findsOneWidget);
    // Excedidas: Ana 2 h y Carla 1,5 h (tarea de 0 h con horas registradas).
    expect(find.text('HORAS EXCEDIDAS (2)'), findsOneWidget);
    expect(find.text('Tareas de Ana'), findsOneWidget);
    expect(find.text('Tareas de Carla'), findsOneWidget);
    expect(
      find.text(
        '2h excedidas; este tiempo adicional no se contabiliza '
        'en el progreso',
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        '1.5h excedidas; este tiempo adicional no se contabiliza '
        'en el progreso',
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'Pendientes: 5h (2 responsables)  •  Excedidas: 3.5h (2 responsables)',
      ),
      findsOneWidget,
    );
    // Miembros sin tareas en este sprint o con tareas de otro sprint.
    expect(_inPanel(find.text('Dani')), findsNothing);
    expect(find.text('Tareas de Dani'), findsNothing);
    expect(_inPanel(find.textContaining('Eva')), findsNothing);
    // Una sola fila por responsable en cada sección (Ana acumula sus 2 tareas).
    expect(_inPanel(find.text('Ana')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Sprint 2 (hoja activa): solo Dani; no mezcla el Sprint 1', (
    tester,
  ) async {
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    final service = _service(sheet2First: true);
    addTearDown(service.dispose);
    await _open(tester, service);

    expect(find.text('HORAS PENDIENTES (1)'), findsOneWidget);
    expect(_inPanel(find.text('Dani')), findsOneWidget);
    expect(find.text('6h pendientes de 6h asignadas'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('burndown-exceeded-section')),
      findsNothing,
    );
    for (final other in ['Ana', 'Beto', 'Carla', 'Eva']) {
      expect(_inPanel(find.textContaining(other)), findsNothing, reason: other);
    }
    expect(tester.takeException(), isNull);
  });
}
