import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/features/study/study_api.dart';
import 'package:taller_integracion_front/features/study/study_models.dart';

void main() {
  test('StudyCard.parsea tarjeta normal y diagrama con hotspots', () {
    final standard = StudyCard.fromJson(<String, dynamic>{
      'id': 'c1',
      'set_id': 's1',
      'front_content': 'Pregunta',
      'back_content': 'Respuesta',
    });
    expect(standard.cardType, StudyCardTypes.standard);
    expect(standard.isDiagram, isFalse);
    expect(standard.hotspots, isEmpty);

    final diagram = StudyCard.fromJson(<String, dynamic>{
      'id': 'c2',
      'set_id': 's1',
      'front_content': '',
      'back_content': '',
      'front_image_file_id': 'drive-1',
      'card_type': 'diagram',
      'hotspots': [
        {
          'id': 'z1',
          'x': 0.25,
          'y': 0.75,
          'dx': 0.1,
          'dy': -0.2,
          'text': '**Núcleo**',
        },
      ],
    });
    expect(diagram.cardType, StudyCardTypes.diagram);
    expect(diagram.isDiagram, isTrue);
    expect(diagram.hasFrontImage, isTrue);
    expect(diagram.hotspots, hasLength(1));
    final hotspot = diagram.hotspots.single;
    expect(hotspot.id, 'z1');
    expect(hotspot.x, 0.25);
    expect(hotspot.y, 0.75);
    expect(hotspot.dx, 0.1);
    expect(hotspot.dy, -0.2);
    expect(hotspot.text, '**Núcleo**');
  });

  test('DiagramHotspot serializa y StudyCardInput envía tipo y zonas', () {
    const hotspot = DiagramHotspot(
      id: 'z1',
      x: 0.4,
      y: 0.3,
      dx: 0.15,
      dy: -0.05,
      text: 'Mitocondria',
    );
    expect(
      DiagramHotspot.fromJson(hotspot.toJson()).toJson(),
      hotspot.toJson(),
    );

    final diagramInput = StudyCardInput(
      id: 'c1',
      frontContent: '',
      backContent: '',
      frontImageFileId: 'drive-1',
      cardType: StudyCardTypes.diagram,
      hotspots: const [hotspot],
    );
    final diagramJson = diagramInput.toJson();
    expect(diagramJson['card_type'], 'diagram');
    expect(diagramJson['hotspots'], [hotspot.toJson()]);

    const standardInput = StudyCardInput(
      frontContent: 'Pregunta',
      backContent: 'Respuesta',
    );
    final standardJson = standardInput.toJson();
    expect(standardJson['card_type'], 'standard');
    expect(standardJson['hotspots'], isEmpty);
  });

  test('StudyApi.saveSet envía y parsea tarjetas diagrama mezcladas', () async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);

    Map<String, dynamic>? sent;
    final api = StudyApi(
      baseUrl: 'http://notes',
      client: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.path, endsWith('/study/sets'));
        sent = Map<String, dynamic>.from(
          jsonDecode(request.body) as Map<String, dynamic>,
        );
        return http.Response(
          jsonEncode(<String, dynamic>{
            'id': 'set-1',
            'name': 'Biología',
            'card_count': 2,
            'due_count': 2,
            'cards': [
              {
                'id': 'c1',
                'set_id': 'set-1',
                'front_content': 'Pregunta',
                'back_content': 'Respuesta',
                'card_type': 'standard',
                'hotspots': [],
              },
              {
                'id': 'c2',
                'set_id': 'set-1',
                'front_content': '',
                'back_content': '',
                'front_image_file_id': 'drive-1',
                'card_type': 'diagram',
                'hotspots': [
                  {
                    'id': 'z1',
                    'x': 0.2,
                    'y': 0.3,
                    'dx': 0.1,
                    'dy': 0,
                    'text': 'Célula',
                  },
                ],
              },
            ],
          }),
          201,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(api.dispose);

    final saved = await api.saveSet(
      name: 'Biología',
      cards: const [
        StudyCardInput(frontContent: 'Pregunta', backContent: 'Respuesta'),
        StudyCardInput(
          frontContent: '',
          backContent: '',
          frontImageFileId: 'drive-1',
          cardType: StudyCardTypes.diagram,
          hotspots: [
            DiagramHotspot(id: 'z1', x: 0.2, y: 0.3, dx: 0.1, text: 'Célula'),
          ],
        ),
      ],
    );

    final cards = (sent?['cards'] as List).cast<Map<String, dynamic>>();
    expect(cards[0]['card_type'], 'standard');
    expect(cards[1]['card_type'], 'diagram');
    expect(cards[1]['front_image_file_id'], 'drive-1');
    expect((cards[1]['hotspots'] as List).single, {
      'id': 'z1',
      'x': 0.2,
      'y': 0.3,
      'dx': 0.1,
      'dy': 0.0,
      'text': 'Célula',
    });

    expect(saved.cards, hasLength(2));
    expect(saved.cards[0].isDiagram, isFalse);
    expect(saved.cards[1].isDiagram, isTrue);
    expect(saved.cards[1].hotspots.single.text, 'Célula');
  });
}
