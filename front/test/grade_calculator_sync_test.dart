// 5_4_1: calculadora y calendario representan la misma evaluación.
//
// Antes, guardar la calculadora borraba y recreaba todas las notas del ramo
// (IDs nuevos) y recuperaba la fecha por nombre: una evaluación creada desde
// el calendario después de abrir la calculadora, o renombrada, perdía su
// fecha (o se borraba). Ahora se guarda por ID: PATCH de nota/peso/estado,
// sin tocar la fecha, y nunca se borra lo que la calculadora no cargó.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/academic/grade_calculator_screen.dart';

import 'support/service_uri.dart';

/// Academic en memoria: un ramo `s1` ("Cálculo II") con notas anidadas.
class _FakeAcademic {
  _FakeAcademic(List<Map<String, dynamic>> grades)
    : grades = [for (final g in grades) Map<String, dynamic>.from(g)];

  final List<Map<String, dynamic>> grades;
  final List<String> log = [];
  var _next = 0;

  Map<String, dynamic>? byId(String id) {
    for (final g in grades) {
      if (g['id'] == id) return g;
    }
    return null;
  }

  List<Map<String, dynamic>> _tree() => [
    for (final top in grades.where((g) => g['parent_grade_id'] == null))
      {
        'grade': top,
        'children': grades
            .where((g) => g['parent_grade_id'] == top['id'])
            .toList(),
      },
  ];

  AcademicApi api() => AcademicApi(
    client: MockClient((r) async {
      final path = r.url.servicePath;
      Map<String, dynamic>? body() =>
          r.body.isEmpty ? null : jsonDecode(r.body) as Map<String, dynamic>;
      http.Response json(Object o, [int code = 200]) => http.Response(
        jsonEncode(o),
        code,
        headers: {'content-type': 'application/json'},
      );

      if (r.method == 'GET' && path == '/curricula') {
        return json({
          'items': [
            {'id': 'm1', 'user_id': 'u', 'name': 'Malla 2026'},
          ],
        });
      }
      if (r.method == 'GET' && path == '/curricula/m1/subjects') {
        return json({
          'items': [
            {'id': 's1', 'curriculum_id': 'm1', 'name': 'Cálculo II'},
          ],
        });
      }
      if (r.method == 'GET' && path == '/subjects/s1/grades') {
        return json({'items': _tree()});
      }
      if (r.method == 'GET' && path == '/subjects/s1/average') {
        return json({'average': null, 'status': 'in_progress'});
      }
      final created =
          RegExp(r'^/subjects/s1/grades$').hasMatch(path) ||
          RegExp(r'^/grades/([^/]+)/children$').hasMatch(path);
      if (r.method == 'POST' && created) {
        final b = body()!;
        final id = 'new${_next++}';
        final parent = RegExp(
          r'^/grades/([^/]+)/children$',
        ).firstMatch(path)?.group(1);
        grades.add({
          'id': id,
          'subject_id': 's1',
          'parent_grade_id': parent,
          'name': b['name'],
          'weight': b['weight'],
          'score': b['score'],
          'status': b['status'] ?? 'pending',
          'scheduled_date': b['scheduled_date'],
        });
        log.add('POST ${b['name']}');
        return json({'id': id}, 201);
      }
      final one = RegExp(r'^/grades/([^/]+)$').firstMatch(path);
      if (one != null) {
        final id = one.group(1)!;
        final g = byId(id);
        if (g == null) return json({'error': 'not_found'}, 404);
        if (r.method == 'PATCH') {
          final b = body()!;
          for (final k in b.keys) {
            g[k] = b[k];
          }
          log.add('PATCH $id ${b.keys.toList()..sort()}');
          return json(g);
        }
        if (r.method == 'DELETE') {
          grades.removeWhere(
            (x) => x['id'] == id || x['parent_grade_id'] == id,
          );
          log.add('DELETE $id');
          return http.Response('', 204);
        }
      }
      return json({'error': 'unexpected ${r.method} $path'}, 500);
    }),
    baseUrl: 'http://academic',
  );
}

Map<String, dynamic> _grade(
  String id,
  String name,
  double weight, {
  int? score,
  String? date,
  String? parent,
  String? status,
}) => {
  'id': id,
  'subject_id': 's1',
  'parent_grade_id': parent,
  'name': name,
  'weight': weight,
  'score': score,
  'status': status ?? (score == null ? 'pending' : 'graded'),
  'scheduled_date': date == null ? null : '${date}T00:00:00Z',
};

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
  });
  tearDown(SessionManager.clear);

  group('syncGradeTree (API)', () {
    test(
      'evaluación pendiente: PATCH sin fecha ni nombre, nada se recrea',
      () async {
        final fake = _FakeAcademic([
          _grade('g1', 'Prueba 1', 0.3, date: '2026-12-12'),
          _grade('g2', 'Prueba 2', 0.3, score: 55, date: '2026-12-19'),
          _grade('g3', 'Examen', 0.4, date: '2026-12-22'),
        ]);
        final api = fake.api();
        addTearDown(api.dispose);

        final res = await api.syncGradeTree(
          subjectId: 's1',
          knownIds: {'g1', 'g2', 'g3'},
          tops: [
            GradeDraft(id: 'g1', name: 'Prueba 1', weight: 0.3),
            GradeDraft(
              id: 'g2',
              name: 'Prueba 2',
              weight: 0.3,
              score: 60,
              status: 'graded',
            ),
            GradeDraft(id: 'g3', name: 'Examen', weight: 0.4),
          ],
        );

        expect(res.hasFailures, isFalse);
        expect(res.updated, 3);
        expect(res.created, 0);
        expect(res.deleted, 0);
        expect(fake.log.where((l) => !l.startsWith('PATCH')), isEmpty);
        // Los PATCH solo llevan nota, peso y estado: nunca fecha ni nombre.
        expect(fake.log, everyElement(endsWith('[score, status, weight]')));
        expect(fake.byId('g1')!['scheduled_date'], '2026-12-12T00:00:00Z');
        expect(fake.byId('g1')!['score'], isNull);
        expect(fake.byId('g2')!['score'], 60);
        expect(fake.byId('g3')!['scheduled_date'], '2026-12-22T00:00:00Z');
        expect(fake.grades, hasLength(3));
      },
    );

    test(
      'una evaluación que la calculadora no conoce aborta sin cambios',
      () async {
        final fake = _FakeAcademic([
          _grade('g1', 'Prueba 1', 0.5, date: '2026-12-12'),
          // Creada desde el calendario después de abrir la calculadora.
          _grade('g9', 'Control', 0.2, date: '2026-12-15'),
        ]);
        final api = fake.api();
        addTearDown(api.dispose);

        final res = await api.syncGradeTree(
          subjectId: 's1',
          knownIds: {'g1'},
          tops: [GradeDraft(id: 'g1', name: 'Prueba 1', weight: 1)],
        );

        expect(res.conflict, isTrue);
        expect(fake.log, isEmpty);
        expect(fake.byId('g9')!['scheduled_date'], '2026-12-15T00:00:00Z');
      },
    );

    test('alta, baja explícita y subnotas sin duplicar', () async {
      final fake = _FakeAcademic([
        _grade('g1', 'Prueba 1', 0.5, date: '2026-12-12'),
        _grade('g2', 'Prueba 2', 0.5),
        _grade('g2a', 'Parte A', 0.5, parent: 'g2', date: '2026-12-20'),
        _grade('g2b', 'Parte B', 0.5, parent: 'g2'),
      ]);
      final api = fake.api();
      addTearDown(api.dispose);

      final res = await api.syncGradeTree(
        subjectId: 's1',
        knownIds: {'g1', 'g2', 'g2a', 'g2b'},
        tops: [
          GradeDraft(
            id: 'g2',
            name: 'Prueba 2',
            weight: 0.6,
            children: [
              GradeDraft(id: 'g2a', name: 'Parte A', weight: 0.5),
              GradeDraft(name: 'Parte C', weight: 0.5),
            ],
          ),
          GradeDraft(name: 'NOTA 2', weight: 0.4),
        ],
      );

      expect(res.hasFailures, isFalse);
      expect(fake.log, contains('DELETE g1'));
      expect(fake.log, contains('DELETE g2b'));
      expect(fake.log.where((l) => l.startsWith('POST')), [
        'POST Parte C',
        'POST NOTA 2',
      ]);
      expect(fake.byId('g2a')!['scheduled_date'], '2026-12-20T00:00:00Z');
      expect(fake.grades.map((g) => g['name']), [
        'Prueba 2',
        'Parte A',
        'Parte C',
        'NOTA 2',
      ]);
    });
  });

  group('calculadora embebida', () {
    Future<_FakeAcademic> pump(
      WidgetTester tester,
      List<Map<String, dynamic>> grades, {
      int dataVersion = 0,
      _FakeAcademic? reuse,
      AcademicApi? api,
    }) async {
      final fake = reuse ?? _FakeAcademic(grades);
      final client = api ?? fake.api();
      tester.view.physicalSize = const Size(1200, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: GradeCalculatorScreen(
                embedded: true,
                initialCourse: 'Cálculo II',
                academicApi: client,
                dataVersion: dataVersion,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return fake;
    }

    Finder scoreField(String gradeId) => find.descendant(
      of: find.byKey(ValueKey('backend-$gradeId')),
      matching: find.byType(TextField),
    );

    Future<void> save(WidgetTester tester) async {
      final button = find.text('GUARDAR CAMBIOS');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    testWidgets(
      'muestra la evaluación pendiente y al guardar conserva su fecha e ID',
      (tester) async {
        final fake = await pump(tester, [
          _grade('g1', 'Prueba 1', 0.3, date: '2026-12-12'),
          _grade('g2', 'Prueba 2', 0.3, date: '2026-12-19'),
          _grade('g3', 'Examen', 0.4, date: '2026-12-22'),
        ]);
        // Las tres aparecen aunque no tengan nota.
        for (final id in ['g1', 'g2', 'g3']) {
          expect(find.byKey(ValueKey('backend-$id')), findsOneWidget);
        }

        // Nota en la Prueba 2 (primer campo de la fila = nota).
        await tester.enterText(scoreField('g2').first, '5.5');
        await tester.pumpAndSettle();
        await save(tester);

        expect(fake.log.where((l) => !l.startsWith('PATCH')), isEmpty);
        expect(fake.grades.map((g) => g['id']), ['g1', 'g2', 'g3']);
        expect(fake.byId('g2')!['score'], 55);
        expect(fake.byId('g2')!['status'], 'graded');
        expect(fake.byId('g1')!['scheduled_date'], '2026-12-12T00:00:00Z');
        expect(fake.byId('g1')!['score'], isNull);
        expect(fake.byId('g1')!['status'], 'pending');
        expect(fake.byId('g1')!['weight'], closeTo(0.3, 1e-9));
        expect(fake.byId('g3')!['weight'], closeTo(0.4, 1e-9));
        expect(find.text('Notas guardadas correctamente'), findsOneWidget);

        // Guardar otra vez no duplica ni recrea.
        fake.log.clear();
        await save(tester);
        expect(fake.grades, hasLength(3));
        expect(fake.log.where((l) => !l.startsWith('PATCH')), isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'una evaluación creada desde el calendario no se borra: recarga y avisa',
      (tester) async {
        final fake = await pump(tester, [
          _grade('g1', 'Prueba 1', 0.5, date: '2026-12-12'),
        ]);
        // El calendario crea otra evaluación mientras la calculadora sigue
        // abierta (antes, guardar la borraba junto con su fecha).
        fake.grades.add(_grade('g9', 'Control', 0.2, date: '2026-12-15'));

        await save(tester);

        expect(fake.log.where((l) => !l.startsWith('GET')), isEmpty);
        expect(fake.byId('g9')!['scheduled_date'], '2026-12-15T00:00:00Z');
        expect(
          find.textContaining('cambiaron en otra sección'),
          findsOneWidget,
        );
        // Tras recargar la calculadora ya muestra la nueva evaluación.
        expect(find.byKey(const ValueKey('backend-g9')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'un cambio del calendario (dataVersion) recarga la calculadora',
      (tester) async {
        final fake = _FakeAcademic([
          _grade('g1', 'Prueba 1', 0.5, date: '2026-12-12'),
        ]);
        final api = fake.api();
        addTearDown(api.dispose);
        await pump(tester, const [], reuse: fake, api: api);
        expect(find.byKey(const ValueKey('backend-g9')), findsNothing);

        fake.grades.add(_grade('g9', 'Control', 0.2, date: '2026-12-15'));
        await pump(tester, const [], reuse: fake, api: api, dataVersion: 1);

        expect(find.byKey(const ValueKey('backend-g9')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('ponderaciones sobre 100% no se guardan', (tester) async {
      final fake = await pump(tester, [
        _grade('g1', 'Prueba 1', 0.6, date: '2026-12-12'),
        _grade('g2', 'Prueba 2', 0.4, date: '2026-12-19'),
      ]);
      // Escribir el peso de la última fila directamente (no la recalcula).
      await tester.enterText(
        find.byKey(const ValueKey('weight-backend-g2')),
        '70',
      );
      await tester.pumpAndSettle();
      await save(tester);

      expect(fake.log.where((l) => !l.startsWith('GET')), isEmpty);
      expect(find.textContaining('no pueden superar el 100%'), findsWidgets);
      expect(fake.byId('g2')!['weight'], closeTo(0.4, 1e-9));
      expect(tester.takeException(), isNull);
    });
  });
}
