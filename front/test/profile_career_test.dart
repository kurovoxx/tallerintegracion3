import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/profile_service.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/widgets/career_combobox.dart';
import 'package:taller_integracion_front/features/academic/profile_screen.dart';

void main() {
  testWidgets('CareerCombobox sugiere carreras, permite elegir y texto libre', (
    tester,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: CareerCombobox(
              controller: controller,
              inputKey: const ValueKey('career-test-input'),
              suggestionsKey: const ValueKey('career-test-suggestions'),
            ),
          ),
        ),
      ),
    );

    await tester.enterText(
      find.byKey(const ValueKey('career-test-input')),
      'civil inform',
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('career-test-suggestions')),
      findsOneWidget,
    );
    final suggestion = find.byKey(
      const ValueKey('career-suggestion-Ingeniería Civil Informática'),
    );
    expect(suggestion, findsOneWidget);

    await tester.tap(suggestion);
    await tester.pumpAndSettle();

    expect(controller.text, 'Ingeniería Civil Informática');
    // Al coincidir con una carrera completa, el panel se oculta.
    expect(find.byKey(const ValueKey('career-test-suggestions')), findsNothing);

    // Texto libre: una carrera fuera de la lista sigue siendo válida.
    await tester.enterText(
      find.byKey(const ValueKey('career-test-input')),
      'Carrera Inventada',
    );
    await tester.pumpAndSettle();
    expect(controller.text, 'Carrera Inventada');
    expect(find.byKey(const ValueKey('career-test-suggestions')), findsNothing);
  });

  testWidgets('ProfileScreen muestra, sugiere y guarda la carrera', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(() async {
      ProfileService.current.value = null;
      await SessionManager.clear();
    });

    final profile = <String, dynamic>{
      'display_name': 'Ana Pérez',
      'photo_url': null,
      'photo_thumb_url': null,
      'phone': null,
      'institution': 'UCT',
      'career': 'Ingeniería Civil Industrial',
      'description': 'Estudiante',
      'visibility': 'public',
    };
    Map<String, dynamic>? patchBody;

    final service = ProfileService(
      client: MockClient((request) async {
        if (request.url.path.endsWith('/google-drive/status')) {
          return http.Response(
            '{"connected":false}',
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'PATCH' &&
            request.url.path.endsWith('/profile/me')) {
          patchBody = jsonDecode(request.body) as Map<String, dynamic>;
          profile['career'] = patchBody!['career'];
          profile['description'] = patchBody!['description'];
          return http.Response(
            jsonEncode(profile),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          jsonEncode(profile),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(service.dispose);

    tester.view.physicalSize = const Size(1280, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(home: ProfileScreen(service: service)));
    await tester.pumpAndSettle();

    expect(find.text('CARRERA'), findsOneWidget);
    expect(find.text('Ingeniería Civil Industrial'), findsOneWidget);

    await tester.tap(find.text('EDITAR PERFIL'));
    await tester.pumpAndSettle();

    final careerInput = find.byKey(const ValueKey('profile-career-input'));
    expect(careerInput, findsOneWidget);
    final editable = find.descendant(
      of: careerInput,
      matching: find.byType(EditableText),
    );
    expect(
      tester.widget<EditableText>(editable).controller.text,
      'Ingeniería Civil Industrial',
    );

    await tester.enterText(careerInput, 'civil inform');
    await tester.pumpAndSettle();
    final suggestion = find.byKey(
      const ValueKey('career-suggestion-Ingeniería Civil Informática'),
    );
    expect(suggestion, findsOneWidget);

    await tester.ensureVisible(suggestion);
    await tester.tap(suggestion);
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(editable).controller.text,
      'Ingeniería Civil Informática',
    );

    final save = find.text('GUARDAR CAMBIOS');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();

    expect(patchBody, isNotNull);
    expect(patchBody!['career'], 'Ingeniería Civil Informática');
    expect(find.text('Ingeniería Civil Informática'), findsOneWidget);
  });
}
