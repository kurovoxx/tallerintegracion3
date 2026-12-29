import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';
import 'package:taller_integracion_front/core/widgets/section_header.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/study/study_api.dart';
import 'package:taller_integracion_front/features/study/study_models.dart';
import 'package:taller_integracion_front/features/study/study_zone_screen.dart';

import 'support/roboto.dart';

/// Zona de estudio en 360×640, el celular más chico de la guía de UI, con el
/// texto normal y al 200 %.

const _phone = Size(360, 640);
const _longCourse = 'Cálculo Diferencial e Integral para Ingeniería';

class _ManySetsApi extends _FakeStudyApi {
  @override
  Future<List<StudySet>> listSets({
    String? subjectId,
    String query = '',
  }) async => [
    for (var i = 0; i < 12; i++)
      StudySet(
        id: 'set$i',
        name: 'Set de estudio $i',
        cardCount: 2,
        dueCount: 2,
      ),
  ];
}

class _FakeStudyApi extends StudyApi {
  _FakeStudyApi()
    : super(client: MockClient((_) async => http.Response('', 404)));

  static final _now = DateTime(2026, 12, 22);

  @override
  Future<List<StudyTimer>> listTimers() async => [
    for (final name in ['Pomodoro clásico', 'Estudio profundo para certamen'])
      StudyTimer(
        id: name,
        name: name,
        focusMinutes: 25,
        breakMinutes: 5,
        createdAt: _now,
        updatedAt: _now,
      ),
  ];

  @override
  Future<List<StudySession>> listSessions({int days = 7}) async => [];

  @override
  Future<List<StudySet>> listSets({
    String? subjectId,
    String query = '',
  }) async => [
    const StudySet(
      id: 'set',
      name: 'Conceptos de normalización y diseño relacional',
      cardCount: 2,
      dueCount: 2,
    ),
  ];

  @override
  Future<List<StudyCard>> getQueue(String setId, {int limit = 20}) async => [
    for (var i = 1; i <= 2; i++)
      StudyCard(
        id: 'card$i',
        setId: setId,
        frontContent: 'Forma normal $i',
        backContent: 'Atributos atómicos.',
      ),
  ];
}

AcademicApi _academic() => AcademicApi(
  baseUrl: 'http://acad',
  client: MockClient((request) async {
    final items = request.url.path == '/curricula'
        ? [
            {'id': 'm1', 'name': 'Malla', 'semester_count': 8},
          ]
        : [
            for (final name in [
              'Arquitectura de Computadores',
              'Bases de Datos',
              _longCourse,
              'Física I: Mecánica Clásica',
              'Inglés Técnico',
              'Programación Orientada a Objetos',
              'Sistemas Operativos',
              'Taller de Integración III',
              'Álgebra Lineal',
            ])
              {'id': name, 'name': name, 'code': 'X', 'credits': 5},
          ];
    return http.Response.bytes(
      utf8.encode(jsonEncode({'items': items})),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  }),
);

void main() {
  setUpAll(loadRoboto);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
  });
  tearDown(SessionManager.clear);

  Future<void> pumpZone(
    WidgetTester tester,
    double textScale, {
    Size size = _phone,
    StudyApi? api,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        // En la app el Scaffold lo pone MainShell.
        home: Scaffold(
          body: StudyZoneScreen(
            api: api ?? _FakeStudyApi(),
            academicApi: _academic(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openFlashcards(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(NeobrutalistButton, 'FLASHCARDS'));
    await tester.pumpAndSettle();
  }

  /// Baja arrastrando, como con el dedo, hasta que [finder] se pueda tocar.
  Future<void> dragTo(WidgetTester tester, Finder finder) async {
    final size = tester.view.physicalSize;
    for (var i = 0; i < 15 && finder.hitTestable().evaluate().isEmpty; i++) {
      await tester.dragFrom(
        Offset(size.width / 2, size.height * .55),
        const Offset(0, -120),
      );
      await tester.pumpAndSettle();
    }
    expect(finder.hitTestable(), findsOneWidget);
  }

  Future<void> tapVisible(WidgetTester tester, Finder finder) async {
    await dragTo(tester, finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  for (final scale in [1.0, 2.0]) {
    group('texto x$scale', () {
      testWidgets('la cabecera se va con la lista', (tester) async {
        await pumpZone(tester, scale);
        final title = find.text('ZONA DE ESTUDIO');
        expect(title, findsOneWidget);

        await tester.dragFrom(
          Offset(_phone.width / 2, _phone.height * .85),
          Offset(0, -_phone.height * .7),
        );
        await tester.pumpAndSettle();

        // Fija arriba dejaba menos de media pantalla para los temporizadores.
        expect(title.hitTestable(), findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets('repaso: las cuatro calificaciones quedan a la vista', (
        tester,
      ) async {
        await pumpZone(tester, scale);
        await openFlashcards(tester);
        await tapVisible(
          tester,
          find.widgetWithText(NeobrutalistButton, 'ESTUDIAR (2)'),
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('study-review-card')),
        );
        await tester.pumpAndSettle();

        final ratings = [
          for (final label in ['Otra vez', 'Difícil', 'Bien', 'Fácil'])
            tester.getRect(
              find.ancestor(
                of: find.text(label),
                matching: find.byType(InkWell),
              ),
            ),
        ];
        // De a dos y del mismo tamaño.
        expect(ratings[0].top, ratings[1].top);
        expect(ratings[2].top, ratings[3].top);
        expect({for (final r in ratings) r.width.round()}, hasLength(1));
        for (final rect in ratings) {
          expect(rect.height, greaterThanOrEqualTo(44));
          expect(rect.bottom, lessThan(_phone.height));
        }
        // Y sigue habiendo lugar para leer el reverso de la tarjeta.
        expect(find.text('Atributos atómicos.').hitTestable(), findsOneWidget);
        expect(find.text('Forma normal 1'), findsNothing);
        expect(tester.takeException(), isNull);
      });

      testWidgets('elegir curso llega al último y no achica los nombres', (
        tester,
      ) async {
        await pumpZone(tester, scale);
        await openFlashcards(tester);
        await tapVisible(
          tester,
          find.widgetWithText(NeobrutalistButton, 'TODOS LOS CURSOS'),
        );

        // Ni achicado ni cortado con «…».
        final long = find.text(_longCourse.toUpperCase());
        expect(
          find.ancestor(of: long, matching: find.byType(FittedBox)),
          findsNothing,
        );
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: long, matching: find.byType(RichText)),
        );
        expect(paragraph.didExceedMaxLines, isFalse);

        // Se arrastra desde la lista: antes tenía scroll propio y el último
        // curso quedaba tapado por el pie.
        await dragTo(tester, find.text('ÁLGEBRA LINEAL'));
        expect(tester.takeException(), isNull);
      });
    });
  }

  testWidgets('acostado: la tarjeta gira y la respuesta queda legible', (
    tester,
  ) async {
    await pumpZone(tester, 1, size: const Size(800, 360));
    // La cabecera no puede quedar fija: solo dejaba ver el título.
    await openFlashcards(tester);
    await tapVisible(
      tester,
      find.widgetWithText(NeobrutalistButton, 'ESTUDIAR (2)'),
    );
    await tester.tap(find.byKey(const ValueKey<String>('study-review-card')));
    await tester.pumpAndSettle();
    expect(find.text('Atributos atómicos.').hitTestable(), findsOneWidget);
    expect(find.text('Forma normal 1'), findsNothing);

    // Tocar la tarjeta la devuelve al anverso, y el botón la gira de nuevo.
    await tester.tap(find.byKey(const ValueKey<String>('study-review-card')));
    await tester.pumpAndSettle();
    expect(find.text('Forma normal 1').hitTestable(), findsOneWidget);
    expect(find.text('Atributos atómicos.'), findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('study-review-card')));
    await tester.pumpAndSettle();
    expect(find.text('Atributos atómicos.').hitTestable(), findsOneWidget);
    await dragTo(tester, find.text('Fácil'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('temporizador nuevo con teclado y texto x2: se llega a guardar', (
    tester,
  ) async {
    await pumpZone(tester, 2);
    await tapVisible(tester, find.widgetWithText(NeobrutalistButton, 'NUEVO'));
    final name = find.byType(TextField).first;
    await tester.enterText(name, 'Prueba');

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // El campo conserva lo escrito y el foco al cambiar de disposición.
    expect(find.text('Prueba'), findsOneWidget);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    final save = find.widgetWithText(NeobrutalistButton, 'GUARDAR');
    await tester.ensureVisible(save);
    await tester.pumpAndSettle();
    expect(save.hitTestable(), findsOneWidget);
    expect(tester.getRect(save).bottom, lessThanOrEqualTo(640 - 300));
  });

  testWidgets('en escritorio la cabecera hero se desplaza con la pestaña', (
    tester,
  ) async {
    await pumpZone(tester, 1, size: const Size(1600, 500), api: _ManySetsApi());
    expect(find.text('ZONA DE ESTUDIO'), findsOneWidget);

    await openFlashcards(tester);
    // El scroll ocupa todo el ancho (barra al borde derecho) y el contenido
    // se mantiene centrado en el ancho máximo de sección.
    final scroll = tester.getRect(find.byType(CustomScrollView));
    expect(scroll.left, 0);
    expect(scroll.right, 1600);
    final hero = tester.getRect(find.byType(SectionHeroHeader));
    expect(hero.width, lessThanOrEqualTo(1280));
    expect(hero.center.dx, closeTo(800, 1));

    await tester.drag(find.text('Set de estudio 0'), const Offset(0, -300));
    await tester.pumpAndSettle();

    // El hero se fue con el scroll en vez de quedar fijo arriba.
    expect(find.text('ZONA DE ESTUDIO'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
