import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/notes/note_file_picker.dart';
import 'package:taller_integracion_front/features/study/study_api.dart';
import 'package:taller_integracion_front/features/study/study_models.dart';
import 'package:taller_integracion_front/features/study/study_zone_screen.dart';

import 'support/roboto.dart';

final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

class _FakeStudyApi extends StudyApi {
  _FakeStudyApi()
    : super(client: MockClient((_) async => http.Response('', 404)));

  List<StudyCardInput>? savedCards;
  String? savedName;

  @override
  Future<List<StudyTimer>> listTimers() async => const [];

  @override
  Future<List<StudySession>> listSessions({int days = 7}) async => const [];

  @override
  Future<List<StudySet>> listSets({
    String? subjectId,
    String query = '',
  }) async => const [
    StudySet(id: 'set-1', name: 'Anatomía', cardCount: 1, dueCount: 1),
  ];

  @override
  Future<StudyUploadedImage> uploadImage(PickedNoteFile file) async =>
      const StudyUploadedImage(
        externalFileId: 'drive-image-1',
        fileUrl: 'https://drive.example/image-1',
        fileName: 'mapa.png',
      );

  @override
  Future<StudySet> saveSet({
    String? id,
    required String name,
    String? subjectId,
    required List<StudyCardInput> cards,
  }) async {
    savedName = name;
    savedCards = cards;
    return StudySet(
      id: id ?? 'set-new',
      name: name,
      cardCount: cards.length,
      dueCount: cards.length,
      cards: [
        for (var i = 0; i < cards.length; i++)
          StudyCard(
            id: 'card-$i',
            setId: id ?? 'set-new',
            frontContent: cards[i].frontContent,
            backContent: cards[i].backContent,
            frontImageFileId: cards[i].frontImageFileId,
            cardType: cards[i].cardType,
            hotspots: cards[i].hotspots,
          ),
      ],
    );
  }
}

AcademicApi _academic() => AcademicApi(
  baseUrl: 'http://acad',
  client: MockClient((request) async {
    final items = request.url.path == '/curricula'
        ? [
            {'id': 'm1', 'name': 'Malla', 'semester_count': 8},
          ]
        : [
            {'id': 's1', 'name': 'Anatomía', 'code': 'X', 'credits': 5},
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
  tearDown(() async {
    NoteFilePicker.pickOverride = null;
    await SessionManager.clear();
  });

  testWidgets('crea una tarjeta diagrama con zona movible y respuesta', (
    tester,
  ) async {
    final api = _FakeStudyApi();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 900);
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
    await tester.tap(find.widgetWithText(NeobrutalistButton, 'NUEVO SET'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, 'Ej. Anatomía · Sistema óseo'),
      'Diagramas de biología',
    );
    await tester.tap(
      find.widgetWithText(NeobrutalistButton, 'AGREGAR TARJETA'),
    );
    await tester.pumpAndSettle();

    // Elegir tipo diagrama.
    expect(find.byKey(const ValueKey<String>('card-type-standard')), findsOne);
    expect(find.byKey(const ValueKey<String>('card-type-diagram')), findsOne);
    await tester.tap(find.byKey(const ValueKey<String>('card-type-diagram')));
    await tester.pumpAndSettle();
    expect(
      find.text('Agrega la imagen base del diagrama para empezar.'),
      findsOne,
    );

    // Subir imagen.
    NoteFilePicker.pickOverride = (_) async =>
        XFile.fromData(_tinyPng, path: 'mapa.png');
    await tester.tap(find.widgetWithText(NeobrutalistButton, 'AGREGAR IMAGEN'));
    await tester.pumpAndSettle();

    final canvas = find.byKey(const ValueKey<String>('diagram-editor-canvas'));
    expect(canvas, findsOneWidget);

    // Tocar la imagen crea una zona en ese punto y abre su respuesta.
    await tester.tapAt(tester.getCenter(canvas));
    await tester.pumpAndSettle();
    final block = find.byKey(const ValueKey<String>('diagram-editor-block-0'));
    expect(block, findsOneWidget);
    expect(find.byKey(const ValueKey<String>('diagram-zone-text')), findsOne);

    await tester.enterText(
      find.byKey(const ValueKey<String>('diagram-zone-text')),
      'Mitocondria',
    );
    await tester.pumpAndSettle();

    // Mover el bloque conectado.
    expect(find.text('DIAGRAMAS DE BIOLOGÍA'), findsOneWidget);
    final before = tester.getCenter(block);
    await tester.drag(block, const Offset(80, -90));
    await tester.pumpAndSettle();
    final after = tester.getCenter(block);
    expect(after.dx, greaterThan(before.dx));
    expect(after.dy, lessThan(before.dy));
    expect(after.dx - before.dx, greaterThan(30));
    expect(before.dy - after.dy, greaterThan(20));

    await tester.tap(
      find.widgetWithText(NeobrutalistButton, 'GUARDAR TARJETA'),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Diagrama: 1 zona(s)'), findsOneWidget);

    await tester.tap(find.widgetWithText(NeobrutalistButton, 'GUARDAR SET'));
    await tester.pumpAndSettle();

    expect(api.savedName, 'Diagramas de biología');
    final cards = api.savedCards!;
    expect(cards, hasLength(1));
    final card = cards.single;
    expect(card.cardType, StudyCardTypes.diagram);
    expect(card.frontImageFileId, 'drive-image-1');
    expect(card.hotspots, hasLength(1));
    final hotspot = card.hotspots.single;
    expect(hotspot.text, 'Mitocondria');
    expect(hotspot.x, closeTo(0.5, 0.05));
    expect(hotspot.y, closeTo(0.5, 0.05));
    expect(hotspot.dx.abs(), greaterThan(0.02));
    expect(hotspot.dy.abs(), greaterThan(0.02));
  });

  testWidgets('no guarda una tarjeta diagrama sin zonas', (tester) async {
    final api = _FakeStudyApi();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 900);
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
    await tester.tap(find.widgetWithText(NeobrutalistButton, 'NUEVO SET'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(NeobrutalistButton, 'AGREGAR TARJETA'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('card-type-diagram')));
    await tester.pumpAndSettle();

    NoteFilePicker.pickOverride = (_) async =>
        XFile.fromData(_tinyPng, path: 'mapa.png');
    await tester.tap(find.widgetWithText(NeobrutalistButton, 'AGREGAR IMAGEN'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(NeobrutalistButton, 'GUARDAR TARJETA'),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('Toca la imagen para agregar al menos una zona.'),
      findsOne,
    );
    expect(api.savedCards, isNull);
  });
}
