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
import 'package:taller_integracion_front/features/academic/grade_scale.dart';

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

    // ---------------------------------------------------------------
    // 5_4_2: notas 1.0–7.0 / 10–70 al guardar.
    // ---------------------------------------------------------------

    String scoreText(WidgetTester tester, String gradeId) =>
        tester.widget<TextField>(scoreField(gradeId).first).controller!.text;

    Future<void> typeScore(
      WidgetTester tester,
      String gradeId,
      String text,
    ) async {
      await tester.enterText(scoreField(gradeId).first, text);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    testWidgets(
      '21. las notas guardadas se muestran sin cambiar su valor al abrir',
      (tester) async {
        final fake = await pump(tester, [
          _grade('g1', 'Prueba 1', 0.5, score: 40, date: '2026-12-12'),
          _grade('g2', 'Prueba 2', 0.5, score: 67, date: '2026-12-19'),
        ]);
        expect(scoreText(tester, 'g1'), '4.0');
        expect(scoreText(tester, 'g2'), '6.7');
        // Abrir no escribe nada.
        expect(fake.log.where((l) => !l.startsWith('GET')), isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '18/23/24. "40" y "4,0" guardan el mismo 40 por ID, sin duplicar ni '
      'tocar fechas, nombres ni ponderaciones',
      (tester) async {
        final fake = await pump(tester, [
          _grade('g1', 'Prueba 1', 0.3, date: '2026-12-12'),
          _grade('g2', 'Prueba 2', 0.3, date: '2026-12-19'),
          _grade('g3', 'Examen', 0.4, date: '2026-12-22'),
        ]);
        await typeScore(tester, 'g1', '40');
        await typeScore(tester, 'g2', '4,0');
        // La primera nota fijó 10–70: "4,0" se muestra como 40.
        expect(scoreText(tester, 'g1'), '40');
        expect(scoreText(tester, 'g2'), '40');
        await save(tester);

        expect(fake.log.where((l) => !l.startsWith('PATCH')), isEmpty);
        expect(fake.grades, hasLength(3));
        expect(fake.byId('g1')!['score'], 40);
        expect(fake.byId('g2')!['score'], 40);
        expect(fake.byId('g1')!['score'], isA<int>());
        expect(fake.byId('g3')!['score'], isNull);
        expect(fake.byId('g3')!['status'], 'pending');
        expect(fake.byId('g1')!['name'], 'Prueba 1');
        expect(fake.byId('g2')!['name'], 'Prueba 2');
        expect(fake.byId('g1')!['scheduled_date'], '2026-12-12T00:00:00Z');
        expect(fake.byId('g2')!['scheduled_date'], '2026-12-19T00:00:00Z');
        expect(fake.byId('g3')!['scheduled_date'], '2026-12-22T00:00:00Z');
        expect(fake.byId('g1')!['weight'], closeTo(0.3, 1e-9));
        expect(fake.byId('g3')!['weight'], closeTo(0.4, 1e-9));
        // Tras recargar se mantiene la escala elegida (no se mezclan).
        expect(scoreText(tester, 'g1'), '40');
        expect(scoreText(tester, 'g2'), '40');

        // Actualizar una nota: mismo ID, sin altas ni bajas.
        fake.log.clear();
        await typeScore(tester, 'g1', '5,5');
        expect(scoreText(tester, 'g1'), '55');
        await save(tester);
        expect(fake.log.where((l) => !l.startsWith('PATCH')), isEmpty);
        expect(fake.grades.map((g) => g['id']), ['g1', 'g2', 'g3']);
        expect(fake.byId('g1')!['score'], 55);
        expect(fake.byId('g1')!['scheduled_date'], '2026-12-12T00:00:00Z');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('18. una nota inválida no se guarda ni se recorta', (
      tester,
    ) async {
      final fake = await pump(tester, [
        _grade('g1', 'Prueba 1', 0.5, score: 50, date: '2026-12-12'),
        _grade('g2', 'Prueba 2', 0.5, date: '2026-12-19'),
      ]);
      for (final bad in ['80', '8,0', '0', '4,']) {
        fake.log.clear();
        await typeScore(tester, 'g2', bad);
        await save(tester);
        expect(
          fake.log.where((l) => !l.startsWith('GET')),
          isEmpty,
          reason: bad,
        );
        expect(fake.byId('g2')!['score'], isNull, reason: bad);
        expect(
          find.textContaining('No se guardó: Prueba 2'),
          findsWidgets,
          reason: bad,
        );
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        // El texto del usuario no se pierde.
        expect(scoreText(tester, 'g2'), bad);
      }
      expect(fake.byId('g1')!['score'], 50);
      expect(tester.takeException(), isNull);
    });

    // ---------------------------------------------------------------
    // Fase 17: edición inmediata y resultados en 1.0–7.0 (ramo).
    // ---------------------------------------------------------------

    List<String> resultTexts(WidgetTester tester, String title) {
      final card = find
          .ancestor(of: find.text(title), matching: find.byType(Column))
          .first;
      return tester
          .widgetList<Text>(
            find.descendant(of: card, matching: find.byType(Text)),
          )
          .map((t) => t.data ?? '')
          .toList();
    }

    Future<void> calculate(WidgetTester tester) async {
      final button = find.text('CALCULAR PROMEDIO');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    testWidgets('ramo: notas en 10–70, promedio en 1.0–7.0 y guardado por ID', (
      tester,
    ) async {
      final fake = await pump(tester, [
        _grade('g1', 'Prueba 1', 0.5, date: '2026-12-12'),
        _grade('g2', 'Prueba 2', 0.5, date: '2026-12-19'),
      ]);
      await typeScore(tester, 'g1', '40');
      await typeScore(tester, 'g2', '50');
      await calculate(tester);
      final texts = resultTexts(tester, 'PROMEDIO CALCULADO');
      expect(texts, contains('4.5'));
      expect(texts, isNot(contains('45')));
      // Las entradas conservan su formato de escritura.
      expect(scoreText(tester, 'g1'), '40');
      expect(scoreText(tester, 'g2'), '50');

      await save(tester);
      expect(fake.log.where((l) => !l.startsWith('PATCH')), isEmpty);
      expect(fake.grades, hasLength(2));
      expect(fake.byId('g1')!['score'], 40);
      expect(fake.byId('g2')!['score'], 50);
      expect(fake.byId('g1')!['name'], 'Prueba 1');
      expect(fake.byId('g2')!['scheduled_date'], '2026-12-19T00:00:00Z');
      expect(fake.byId('g2')!['weight'], closeTo(0.5, 1e-9));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'ramo: el campo con foco no se reescribe cuando otro fija la escala',
      (tester) async {
        final fake = await pump(tester, [
          _grade('g1', 'Prueba 1', 0.5, score: 40, date: '2026-12-12'),
          _grade('g2', 'Prueba 2', 0.5, date: '2026-12-19'),
        ]);
        expect(scoreText(tester, 'g1'), '4.0');
        // Escribe 60 en g2 y pasa a g1 sin Enter: confirmar g2 fija 10–70,
        // pero g1 (con foco) no cambia mientras se edita.
        await tester.enterText(scoreField('g2').first, '60');
        await tester.pump();
        await tester.tap(scoreField('g1').first);
        await tester.pumpAndSettle();
        expect(scoreText(tester, 'g2'), '60');
        expect(scoreText(tester, 'g1'), '4.0');
        // Al confirmarlo se normaliza una sola vez.
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(scoreText(tester, 'g1'), '40');
        await save(tester);
        expect(fake.byId('g1')!['score'], 40);
        expect(fake.byId('g2')!['score'], 60);
        expect(fake.grades, hasLength(2));
        expect(fake.byId('g1')!['scheduled_date'], '2026-12-12T00:00:00Z');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('ramo: Guardar confirma la nota recién escrita', (
      tester,
    ) async {
      final fake = await pump(tester, [
        _grade('g1', 'Prueba 1', 0.5, date: '2026-12-12'),
        _grade('g2', 'Prueba 2', 0.5, date: '2026-12-19'),
      ]);
      await typeScore(tester, 'g2', '50');
      // Sin Enter ni cambio de foco: Guardar la confirma.
      await tester.enterText(scoreField('g1').first, '4,5');
      await tester.pump();
      await save(tester);
      expect(fake.byId('g1')!['score'], 45);
      expect(fake.byId('g2')!['score'], 50);
      expect(scoreText(tester, 'g1'), '45');
      expect(fake.log.where((l) => l.startsWith('POST')), isEmpty);
      expect(tester.takeException(), isNull);
    });
  });

  group('calculadora local (5_4_2)', () {
    Future<void> pumpLocal(WidgetTester tester, {Key? key}) async {
      tester.view.physicalSize = const Size(1400, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: GradeCalculatorScreen(key: key, embedded: true),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Finder score(int i) => find
        .descendant(
          of: find.byKey(ValueKey('normal-$i')),
          matching: find.byType(TextField),
        )
        .first;

    String text(WidgetTester tester, int i) =>
        tester.widget<TextField>(score(i)).controller!.text;

    Future<void> type(WidgetTester tester, int i, String value) async {
      await tester.enterText(score(i), value);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
    }

    Future<void> setWeight(WidgetTester tester, int i, String value) async {
      await tester.enterText(find.byKey(ValueKey('weight-normal-$i')), value);
      await tester.pumpAndSettle();
    }

    Future<void> calculate(WidgetTester tester) async {
      final button = find.text('CALCULAR PROMEDIO');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    Finder indicator() => find.byKey(const ValueKey('grade-scale-indicator'));

    String indicatorText(WidgetTester tester) => tester
        .widget<Text>(
          find.descendant(of: indicator(), matching: find.byType(Text)),
        )
        .data!;

    testWidgets('caso A: empieza con 10 → 1.0 se muestra como 10', (
      tester,
    ) async {
      await pumpLocal(tester);
      expect(indicatorText(tester), contains('automática'));
      await type(tester, 0, '10');
      expect(indicatorText(tester), contains('10 – 70'));
      await type(tester, 1, '1.0');
      expect(text(tester, 0), '10');
      expect(text(tester, 1), '10');
      // La meta también pasa a la escala visible.
      expect(
        tester
            .widget<TextField>(
              find.descendant(
                of: find.ancestor(
                  of: find.text('Quiero un'),
                  matching: find.byType(Row),
                ),
                matching: find.byType(TextField),
              ),
            )
            .controller!
            .text,
        '40',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('caso B: empieza con 1,0 → 40 se muestra como 4.0', (
      tester,
    ) async {
      await pumpLocal(tester);
      await type(tester, 0, '1,0');
      expect(indicatorText(tester), contains('1.0 – 7.0'));
      await type(tester, 1, '40');
      // Lo que el usuario escribió en la escala vigente se respeta ("1,0").
      expect(text(tester, 0), '1,0');
      expect(text(tester, 1), '4.0');
      // Confirmar otra vez no reconvierte.
      await tester.tap(score(1));
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(text(tester, 1), '4.0');
      expect(tester.takeException(), isNull);
    });

    testWidgets('escritura a medias no cambia la escala; borrar todo la '
        'reinicia', (tester) async {
      await pumpLocal(tester);
      // "1" mientras se escribe "10": no se confirma, no hay escala.
      await tester.enterText(score(0), '1');
      await tester.pump();
      expect(indicatorText(tester), contains('automática'));
      await tester.enterText(score(0), '10');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(indicatorText(tester), contains('10 – 70'));
      expect(text(tester, 0), '10');

      await type(tester, 0, '');
      expect(indicatorText(tester), contains('automática'));
      await type(tester, 0, '4,5');
      expect(indicatorText(tester), contains('1.0 – 7.0'));
      expect(text(tester, 0), '4,5');
      expect(tester.takeException(), isNull);
    });

    testWidgets('error claro bajo el campo y sin cálculo con notas inválidas', (
      tester,
    ) async {
      await pumpLocal(tester);
      await tester.enterText(score(0), '75');
      await tester.pump();
      expect(find.text(gradeOutOfRangeMessage), findsOneWidget);
      await tester.enterText(score(0), '4,55');
      await tester.pump();
      expect(find.textContaining('un decimal'), findsOneWidget);
      // "4," mientras se escribe no avisa; al salir del campo sí.
      await tester.enterText(score(0), '4,');
      await tester.pump();
      expect(find.textContaining('incompleta'), findsNothing);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.textContaining('incompleta'), findsWidgets);
      await calculate(tester);
      expect(find.text('ERROR'), findsOneWidget);
      expect(find.text('PROMEDIO CALCULADO'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    Future<String> average(WidgetTester tester, String a, String b) async {
      await pumpLocal(tester, key: UniqueKey());
      await setWeight(tester, 0, '30'); // la última fila absorbe el 70
      await type(tester, 0, a);
      await type(tester, 4, b);
      await calculate(tester);
      expect(find.text('PROMEDIO CALCULADO'), findsOneWidget);
      final value = find.descendant(
        of: find
            .ancestor(
              of: find.text('PROMEDIO CALCULADO'),
              matching: find.byType(Column),
            )
            .first,
        matching: find.byType(Text),
      );
      return tester.widgetList<Text>(value).map((t) => t.data).join('|');
    }

    testWidgets('19/20. mismo promedio ponderado con ambas escalas', (
      tester,
    ) async {
      // 0.3 × 4.0 + 0.7 × 6.0 = 5.4
      final inTen = await average(tester, '40', '6,0');
      // Fase 17: el resultado se muestra en 1.0–7.0 aunque se escriba 10–70.
      expect(inTen, contains('5.4'));
      expect(inTen.split('|'), isNot(contains('54')));
      final inOne = await average(tester, '4,0', '60');
      expect(inOne, contains('5.4'));
      final mixed = await average(tester, '4.0', '6');
      expect(mixed, contains('5.4'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('22. otra calculadora (otro ramo) no hereda la escala', (
      tester,
    ) async {
      await pumpLocal(tester, key: const ValueKey('ramo-a'));
      await type(tester, 0, '50');
      expect(indicatorText(tester), contains('10 – 70'));
      await pumpLocal(tester, key: const ValueKey('ramo-b'));
      expect(indicatorText(tester), contains('automática'));
      expect(text(tester, 0), '');
      expect(tester.takeException(), isNull);
    });

    testWidgets('el indicador cambia la escala visible sin cambiar valores', (
      tester,
    ) async {
      await pumpLocal(tester);
      await type(tester, 0, '4,5');
      await tester.tap(indicator());
      await tester.pumpAndSettle();
      expect(text(tester, 0), '45');
      expect(indicatorText(tester), contains('10 – 70'));
      await tester.tap(indicator());
      await tester.pumpAndSettle();
      expect(text(tester, 0), '4.5');
      expect(tester.takeException(), isNull);
    });

    // ---------------------------------------------------------------
    // Fase 17: edición inmediata y resultados en 1.0–7.0.
    // ---------------------------------------------------------------

    List<String> resultTexts(WidgetTester tester, String title) {
      final card = find
          .ancestor(of: find.text(title), matching: find.byType(Column))
          .first;
      return tester
          .widgetList<Text>(
            find.descendant(of: card, matching: find.byType(Text)),
          )
          .map((t) => t.data ?? '')
          .toList();
    }

    testWidgets('caso 1: borrar dos notas y editar la restante 40 → 4.0 sin '
        'esperar', (tester) async {
      await pumpLocal(tester);
      for (final i in [0, 1, 2]) {
        await type(tester, i, '40');
      }
      expect(indicatorText(tester), contains('10 – 70'));
      await type(tester, 0, '');
      await type(tester, 1, '');
      // Inmediatamente: la única nota que queda decide la escala.
      await type(tester, 2, '4.0');
      expect(text(tester, 2), '4.0');
      expect(indicatorText(tester), contains('1.0 – 7.0'));
      // Y al revés: 4.0 → 40.
      await type(tester, 2, '40');
      expect(text(tester, 2), '40');
      expect(indicatorText(tester), contains('10 – 70'));
      // Confirmar otra vez no reconvierte.
      await tester.tap(score(2));
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(text(tester, 2), '40');
      expect(tester.takeException(), isNull);
    });

    testWidgets('con otras notas, 4.0 → 40 al confirmar y nunca a medias', (
      tester,
    ) async {
      await pumpLocal(tester);
      await type(tester, 0, '40');
      await type(tester, 1, '40');
      // Escritura paso a paso: el campo no se transforma mientras se escribe.
      for (final partial in ['4', '4.', '4.0']) {
        await tester.enterText(score(1), partial);
        await tester.pump();
        expect(text(tester, 1), partial);
      }
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(text(tester, 1), '40');
      // Ediciones consecutivas, con coma y punto.
      await type(tester, 0, '5,5');
      await type(tester, 1, '7.0');
      await type(tester, 2, '4,0');
      expect(
        [text(tester, 0), text(tester, 1), text(tester, 2)],
        ['55', '70', '40'],
      );
      expect(indicatorText(tester), contains('10 – 70'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('confirmar al perder el foco (tocar otro campo)', (
      tester,
    ) async {
      await pumpLocal(tester);
      await tester.enterText(score(0), '40');
      await tester.pump();
      await tester.tap(score(1));
      await tester.pumpAndSettle();
      expect(indicatorText(tester), contains('10 – 70'));
      await tester.enterText(score(1), '4,5');
      await tester.pump();
      await tester.tap(score(0));
      await tester.pumpAndSettle();
      expect(text(tester, 1), '45');
      expect(tester.takeException(), isNull);
    });

    Future<List<String>> run(
      WidgetTester tester,
      List<String> inputs, {
      String firstWeight = '50',
      String title = 'PROMEDIO CALCULADO',
    }) async {
      await pumpLocal(tester, key: UniqueKey());
      await setWeight(tester, 0, firstWeight); // la fila 5 absorbe el resto
      await type(tester, 0, inputs[0]);
      if (inputs.length > 1) await type(tester, 4, inputs[1]);
      await calculate(tester);
      expect(find.text(title), findsOneWidget);
      return resultTexts(tester, title);
    }

    testWidgets('resultados en 1.0–7.0 (tabla de ejemplos)', (tester) async {
      const cases = {
        ('40', '40'): '4.0',
        ('40', '50'): '4.5',
        ('40', '60'): '5.0',
        ('4.0', '5.0'): '4.5',
        ('1.0', '7.0'): '4.0',
        ('30', '50'): '4.0',
        ('55', '65'): '6.0',
        ('4,0', '50'): '4.5', // mezcla de escalas
        ('10', '70'): '4.0', // extremos válidos
        ('70', '7'): '7.0',
      };
      for (final e in cases.entries) {
        final texts = await run(tester, [e.key.$1, e.key.$2]);
        expect(texts, contains(e.value), reason: '${e.key}');
        // Nunca un resultado en 10–70.
        final asTen = e.value.replaceAll('.', '');
        expect(texts, isNot(contains(asTen)), reason: '${e.key}');
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('promedio ponderado con ambas escalas en 1.0–7.0', (
      tester,
    ) async {
      // 0.3 × 4.0 + 0.7 × 6.5 = 5.75 → 5.8 (half-up)
      final texts = await run(tester, ['40', '6,5'], firstWeight: '30');
      expect(texts, contains('5.8'));
      expect(texts, isNot(contains('58')));
      expect(tester.takeException(), isNull);
    });

    testWidgets('nota necesaria en 1.0–7.0 (relleno en la escala de campos)', (
      tester,
    ) async {
      // 30 al 50 %, meta 4.0: falta un 5.0 en el 50 % pendiente.
      final texts = await run(tester, [
        '30',
      ], title: 'NOTA NECESARIA PARA ALCANZAR TU META');
      expect(texts, contains('5.0'));
      expect(texts, isNot(contains('50')));
      // La meta (entrada) y el relleno (campo) siguen la escala de campos.
      expect(text(tester, 4), '50');
      expect(tester.takeException(), isNull);
    });
  });
}
