import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/profile_service.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/core/widgets/main_shell.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/admin/admin_api.dart';
import 'package:taller_integracion_front/features/home/home_screen.dart';
import 'package:taller_integracion_front/features/notes/notes_api.dart';

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ProfileService.current.value = null;
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
  });

  tearDown(() async {
    ProfileService.current.value = null;
    await SessionManager.clear();
  });

  testWidgets('el shell abre en Inicio con la entrada en el menú', (
    tester,
  ) async {
    var overviewCalls = 0;
    var invitationCalls = 0;
    final social = SocialService(
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/notifications/me')) {
          return _json({'data': []});
        }
        if (path.endsWith('/group-invitations/pending')) {
          invitationCalls++;
          return _json({'data': []});
        }
        if (path.endsWith('/me/overview')) {
          overviewCalls++;
        }
        return _json({
          'user_id': 'u',
          'sidebar': {'groups': []},
          'groups': [],
          'stats': {'groups_count': 0, 'admin_groups_count': 0},
        });
      }),
    );
    final profiles = ProfileService(
      client: MockClient(
        (_) async => _json({'display_name': 'Ana', 'visibility': 'public'}),
      ),
    );
    final academic = AcademicApi(
      baseUrl: 'http://acad',
      client: MockClient((_) async => _json({'items': []})),
    );
    final notes = NotesApi(
      baseUrl: 'http://notes',
      client: MockClient((_) async => _json({'notes': []})),
    );
    final admin = AdminApi(
      baseUrl: 'http://admin',
      client: MockClient((_) async => _json({'platform_admin': false})),
    );
    addTearDown(social.dispose);
    addTearDown(profiles.dispose);
    addTearDown(academic.dispose);
    addTearDown(notes.dispose);
    addTearDown(admin.dispose);

    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: MainShell(
          service: social,
          profileService: profiles,
          academicApi: academic,
          notesApi: notes,
          adminApi: admin,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.text('INICIO'), findsOneWidget);
    expect(find.text('Inicio'), findsWidgets);
    expect(find.textContaining('Ana'), findsWidgets);
    // El scroll ocupa todo el ancho del canvas (barra pegada al borde
    // derecho) aunque el contenido se mantenga centrado con su ancho máximo.
    final home = tester.getRect(find.byType(HomeScreen));
    expect(home.width, greaterThan(1280));
    final scroll = tester.getRect(
      find
          .descendant(
            of: find.byType(HomeScreen),
            matching: find.byType(SingleChildScrollView),
          )
          .first,
    );
    expect(scroll.left, home.left);
    expect(scroll.right, home.right);
    // Shell e Inicio comparten overview e invitaciones en vuelo.
    expect(overviewCalls, 1);
    expect(invitationCalls, 1);
    expect(tester.takeException(), isNull);
  });
}
