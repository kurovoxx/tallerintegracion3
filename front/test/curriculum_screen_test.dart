import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/courses_service.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/academic/courses_screen.dart';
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

  Future<AcademicApi> backendApi(
    List<Map<String, dynamic>> subjects, {
    List<Map<String, dynamic>>? links,
  }) async {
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
        if (request.method == 'GET' &&
            request.url.path.endsWith('/schedules')) {
          return http.Response(
            jsonEncode({'items': []}),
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
        if (links != null) {
          if (request.method == 'GET' &&
              request.url.path == '/curricula/m1/prerequisites') {
            return http.Response(
              jsonEncode({'items': links}),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          final segs = request.url.pathSegments;
          if (request.method == 'POST' &&
              segs.length == 3 &&
              segs[0] == 'subjects' &&
              segs[2] == 'prerequisites') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final id = 'p${links.length + 1}';
            links.add({
              'id': id,
              'subject_id': segs[1],
              'required_subject_id': body['required_subject_id'],
            });
            return http.Response(
              jsonEncode({'id': id}),
              201,
              headers: {'content-type': 'application/json'},
            );
          }
          if (request.method == 'DELETE' &&
              segs.length == 2 &&
              segs[0] == 'prerequisites') {
            links.removeWhere((l) => l['id'] == segs[1]);
            return http.Response('', 204);
          }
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
    // El scroll vertical ocupa todo el ancho de la ventana (barra al borde
    // derecho), con el contenido centrado en su ancho máximo.
    final verticalScroll = find.byWidgetPredicate(
      (widget) =>
          widget is Scrollable && widget.axisDirection == AxisDirection.down,
    );
    final verticalRect = tester.getRect(verticalScroll.first);
    expect(verticalRect.left, 0);
    expect(verticalRect.right, 1600);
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

  testWidgets(
    'con backend no mezcla los cursos de ejemplo aunque no se abra Mis Cursos',
    (tester) async {
      // El servicio sigue como al iniciar la app: solo cursos de ejemplo.
      final samples = [
        for (final c in CoursesService.instance.courses) c['name'] as String,
      ];
      expect(samples, contains('Cálculo III'));
      final api = await backendApi([
        ...testSubjects(),
        {
          'id': 's3',
          'curriculum_id': 'm1',
          'name': 'Ramo Tres',
          'code': 'TST-001',
          'semester': 1,
          'credits': 6,
          'status': 'approved',
        },
        {
          // Mismo código que un curso de ejemplo aprobado de 5 créditos.
          'id': 's4',
          'curriculum_id': 'm1',
          'name': 'Ramo Cuatro',
          'code': 'INF-330',
          'semester': 7,
          'credits': 8,
          'status': 'pending',
        },
      ]);

      void expectOnlyBackendSubjects() {
        for (final name in samples) {
          expect(find.text(name), findsNothing);
        }
        expect(find.text('Ramo Cuatro'), findsOneWidget);
        expect(find.text('6 créditos aprobados'), findsOneWidget);
        expect(find.text('23 créditos en la malla'), findsOneWidget);
      }

      await pumpCurriculum(tester, const Size(4000, 1000), api: api);
      expectOnlyBackendSubjects();

      // Tampoco entran si el servicio avisa un cambio con la malla abierta.
      CoursesService.instance.updateCourse('calc-3', {'progress': 70});
      await tester.pumpAndSettle();
      expectOnlyBackendSubjects();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('con backend refleja en la malla los cambios de Mis Cursos', (
    tester,
  ) async {
    final api = await backendApi(testSubjects());
    tester.view.physicalSize = const Size(1400, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: CoursesScreen(api: api)));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
    // Los reales reemplazan a los de ejemplo, el último del backend primero.
    expect(CoursesService.instance.courses.map((c) => c['id']), ['s2', 's1']);

    await pumpCurriculum(tester, const Size(4000, 1000), api: api);
    expect(find.text('0 créditos aprobados'), findsOneWidget);
    expect(find.text('9 créditos en la malla'), findsOneWidget);

    CoursesService.instance.updateCourse('s2', {'status': 'approved'});
    await tester.pumpAndSettle();
    expect(find.text('4 créditos aprobados'), findsOneWidget);

    CoursesService.instance.removeCourse('s1', asDeletion: true);
    await tester.pumpAndSettle();
    expect(find.text('Ramo Uno'), findsNothing);
    expect(find.text('4 créditos en la malla'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('con backend no mezcla los cursos que dejó otra malla', (
    tester,
  ) async {
    CoursesService.instance.replaceAll([
      {
        'id': 'x1',
        'code': 'TST-101',
        'name': 'Ramo Ajeno',
        'credits': 9,
        'status': 'approved',
        'semester': 'Semestre 2',
      },
      {
        'id': 'x2',
        'code': 'TST-999',
        'name': 'Otro Ajeno',
        'credits': 9,
        'status': 'approved',
        'semester': 'Semestre 2',
      },
    ], curriculumId: 'm2');
    final api = await backendApi(testSubjects());
    await pumpCurriculum(tester, const Size(4000, 1000), api: api);
    CoursesService.instance.updateCourse('x1', {'credits': 8});
    await tester.pumpAndSettle();

    expect(find.text('Otro Ajeno'), findsNothing);
    expect(find.text('0 créditos aprobados'), findsOneWidget);
    expect(find.text('9 créditos en la malla'), findsOneWidget);
  });

  testWidgets('al abrir la malla manda el backend y no una carga antigua', (
    tester,
  ) async {
    // Después de cargar Mis Cursos, en otro dispositivo se aprobó un ramo y se
    // borró otro.
    CoursesService.instance.replaceAll([
      {
        'id': 's1',
        'code': 'TST-101',
        'name': 'Ramo Uno',
        'credits': 5,
        'status': 'in_progress',
        'semester': 'Semestre 6',
      },
      {
        'id': 's9',
        'code': 'TST-109',
        'name': 'Ramo Borrado',
        'credits': 7,
        'status': 'pending',
        'semester': 'Semestre 6',
      },
    ], curriculumId: 'm1');
    final subjects = testSubjects();
    subjects.first['status'] = 'approved';
    final api = await backendApi(subjects);
    await pumpCurriculum(tester, const Size(4000, 1000), api: api);

    expect(find.text('Ramo Borrado'), findsNothing);
    expect(find.text('5 créditos aprobados'), findsOneWidget);
    expect(find.text('9 créditos en la malla'), findsOneWidget);
  });

  testWidgets('sin backend refleja un curso creado y editado en Mis Cursos', (
    tester,
  ) async {
    CoursesService.instance.addCourse({
      'id': 'course-1',
      'code': 'NVO-100',
      'name': 'Ramo Nuevo',
      'credits': 3,
      'status': 'pending',
      'semester': 'Semestre 5',
    });
    await pumpCurriculum(tester, const Size(4000, 1000));
    expect(find.text('Ramo Nuevo'), findsOneWidget);
    expect(find.text('25 créditos aprobados'), findsOneWidget);
    expect(find.text('73 créditos en la malla'), findsOneWidget);

    CoursesService.instance.updateCourse('course-1', {
      'credits': 4,
      'status': 'approved',
    });
    await tester.pumpAndSettle();
    expect(find.text('29 créditos aprobados'), findsOneWidget);
    expect(find.text('74 créditos en la malla'), findsOneWidget);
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

  testWidgets(
    'arrastrar el conector crea un requisito y tocar el hilo lo quita',
    (tester) async {
      clearCourses();
      final subjects = [
        {
          'id': 's1',
          'curriculum_id': 'm1',
          'name': 'Ramo Base',
          'code': 'TST-101',
          'semester': 1,
          'credits': 5,
          'status': 'in_progress',
        },
        {
          'id': 's2',
          'curriculum_id': 'm1',
          'name': 'Ramo Avanzado',
          'code': 'TST-201',
          'semester': 2,
          'credits': 5,
          'status': 'pending',
        },
      ];
      final links = <Map<String, dynamic>>[];
      final api = await backendApi(subjects, links: links);
      await pumpCurriculum(tester, const Size(4000, 1000), api: api);

      expect(find.text('Req: TST-101'), findsNothing);

      // Arrastra el conector de "Ramo Base" hasta la tarjeta de "Ramo Avanzado".
      final knob = find.byKey(const ValueKey('link-knob-s1'));
      final gesture = await tester.startGesture(tester.getCenter(knob));
      final target = tester.getCenter(find.text('Ramo Avanzado'));
      for (var i = 1; i <= 10; i++) {
        await gesture.moveTo(
          Offset.lerp(tester.getCenter(knob), target, i / 10)!,
        );
        await tester.pump();
      }
      await gesture.up();
      await tester.pumpAndSettle();

      expect(links, hasLength(1));
      expect(links.single['subject_id'], 's2');
      expect(links.single['required_subject_id'], 's1');
      expect(find.text('Req: TST-101'), findsOneWidget);

      // Arrastrar en sentido contrario cerraría un ciclo: no se envía nada.
      final back = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('link-knob-s2'))),
      );
      await back.moveTo(tester.getCenter(find.text('Ramo Base')));
      await tester.pump();
      await back.up();
      await tester.pumpAndSettle();
      expect(links, hasLength(1));
      expect(find.textContaining('se formaría un ciclo'), findsOneWidget);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      // El hilo pasa por el punto medio entre ambas tarjetas (hueco entre
      // columnas): tocarlo ofrece quitar el requisito.
      final from = tester.getCenter(knob);
      final toCard = tester.getRect(find.byKey(const ValueKey('link-knob-s2')));
      final cardLeft = tester
          .getRect(
            find
                .ancestor(
                  of: find.text('Ramo Avanzado'),
                  matching: find.byType(Stack),
                )
                .first,
          )
          .left;
      final mid = Offset(
        (from.dx + cardLeft) / 2,
        (from.dy + toCard.center.dy) / 2,
      );
      await tester.tapAt(mid);
      await tester.pumpAndSettle();
      expect(find.text('QUITAR REQUISITO'), findsOneWidget);
      await tester.tap(find.text('QUITAR'));
      await tester.pumpAndSettle();

      expect(links, isEmpty);
      expect(find.text('Req: TST-101'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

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
          widget is SingleChildScrollView &&
          widget.scrollDirection == Axis.horizontal,
    );
    expect(outerList, findsOneWidget);
    expect(
      tester.widget<SingleChildScrollView>(outerList).physics,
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

  for (final (name, size) in [
    ('parado', const Size(360, 640)),
    ('acostado', const Size(800, 360)),
  ]) {
    testWidgets('en el movil $name la pagina baja al arrastrar sobre un '
        'semestre', (tester) async {
      // Cada semestre tenía su propio scroll vertical: se quedaba con el gesto
      // y no se podía llegar al resto de la malla.
      await pumpCurriculum(tester, size);

      final title = find.text('SEMESTRE 1');
      final area = tester.getRect(title);
      if (area.bottom + 60 > size.height) {
        // Acostado, primero hay que pasar la cabecera.
        await tester.dragFrom(const Offset(200, 100), const Offset(0, -160));
        await tester.pumpAndSettle();
      }
      final before = tester.getTopLeft(title).dy;
      await tester.dragFrom(
        tester.getCenter(title) + const Offset(0, 60),
        const Offset(0, -160),
      );
      await tester.pumpAndSettle();

      expect(tester.getTopLeft(title).dy, lessThan(before - 100));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('telefono angosto conserva la fila con scroll sin desbordes', (
    tester,
  ) async {
    await pumpCurriculum(tester, const Size(320, 800));

    expect(find.text('MI MALLA CURRICULAR'), findsOneWidget);
    expect(find.text('SEMESTRE 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
