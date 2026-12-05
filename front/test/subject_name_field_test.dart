import 'support/service_uri.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/academic/subject_name_field.dart';
import 'package:taller_integracion_front/features/academic/subject_name_suggestions.dart';

// 5_2_3: autocompletado del nombre del ramo (recomendado, similares e IA
// solo como último recurso).
void main() {
  group('SubjectNameSuggestions.fromJson', () {
    test('parsea recomendado, similares y flags de IA', () {
      final s = SubjectNameSuggestions.fromJson({
        'recommended': {
          'name': 'Cálculo II',
          'score': 0.95,
          'source': 'catalog',
        },
        'similar': [
          {'name': 'Cálculo III', 'score': 0.5, 'source': 'frequent'},
          {'name': ''},
          'basura',
        ],
        'ai_available': false,
        'ai_used': false,
      });
      expect(s.recommended?.name, 'Cálculo II');
      expect(s.similar.map((o) => o.name), ['Cálculo III']);
      expect(s.similar.single.source, 'frequent');
      expect(s.aiAvailable, isFalse);
    });

    test('recomendado null y similares ausentes', () {
      final s = SubjectNameSuggestions.fromJson({'recommended': null});
      expect(s.recommended, isNull);
      expect(s.similar, isEmpty);
    });
  });

  group('widget', () {
    late TextEditingController controller;
    late List<String> calls;

    setUp(() {
      controller = TextEditingController();
      calls = [];
    });

    Future<void> pump(WidgetTester tester, SubjectNameSuggester suggest) {
      return tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: SubjectNameField(
                controller: controller,
                suggest: suggest,
                debounce: const Duration(milliseconds: 300),
              ),
            ),
          ),
        ),
      );
    }

    final field = find.byKey(const ValueKey('subject-name-field'));

    Future<SubjectNameSuggestions> catalog(String q, {bool ai = false}) async {
      calls.add('$q|ai=$ai');
      if (q.toLowerCase().startsWith('calc')) {
        return const SubjectNameSuggestions(
          recommended: SubjectNameOption(
            name: 'Cálculo II',
            score: 0.95,
            source: 'catalog',
          ),
          similar: [
            SubjectNameOption(
              name: 'Cálculo III',
              score: 0.5,
              source: 'catalog',
            ),
          ],
        );
      }
      if (ai) {
        return const SubjectNameSuggestions(
          recommended: SubjectNameOption(
            name: 'Termodinámica Aplicada',
            score: 0,
            source: 'ai',
          ),
          aiUsed: true,
        );
      }
      return const SubjectNameSuggestions(aiAvailable: true);
    }

    testWidgets('debounce: una sola consulta tras dejar de escribir', (
      tester,
    ) async {
      await pump(tester, catalog);
      await tester.enterText(field, 'ca');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.enterText(field, 'calc');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.enterText(field, 'calc 2');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(calls, ['calc 2|ai=false']);
    });

    testWidgets('aplicar el recomendado o un similar reemplaza el texto', (
      tester,
    ) async {
      await pump(tester, catalog);
      await tester.enterText(field, 'calc 2');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(find.text('Cálculo II'), findsOneWidget);
      expect(find.text('Cálculo III'), findsOneWidget);
      expect(find.byKey(const ValueKey('subject-name-ai')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('subject-name-similar-0')));
      await tester.pump();
      expect(controller.text, 'Cálculo III');
      expect(
        find.byKey(const ValueKey('subject-name-similar-0')),
        findsNothing,
      );

      await tester.enterText(field, 'calc 2');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('subject-name-recommended')));
      await tester.pump();
      expect(controller.text, 'Cálculo II');
    });

    testWidgets('IA solo se ofrece sin coincidencia local y bajo demanda', (
      tester,
    ) async {
      await pump(tester, catalog);
      await tester.enterText(field, 'termo aplicada');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(calls, ['termo aplicada|ai=false'], reason: 'nunca automática');

      await tester.tap(find.byKey(const ValueKey('subject-name-ai')));
      await tester.pump();
      await tester.pump();
      expect(calls.last, 'termo aplicada|ai=true');
      expect(find.text('Sugerencia IA:'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('subject-name-recommended')));
      await tester.pump();
      expect(controller.text, 'Termodinámica Aplicada');
    });

    testWidgets('errores del backend se ignoran y el campo sigue usable', (
      tester,
    ) async {
      await pump(tester, (q, {ai = false}) async => throw Exception('down'));
      await tester.enterText(field, 'Mi ramo raro');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(controller.text, 'Mi ramo raro');
      expect(
        find.byKey(const ValueKey('subject-name-recommended')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('nombre exacto se marca como reconocido', (tester) async {
      await pump(
        tester,
        (q, {ai = false}) async => const SubjectNameSuggestions(
          recommended: SubjectNameOption(
            name: 'Bases de Datos',
            score: 1,
            source: 'catalog',
          ),
        ),
      );
      await tester.enterText(field, 'Bases de Datos');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('subject-name-recognized')),
        findsOneWidget,
      );
    });
  });

  test('AcademicApi.suggestSubjectNames arma la query y parsea', () async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    final seen = <Uri>[];
    final api = AcademicApi(
      client: MockClient((r) async {
        seen.add(r.url);
        expect(r.url.servicePath, '/subject-names/suggest');
        expect(r.headers['Authorization'], 'Bearer jwt-test');
        return http.Response(
          jsonEncode({
            'recommended': {
              'name': 'Álgebra Lineal',
              'score': 0.9,
              'source': 'catalog',
            },
            'similar': [],
            'ai_available': false,
            'ai_used': false,
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
      baseUrl: 'http://acad',
    );
    addTearDown(api.dispose);
    final out = await api.suggestSubjectNames('algebra lin');
    await api.suggestSubjectNames('xyz', ai: true);
    expect(out.recommended?.name, 'Álgebra Lineal');
    expect(seen[0].queryParameters, {'q': 'algebra lin'});
    expect(seen[1].queryParameters, {'q': 'xyz', 'ai': 'true'});
  });
}
