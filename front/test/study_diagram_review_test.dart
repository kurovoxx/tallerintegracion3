import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/study/study_api.dart';
import 'package:taller_integracion_front/features/study/study_models.dart';
import 'package:taller_integracion_front/features/study/study_zone_screen.dart';

import 'support/roboto.dart';

final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

class _FakeStudyApi extends StudyApi {
  _FakeStudyApi({this.emptyQueue = false})
    : super(client: MockClient((_) async => http.Response('', 404)));

  final bool emptyQueue;
  final List<String> ratings = <String>[];

  static const List<StudyCard> cards = [
    StudyCard(
      id: 'diagram-1',
      setId: 'set-1',
      frontContent: '',
      backContent: '',
      frontImageFileId: 'drive-1',
      cardType: StudyCardTypes.diagram,
      hotspots: [
        DiagramHotspot(
          id: 'z1',
          x: 0.3,
          y: 0.4,
          dx: 0.2,
          dy: 0.1,
          text: '**Mitocondria**',
        ),
        DiagramHotspot(
          id: 'z2',
          x: 0.7,
          y: 0.6,
          dx: 0.05,
          dy: 0.15,
          text: 'Núcleo',
        ),
      ],
    ),
    StudyCard(
      id: 'standard-1',
      setId: 'set-1',
      frontContent: 'Pregunta normal',
      backContent: 'Respuesta normal',
    ),
  ];

  @override
  Future<List<StudyTimer>> listTimers() async => const [];

  @override
  Future<List<StudySession>> listSessions({int days = 7}) async => const [];

  @override
  Future<List<StudySet>> listSets({
    String? subjectId,
    String query = '',
  }) async => const [
    StudySet(id: 'set-1', name: 'Biología', cardCount: 2, dueCount: 2),
  ];

  @override
  Future<List<StudyCard>> getQueue(String setId, {int limit = 20}) async =>
      emptyQueue ? const [] : cards;

  @override
  Future<StudySet> getSet(String id) async => const StudySet(
    id: 'set-1',
    name: 'Biología',
    cardCount: 2,
    dueCount: 2,
    cards: cards,
  );

  @override
  Future<StudyCard> reviewCard(String cardId, String rating) async {
    ratings.add('$cardId:$rating');
    return StudyCard(
      id: cardId,
      setId: 'set-1',
      frontContent: '',
      backContent: '',
    );
  }

  @override
  Future<Uint8List> fetchCardImage(String cardId, String side) async =>
      _tinyPng;
}

AcademicApi _academic() => AcademicApi(
  baseUrl: 'http://acad',
  client: MockClient((request) async {
    final items = request.url.path == '/curricula'
        ? [
            {'id': 'm1', 'name': 'Malla', 'semester_count': 8},
          ]
        : [
            {'id': 's1', 'name': 'Biología', 'code': 'X', 'credits': 5},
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

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'repaso diagrama x$scale: pines visibles y respuestas ocultas',
      (tester) async {
        final api = _FakeStudyApi();
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(360, 640);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StudyZoneScreen(api: api, academicApi: _academic()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(NeobrutalistButton, 'FLASHCARDS'));
        await tester.pumpAndSettle();
        final study = find.widgetWithText(NeobrutalistButton, 'ESTUDIAR (2)');
        for (var i = 0; i < 15 && study.hitTestable().evaluate().isEmpty; i++) {
          await tester.dragFrom(const Offset(180, 352), const Offset(0, -120));
          await tester.pumpAndSettle();
        }
        await tester.tap(study);
        await tester.pumpAndSettle();

        // Ambos pines, las líneas y las cajas están visibles; el texto de
        // las respuestas permanece oculto hasta tocar cada caja.
        expect(
          find.byKey(const ValueKey<String>('diagram-review-pin-0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('diagram-review-pin-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('diagram-review-block-0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('diagram-review-block-1')),
          findsOneWidget,
        );
        expect(find.text('BIOLOGÍA'), findsOneWidget);
        expect(find.textContaining('Mitocondria'), findsNothing);
        expect(find.text('Núcleo'), findsNothing);
        expect(
          find.text('Toca la caja con el número para revelar'),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('diagram-review-legend')),
          findsNothing,
        );
        // Los pines son puntos sin número; el número va dentro del bloque
        // oculto correspondiente.
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('diagram-review-pin-0')),
            matching: find.text('1'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('diagram-review-block-0')),
            matching: find.text('1'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('diagram-review-block-1')),
            matching: find.text('2'),
          ),
          findsOneWidget,
        );

        // Al tocar la caja se revela solo su texto conectado y aparece en la
        // leyenda inferior izquierda; el pin es decorativo.
        await tester.tap(
          find.byKey(const ValueKey<String>('diagram-review-block-0')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Mitocondria'), findsNWidgets(2));
        expect(find.text('Núcleo'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('diagram-review-legend')),
          findsOneWidget,
        );
        expect(find.textContaining('1) Mitocondria'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('diagram-review-block-0')),
            matching: find.text('1'),
          ),
          findsNothing,
        );
        expect(tester.takeException(), isNull);

        // Al tocar la segunda caja la leyenda suma su entrada en orden.
        await tester.tap(
          find.byKey(const ValueKey<String>('diagram-review-block-1')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('1) Mitocondria'), findsOneWidget);
        expect(find.textContaining('2) Núcleo'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Al revelar ya se pueden calificar.
        await tester.tap(find.text('Fácil'));
        await tester.pumpAndSettle();
        expect(api.ratings, ['diagram-1:easy']);

        // La siguiente tarjeta del set es normal y mantiene el giro clásico.
        expect(
          find.byKey(const ValueKey<String>('study-review-card')),
          findsOneWidget,
        );
        expect(find.text('Pregunta normal'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey<String>('study-review-card')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Respuesta normal').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('acostado: el diagrama cabe y se revela sin desbordar', (
    tester,
  ) async {
    final api = _FakeStudyApi();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 360);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StudyZoneScreen(api: api, academicApi: _academic()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(NeobrutalistButton, 'FLASHCARDS'));
    await tester.pumpAndSettle();
    final study = find.widgetWithText(NeobrutalistButton, 'ESTUDIAR (2)');
    for (var i = 0; i < 15 && study.hitTestable().evaluate().isEmpty; i++) {
      await tester.dragFrom(const Offset(400, 200), const Offset(0, -80));
      await tester.pumpAndSettle();
    }
    await tester.tap(study);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('diagram-review-block-0')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('diagram-review-block-0')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('permite estudiar de nuevo una tarjeta ya estudiada', (
    tester,
  ) async {
    final api = _FakeStudyApi();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StudyZoneScreen(api: api, academicApi: _academic()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(NeobrutalistButton, 'FLASHCARDS'));
    await tester.pumpAndSettle();
    final study = find.widgetWithText(NeobrutalistButton, 'ESTUDIAR (2)');
    for (var i = 0; i < 15 && study.hitTestable().evaluate().isEmpty; i++) {
      await tester.dragFrom(const Offset(180, 352), const Offset(0, -120));
      await tester.pumpAndSettle();
    }
    await tester.tap(study);
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey<String>('diagram-review-block-0')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fácil'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('study-review-card')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fácil'));
    await tester.pumpAndSettle();

    expect(find.text('¡Sesión de repaso completada!'), findsOneWidget);
    final again = find.widgetWithText(NeobrutalistButton, 'ESTUDIAR DE NUEVO');
    await tester.ensureVisible(again);
    await tester.pumpAndSettle();
    await tester.tap(again);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('diagram-review-block-0')),
      findsOneWidget,
    );
    expect(api.ratings, ['diagram-1:easy', 'standard-1:easy']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('con la cola vacía permite repasar todas las tarjetas', (
    tester,
  ) async {
    final api = _FakeStudyApi(emptyQueue: true);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StudyZoneScreen(api: api, academicApi: _academic()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(NeobrutalistButton, 'FLASHCARDS'));
    await tester.pumpAndSettle();
    final study = find.widgetWithText(NeobrutalistButton, 'ESTUDIAR (2)');
    for (var i = 0; i < 15 && study.hitTestable().evaluate().isEmpty; i++) {
      await tester.dragFrom(const Offset(180, 352), const Offset(0, -120));
      await tester.pumpAndSettle();
    }
    await tester.tap(study);
    await tester.pumpAndSettle();

    expect(find.text('Todo repasado'), findsOneWidget);
    final all = find.widgetWithText(NeobrutalistButton, 'REPASAR TODAS');
    await tester.ensureVisible(all);
    await tester.pumpAndSettle();
    await tester.tap(all);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('diagram-review-block-0')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
