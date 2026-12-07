import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/features/academic/academic_models.dart';
import 'package:taller_integracion_front/features/academic/performance_timeline.dart';

final _now = DateTime(2026, 12, 2);

PerformanceGrade _g(
  String subject,
  String name,
  double score,
  DateTime date, {
  double weight = 0.5,
  double credits = 5,
}) => PerformanceGrade(
  subjectId: subject,
  subjectName: subject,
  name: name,
  score: score,
  weight: weight,
  date: date,
  credits: credits,
);

void main() {
  group('computePerformanceTimeline', () {
    test(
      'caso de la referencia: 1,0 y luego 7,0 en otro curso -> 4,0 (+3,00)',
      () {
        final pts = computePerformanceTimeline([
          _g('dasdad', 'Prueba 1', 1, DateTime(2026, 12, 2)),
          _g('coso1', 'Prueba 2', 7, DateTime(2026, 12, 2)),
        ], _now);
        expect(pts.map((p) => p.average), [1.0, 4.0]);
        expect(pts[0].delta, isNull);
        expect(pts[1].delta, closeTo(3.0, 1e-9));
        expect(pts[1].grade.name, 'Prueba 2');
      },
    );

    test('promedio por curso ponderado por peso y general por créditos', () {
      final pts = computePerformanceTimeline([
        _g('A', 'a1', 6, DateTime(2026, 9, 1), weight: 0.3, credits: 10),
        _g('A', 'a2', 3, DateTime(2026, 9, 10), weight: 0.7, credits: 10),
        _g('B', 'b1', 7, DateTime(2026, 9, 20), weight: 1, credits: 5),
      ], _now);
      final courseA = (6 * 0.3 + 3 * 0.7) / 1.0;
      expect(pts[1].average, closeTo(courseA, 1e-9));
      expect(pts[2].average, closeTo((courseA * 10 + 7 * 5) / 15, 1e-9));
    });

    test('solo cuenta el semestre en curso y ordena por fecha', () {
      final pts = computePerformanceTimeline([
        _g('A', 'tarde', 7, DateTime(2026, 11, 1)),
        _g('A', 'viejo', 1, DateTime(2026, 5, 1)), // otro semestre
        _g('A', 'temprano', 5, DateTime(2026, 7, 2)),
      ], _now);
      expect(pts.map((p) => p.grade.name), ['temprano', 'tarde']);
    });

    test('mismo día conserva el orden de entrada', () {
      final d = DateTime(2026, 12, 1);
      final pts = computePerformanceTimeline([
        _g('A', 'x', 5, d),
        _g('B', 'y', 6, d),
        _g('C', 'z', 7, d),
      ], _now);
      expect(pts.map((p) => p.grade.name), ['x', 'y', 'z']);
    });

    test('semestre 1 abarca ene-jun', () {
      final pts = computePerformanceTimeline([
        _g('A', 'mar', 5, DateTime(2026, 3, 1)),
        _g('A', 'ago', 6, DateTime(2026, 8, 1)),
      ], DateTime(2026, 4, 10));
      expect(pts.map((p) => p.grade.name), ['mar']);
      expect(semesterLabel(DateTime(2026, 4, 10)), '2026-1');
      expect(semesterLabel(_now), '2026-2');
    });
  });

  group('filterPerformancePoints', () {
    final pts = computePerformanceTimeline([
      _g('A', 'hace 40 d', 4, DateTime(2026, 10, 23)),
      _g('A', 'hace 20 d', 5, DateTime(2026, 11, 12)),
      _g('A', 'hace 3 d', 6, DateTime(2026, 11, 29)),
    ], _now);

    test('semana, mes y semestre recortan la ventana', () {
      names(PerformancePeriod p) => filterPerformancePoints(
        pts,
        p,
        _now,
      ).map((e) => e.grade.name).toList();
      expect(names(PerformancePeriod.week), ['hace 3 d']);
      expect(names(PerformancePeriod.month), ['hace 20 d', 'hace 3 d']);
      expect(names(PerformancePeriod.semester).length, 3);
    });
  });

  group('performanceGradesFromNodes', () {
    AcademicGrade g(
      String name, {
      int? score,
      double weight = 0.5,
      String? date,
      String? created,
    }) => AcademicGrade(
      id: name,
      subjectId: 's',
      name: name,
      score: score,
      weight: weight,
      scheduledDate: date,
      createdAt: created,
    );

    test('escala 10-70 a 1-7, fecha programada o de creación', () {
      final r = performanceGradesFromNodes(
        subjectId: 's',
        subjectName: 'Curso',
        credits: 5,
        nodes: [
          AcademicGradeNode(
            grade: g('P1', score: 55, date: '2026-12-01T00:00:00Z'),
            children: const [],
          ),
          AcademicGradeNode(
            grade: g('P2', score: 70, created: '2026-12-02T12:00:00Z'),
            children: const [],
          ),
          AcademicGradeNode(grade: g('P3'), children: const []), // sin nota
          AcademicGradeNode(grade: g('P4', score: 40), children: const []),
        ],
      );
      expect(r.map((e) => e.name), ['P1', 'P2']); // P4 sin fecha se omite
      expect(r[0].score, 5.5);
      expect(r[0].date, DateTime(2026, 12, 1));
      expect(r[1].score, 7.0);
    });

    test('con subnotas usa el promedio ponderado y la fecha más reciente', () {
      final r = performanceGradesFromNodes(
        subjectId: 's',
        subjectName: 'Curso',
        credits: 5,
        nodes: [
          AcademicGradeNode(
            grade: g('Controles', weight: 0.4),
            children: [
              g('c1', score: 30, weight: 0.5, date: '2026-11-01'),
              g('c2', score: 60, weight: 0.5, date: '2026-11-10'),
              g('c3', weight: 0.5, date: '2026-11-20'), // pendiente
            ],
          ),
        ],
      );
      expect(r.single.score, 4.5);
      expect(r.single.date, DateTime(2026, 11, 10));
      expect(r.single.weight, 0.4);
    });
  });

  test('formatos y peso evaluado', () {
    expect(formatAverage(4.0), '4,0');
    expect(formatDelta(3), '+3,00');
    expect(formatDelta(-0.5), '-0,50');
    expect(formatShortDayEs(DateTime(2026, 12, 2)), '2 dic');
    expect(
      evaluatedWeightOf([
        {'graded_weight': 1.0, 'credits': 5},
        {'graded_weight': 0.0, 'credits': 5},
      ]),
      0.5,
    );
  });

  group('PerformanceTimelineCard', () {
    Widget host(List<PerformanceGrade> grades) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: PerformanceTimelineCard(
            grades: grades,
            evaluatedWeight: 1,
            now: _now,
          ),
        ),
      ),
    );

    testWidgets('muestra promedio, variación y línea de tiempo', (t) async {
      t.view.physicalSize = const Size(900, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        host([
          _g('dasdad', 'Prueba 1', 1, DateTime(2026, 12, 2)),
          _g('coso1', 'Prueba 2', 7, DateTime(2026, 12, 2)),
        ]),
      );
      expect(
        t.widget<Text>(find.byKey(const ValueKey('performance-average'))).data,
        '4,0',
      );
      expect(find.textContaining('+3,00', findRichText: true), findsOneWidget);
      expect(find.byKey(const ValueKey('performance-chart')), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('performance-timeline-toggle')));
      await t.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('performance-timeline')),
        findsOneWidget,
      );
      expect(
        find.textContaining('Primer promedio', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('↑ +3,00 puntos', findRichText: true),
        findsOneWidget,
      );
      expect(t.takeException(), isNull);
    });

    testWidgets('sin notas en la ventana muestra mensaje', (t) async {
      t.view.physicalSize = const Size(900, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(host([_g('A', 'vieja', 5, DateTime(2026, 8, 1))]));
      await t.tap(find.byKey(const ValueKey('performance-tab-week')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('performance-empty')), findsOneWidget);
      expect(find.text('—'), findsOneWidget);
    });
  });
}
