import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/courses_service.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/academic/curriculum_screen.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CoursesService.instance.reset();
  });
  tearDown(() {
    SessionManager.clear();
    CoursesService.instance.reset();
  });

  Future<void> pumpCurriculum(
    WidgetTester tester,
    Size size, {
    AcademicApi? api,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: CurriculumScreen(api: api)));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
  }

  Future<AcademicApi> backendApi(List<Map<String, dynamic>> subjects) async {
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
    final api = AcademicApi(
      baseUrl: 'http://acad',
      client: MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/curricula') {
          return http.Response(
            jsonEncode({
              'items': [
                {'id': 'm1', 'name': 'Malla', 'semester_count': 8},
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'GET' &&
            request.url.path == '/curricula/m1/subjects') {
          return http.Response(
            jsonEncode({'items': subjects}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'PATCH' &&
            request.url.path.startsWith('/subjects/')) {
          final id = request.url.pathSegments.last;
          final patch = jsonDecode(request.body) as Map<String, dynamic>;
          final subject = subjects.firstWhere((s) => s['id'] == id);
          if (patch['clear_semester'] == true) {
            subject['semester'] = null;
          } else if (patch['semester'] != null) {
            subject['semester'] = patch['semester'];
          }
          return http.Response(
            jsonEncode(subject),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('not found', 404);
      }),
    );
    addTearDown(api.dispose);
    return api;
  }

  List<Map<String, dynamic>> testSubjects() => [
    {
      'id': 's1',
      'curriculum_id': 'm1',
      'name': 'Ramo Uno',
      'code': 'TST-101',
      'semester': 6,
      'credits': 5,
      'status': 'in_progress',
    },
    {
      'id': 's2',
      'curriculum_id': 'm1',
      'name': 'Ramo Dos',
      'code': 'TST-102',
      'semester': 6,
      'credits': 4,
      'status': 'pending',
    },
  ];

  void clearCourses() {
    for (final course in List.of(CoursesService.instance.courses)) {
      CoursesService.instance.removeCourse(course['id'] as String);
    }
  }

  testWidgets('despliega los semestres en una fila horizontal en desktop', (
    tester,
  ) async {
    await pumpCurriculum(tester, const Size(1600, 1000));

    expect(find.text('MI MALLA CURRICULAR'), findsOneWidget);
    for (var semester = 1; semester <= 8; semester++) {
      expect(find.text('SEMESTRE $semester'), findsOneWidget);
    }
    expect(find.text('Programación I'), findsOneWidget);

    // Fila horizontal única: los semestres 1 a 8 comparten la misma línea y
    // se recorren con scroll lateral, sin grillas de dos filas.
    final first = tester.getTopLeft(find.text('SEMESTRE 1'));
    final second = tester.getTopLeft(find.text('SEMESTRE 2'));
    final fifth = tester.getTopLeft(find.text('SEMESTRE 5'));
    expect(second.dy, closeTo(first.dy, 1));
    expect(second.dx, greaterThan(first.dx));
    expect(fifth.dy, closeTo(first.dy, 1));
    expect(fifth.dx, greaterThan(second.dx));

    final horizontalScrollable = find.byWidgetPredicate(
      (widget) =>
          widget is Scrollable && widget.axisDirection == AxisDirection.right,
    );
    expect(horizontalScrollable, findsWidgets);
    final position = tester
        .state<ScrollableState>(horizontalScrollable.first)
        .position;
    expect(position.maxScrollExtent, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('elimina de la malla un curso borrado en Mis Cursos', (
    tester,
  ) async {
    await pumpCurriculum(tester, const Size(1600, 1000));
    expect(find.text('Cálculo III'), findsOneWidget);

    CoursesService.instance.removeCourse('calc-3', asDeletion: true);
    await tester.pumpAndSettle();

    expect(find.text('Cálculo III'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('quita un ramo de la malla sin borrarlo de Mis Cursos', (
    tester,
  ) async {
    clearCourses();
    final subjects = testSubjects();
    final api = await backendApi(subjects);
    CoursesService.instance.addCourse({
      'id': 's1',
      'code': 'TST-101',
      'name': 'Ramo Uno',
      'credits': 5,
      'status': 'in_progress',
      'semester': 'Semestre 6',
    });
    await pumpCurriculum(tester, const Size(4000, 1000), api: api);

    expect(find.text('Ramo Uno'), findsOneWidget);
    expect(find.text('Ramo Dos'), findsOneWidget);

    await tester.ensureVisible(find.byIcon(Icons.close_rounded).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.close_rounded).first);
    await tester.pumpAndSettle();

    expect(find.text('Ramo Uno'), findsNothing);
    expect(find.text('Ramo Dos'), findsOneWidget);
    expect(subjects.map((s) => s['id']), ['s1', 's2']);
    expect(subjects.firstWhere((s) => s['id'] == 's1')['semester'], isNull);
    expect(CoursesService.instance.courses.any((c) => c['id'] == 's1'), isTrue);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await pumpCurriculum(tester, const Size(4000, 1000), api: api);

    expect(find.text('Ramo Uno'), findsNothing);
    expect(find.text('Ramo Dos'), findsOneWidget);
  });

  testWidgets('limpiar todo quita la malla y conserva Mis Cursos', (
    tester,
  ) async {
    clearCourses();
    final subjects = testSubjects();
    final api = await backendApi(subjects);
    CoursesService.instance.addCourse({
      'id': 's1',
      'code': 'TST-101',
      'name': 'Ramo Uno',
      'credits': 5,
      'status': 'in_progress',
      'semester': 'Semestre 6',
    });
    await pumpCurriculum(tester, const Size(4000, 1000), api: api);

    await tester.ensureVisible(find.text('LIMPIAR TODO').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('LIMPIAR TODO').first);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('LIMPIAR TODO'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Ramo Uno'), findsNothing);
    expect(find.text('Ramo Dos'), findsNothing);
    expect(subjects.map((s) => s['id']), ['s1', 's2']);
    expect(subjects.every((s) => s['semester'] == null), isTrue);
    expect(CoursesService.instance.courses.any((c) => c['id'] == 's1'), isTrue);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await pumpCurriculum(tester, const Size(4000, 1000), api: api);

    expect(find.text('Ramo Uno'), findsNothing);
    expect(find.text('Ramo Dos'), findsNothing);
  });

  testWidgets('agrega y elimina el último semestre', (tester) async {
    await pumpCurriculum(tester, const Size(1600, 1000));

    final add = find.text('AGREGAR SEMESTRE');
    await tester.ensureVisible(add);
    await tester.pumpAndSettle();
    await tester.tap(add);
    await tester.pumpAndSettle();

    expect(find.text('SEMESTRE 9'), findsOneWidget);
    expect(find.text('9 de 20'), findsOneWidget);

    final remove = find.text('ELIMINAR ÚLTIMO SEMESTRE');
    await tester.ensureVisible(remove);
    await tester.pumpAndSettle();
    await tester.tap(remove);
    await tester.pumpAndSettle();

    expect(find.text('SEMESTRE 9'), findsNothing);
    expect(find.text('8 de 20'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('movil conserva scroll horizontal con BouncingScrollPhysics', (
    tester,
  ) async {
    await pumpCurriculum(tester, const Size(390, 844));
    expect(find.text('SEMESTRE 1'), findsOneWidget);

    final outerList = find.byWidgetPredicate(
      (widget) =>
          widget is ListView && widget.scrollDirection == Axis.horizontal,
    );
    expect(outerList, findsOneWidget);
    expect(
      tester.widget<ListView>(outerList).physics,
      isA<BouncingScrollPhysics>(),
    );

    final horizontalScrollable = find.byWidgetPredicate(
      (widget) =>
          widget is Scrollable && widget.axisDirection == AxisDirection.right,
    );
    final position = tester
        .state<ScrollableState>(horizontalScrollable.first)
        .position;
    expect(position.pixels, 0);

    await tester.drag(outerList, const Offset(-500, 0));
    await tester.pump();
    expect(position.pixels, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('telefono angosto conserva la fila con scroll sin desbordes', (
    tester,
  ) async {
    await pumpCurriculum(tester, const Size(320, 800));

    expect(find.text('MI MALLA CURRICULAR'), findsOneWidget);
    expect(find.text('SEMESTRE 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
