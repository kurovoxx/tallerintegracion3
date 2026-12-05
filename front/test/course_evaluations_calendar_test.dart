import 'support/service_uri.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/academic/academic_models.dart';
import 'package:taller_integracion_front/features/academic/course_evaluations_calendar.dart';
import 'package:taller_integracion_front/features/academic/evaluation_dates.dart';

// 5_2_2: calendario de evaluaciones dentro de un curso (scheduled_date).

AcademicGrade _grade(
  String id,
  String name, {
  String? date,
  int? score,
  double weight = 0.3,
  String? parent,
}) => AcademicGrade(
  id: id,
  subjectId: 's1',
  parentGradeId: parent,
  name: name,
  score: score,
  weight: weight,
  scheduledDate: date,
  status: score != null ? 'graded' : 'pending',
);

void main() {
  group('helpers de fechas', () {
    test('parsea date y timestamp del backend sin correr el día', () {
      expect(parseScheduledDate('2026-12-05'), DateTime(2026, 12, 5));
      expect(parseScheduledDate('2026-12-05T00:00:00Z'), DateTime(2026, 12, 5));
      expect(parseScheduledDate(null), isNull);
      expect(parseScheduledDate('2026-02-31'), isNull);
      expect(parseScheduledDate('basura'), isNull);
    });

    test('formatea yyyy-MM-dd', () {
      expect(formatIsoDate(DateTime(2026, 3, 7)), '2026-03-07');
      expect(scheduledDateOnly('2026-03-07T00:00:00Z'), '2026-03-07');
    });

    test('grilla del mes empieza en lunes y completa semanas', () {
      // Diciembre 2026 empieza en martes: 1 hueco inicial.
      final cells = monthGridDays(DateTime(2026, 12));
      expect(cells.length % 7, 0);
      expect(cells.first, isNull);
      expect(cells[1], DateTime(2026, 12, 1));
      expect(cells.whereType<DateTime>().length, 31);
      // Febrero 2027 empieza en lunes y tiene 28 días: 4 semanas exactas.
      expect(monthGridDays(DateTime(2027, 2)).length, 28);
    });

    test('agrupa tops y subnotas por día y detecta las sin fecha', () {
      final nodes = [
        AcademicGradeNode(
          grade: _grade('a', 'Certamen 1', date: '2026-12-10'),
          children: [
            _grade('a1', 'Parte 1', date: '2026-12-10', parent: 'a'),
            _grade('a2', 'Parte 2', parent: 'a'),
          ],
        ),
        AcademicGradeNode(grade: _grade('b', 'Proyecto'), children: const []),
      ];
      final byDay = groupEvaluationsByDay(nodes);
      expect(byDay[DateTime(2026, 12, 10)]!.map((g) => g.id), ['a', 'a1']);
      expect(undatedEvaluations(nodes).map((g) => g.id), ['a2', 'b']);
    });
  });

  group('widget', () {
    final nodes = [
      AcademicGradeNode(
        grade: _grade('c1', 'Certamen 1', date: '2026-12-10', score: 55),
        children: const [],
      ),
      AcademicGradeNode(
        grade: _grade('c2', 'Certamen 2', date: '2027-01-08'),
        children: const [],
      ),
      AcademicGradeNode(grade: _grade('p', 'Proyecto'), children: const []),
    ];

    Future<void> pump(
      WidgetTester tester, {
      ValueChanged<DateTime>? onSchedule,
      ValueChanged<AcademicGrade>? onEdit,
      ValueChanged<AcademicGrade>? onClear,
    }) async {
      tester.view.physicalSize = const Size(420, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: CourseEvaluationsCalendar(
                nodes: nodes,
                today: DateTime(2026, 12, 5),
                onScheduleOnDay: onSchedule ?? (_) {},
                onEditDate: onEdit ?? (_) {},
                onClearDate: onClear ?? (_) {},
              ),
            ),
          ),
        ),
      );
    }

    String monthLabel(WidgetTester tester) => tester
        .widget<Text>(find.byKey(const ValueKey('evaluations-calendar-month')))
        .data!;

    testWidgets('marca días con evaluaciones y muestra el detalle', (
      tester,
    ) async {
      await pump(tester);
      expect(monthLabel(tester), 'DICIEMBRE 2026');
      expect(
        find.byKey(const ValueKey('evaluations-calendar-count-2026-12-10')),
        findsOneWidget,
      );
      expect(find.text('1 evaluación sin fecha'), findsOneWidget);
      expect(find.text('Sin evaluaciones este día.'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('evaluations-calendar-day-2026-12-10')),
      );
      await tester.pump();
      expect(find.text('JUEVES 10 DE DICIEMBRE'), findsOneWidget);
      expect(find.text('Certamen 1'), findsOneWidget);
      expect(find.text('PONDERACIÓN 30%'), findsOneWidget);
      expect(find.text('NOTA 5.5'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('navega entre meses y vuelve a hoy', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(const ValueKey('evaluations-calendar-next')));
      await tester.pump();
      expect(monthLabel(tester), 'ENERO 2027');
      expect(
        find.byKey(const ValueKey('evaluations-calendar-count-2027-01-08')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('evaluations-calendar-prev')));
      await tester.tap(find.byKey(const ValueKey('evaluations-calendar-prev')));
      await tester.pump();
      expect(monthLabel(tester), 'NOVIEMBRE 2026');
      await tester.tap(
        find.byKey(const ValueKey('evaluations-calendar-today')),
      );
      await tester.pump();
      expect(monthLabel(tester), 'DICIEMBRE 2026');
    });

    testWidgets('acciones rápidas delegan día y evaluación', (tester) async {
      DateTime? scheduledOn;
      AcademicGrade? edited;
      AcademicGrade? cleared;
      await pump(
        tester,
        onSchedule: (d) => scheduledOn = d,
        onEdit: (g) => edited = g,
        onClear: (g) => cleared = g,
      );
      await tester.tap(
        find.byKey(const ValueKey('evaluations-calendar-day-2026-12-10')),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('evaluations-calendar-schedule')),
      );
      await tester.tap(
        find.byKey(const ValueKey('evaluations-calendar-edit-c1')),
      );
      await tester.tap(
        find.byKey(const ValueKey('evaluations-calendar-clear-c1')),
      );
      expect(scheduledOn, DateTime(2026, 12, 10));
      expect(edited?.id, 'c1');
      expect(cleared?.id, 'c1');
    });
  });

  group('diálogo programar', () {
    Future<ScheduleEvaluationResult?> open(
      WidgetTester tester, {
      required List<AcademicGrade> undated,
      double usedWeight = 0.5,
      required Future<void> Function() interact,
    }) async {
      ScheduleEvaluationResult? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showDialog<ScheduleEvaluationResult>(
                  context: context,
                  builder: (_) => ScheduleEvaluationDialog(
                    day: DateTime(2026, 12, 10),
                    undated: undated,
                    usedWeight: usedWeight,
                  ),
                );
              },
              child: const Text('abrir'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('abrir'));
      await tester.pumpAndSettle();
      await interact();
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('asigna una evaluación existente sin fecha', (tester) async {
      final proyecto = _grade('p', 'Proyecto');
      final result = await open(
        tester,
        undated: [proyecto],
        interact: () async {
          await tester.tap(find.byKey(const ValueKey('schedule-pick-p')));
          await tester.pump();
          await tester.tap(find.byKey(const ValueKey('schedule-submit')));
        },
      );
      expect(result?.existing?.id, 'p');
    });

    testWidgets('crea una nueva y no deja superar el 100%', (tester) async {
      final result = await open(
        tester,
        undated: const [],
        usedWeight: 0.8,
        interact: () async {
          await tester.enterText(
            find.byKey(const ValueKey('schedule-new-name')),
            'Control 3',
          );
          await tester.enterText(
            find.byKey(const ValueKey('schedule-new-weight')),
            '25',
          );
          await tester.tap(find.byKey(const ValueKey('schedule-submit')));
          await tester.pump();
          expect(find.text('Supera el 100% (disponible 20%)'), findsOneWidget);
          await tester.enterText(
            find.byKey(const ValueKey('schedule-new-weight')),
            '20,0',
          );
          await tester.tap(find.byKey(const ValueKey('schedule-submit')));
        },
      );
      expect(result?.existing, isNull);
      expect(result?.name, 'Control 3');
      expect(result?.weight, 0.2);
    });
  });

  group('AcademicApi', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    Future<AcademicApi> apiWith(MockClient client) async {
      await SessionManager.saveSession('jwt-test', {'id': 'u'});
      addTearDown(SessionManager.clear);
      final api = AcademicApi(client: client, baseUrl: 'http://acad');
      addTearDown(api.dispose);
      return api;
    }

    test(
      'setGradeScheduledDate envía yyyy-MM-dd y null para limpiar',
      () async {
        final bodies = <Map<String, dynamic>>[];
        final api = await apiWith(
          MockClient((r) async {
            expect(r.method, 'PATCH');
            expect(r.url.servicePath, '/grades/g1');
            bodies.add(jsonDecode(r.body) as Map<String, dynamic>);
            return http.Response('{}', 200);
          }),
        );
        await api.setGradeScheduledDate('g1', DateTime(2026, 12, 10, 18, 30));
        await api.setGradeScheduledDate('g1', null);
        expect(bodies[0], {'scheduled_date': '2026-12-10'});
        expect(bodies[1].containsKey('scheduled_date'), isTrue);
        expect(bodies[1]['scheduled_date'], isNull);
      },
    );

    test('saveGradeTree conserva las fechas al recrear el árbol', () async {
      final posts = <String, Map<String, dynamic>>{};
      var nextId = 0;
      final api = await apiWith(
        MockClient((r) async {
          final path = r.url.servicePath;
          if (r.method == 'GET') {
            return http.Response(
              jsonEncode({
                'items': [
                  {
                    'grade': {
                      'id': 'old1',
                      'subject_id': 's1',
                      'name': 'Certamen 1',
                      'weight': 0.5,
                      'scheduled_date': '2026-12-10T00:00:00Z',
                    },
                    'children': [
                      {
                        'id': 'old1a',
                        'subject_id': 's1',
                        'parent_grade_id': 'old1',
                        'name': 'Parte A',
                        'weight': 0.5,
                        'scheduled_date': '2026-12-11T00:00:00Z',
                      },
                    ],
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (r.method == 'DELETE') return http.Response('', 204);
          final body = jsonDecode(r.body) as Map<String, dynamic>;
          posts['$path:${body['name']}'] = body;
          return http.Response(jsonEncode({'id': 'new${nextId++}'}), 201);
        }),
      );
      await api.saveGradeTree(
        subjectId: 's1',
        tops: [
          GradeDraft(
            name: 'Certamen 1',
            weight: 0.5,
            children: [GradeDraft(name: 'Parte A', weight: 0.5)],
          ),
          GradeDraft(name: 'Examen', weight: 0.5),
        ],
      );
      expect(
        posts['/subjects/s1/grades:Certamen 1']!['scheduled_date'],
        '2026-12-10',
      );
      expect(
        posts['/grades/new0/children:Parte A']!['scheduled_date'],
        '2026-12-11',
      );
      expect(
        posts['/subjects/s1/grades:Examen']!.containsKey('scheduled_date'),
        isFalse,
      );
    });
  });
}
