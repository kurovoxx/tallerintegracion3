import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/auth_service.dart';
import 'package:taller_integracion_front/core/services/note_links.dart';
import 'package:taller_integracion_front/core/services/profile_service.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/core/widgets/main_shell.dart';
import 'package:taller_integracion_front/features/admin/admin_api.dart';
import 'package:taller_integracion_front/features/auth/login_screen.dart';
import 'package:taller_integracion_front/features/notes/note_content_view.dart';
import 'package:taller_integracion_front/features/notes/note_id_search_screen.dart';
import 'package:taller_integracion_front/features/notes/notes_api.dart';

import 'support/service_uri.dart';

const _noteId = '22222222-2222-4222-8222-222222222222';
const _userId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';

const _overview = {
  'user_id': _userId,
  'sidebar': {'groups': []},
  'groups': [],
  'stats': {'groups_count': 0, 'admin_groups_count': 0},
};

const _profile = {
  'display_name': 'Lector',
  'visibility': 'public',
  'institution': 'UCT',
};

http.Response _json(Object body, int status) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

Map<String, dynamic> _privateNote({bool isOwn = false}) => {
  'id': _noteId,
  'user_id': _userId,
  'title': 'Apunte compartido por Link',
  'content': '# Cinemática\n\nContenido visible para lectores.',
  'visibility': 'private',
  'likes_count': 2,
  'saves_count': 1,
  'is_liked': false,
  'is_saved': false,
  'is_own': isOwn,
};

Future<void> _pumpShell(
  WidgetTester tester, {
  required String initialNoteId,
  required NotesApi notesApi,
}) async {
  tester.view.physicalSize = const Size(1280, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final social = SocialService(
    client: MockClient((request) async {
      if (request.url.path.endsWith('/notifications/me')) {
        return _json({'data': []}, 200);
      }
      return _json(_overview, 200);
    }),
  );
  addTearDown(social.dispose);
  final profiles = ProfileService(
    client: MockClient((_) async => _json(_profile, 200)),
  );
  addTearDown(profiles.dispose);
  final admin = AdminApi(
    client: MockClient((_) async => _json({'platform_admin': false}, 200)),
    baseUrl: '',
  );

  await tester.pumpWidget(
    MaterialApp(
      home: MainShell(
        initialIndex: 7,
        initialNoteId: initialNoteId,
        service: social,
        profileService: profiles,
        adminApi: admin,
        notesApi: notesApi,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ProfileService.current.value = null;
  });

  tearDown(() async {
    ProfileService.current.value = null;
    await SessionManager.clear();
  });

  testWidgets(
    'deep link Link abre el visor autenticado en solo lectura',
    (tester) async {
      await SessionManager.saveSession('jwt-test', {'id': _userId});
      final requests = <http.Request>[];
      final notesApi = NotesApi(
        baseUrl: 'http://notes',
        client: MockClient((req) async {
          requests.add(req);
          expect(req.method, 'GET');
          expect(req.url.servicePath, '/notes/$_noteId');
          expect(req.headers['Authorization'], 'Bearer jwt-test');
          return _json(_privateNote(), 200);
        }),
      );
      addTearDown(notesApi.dispose);

      final deepLinkedId = extractDeepLinkedNoteId(
        Uri.parse('https://ti3-brojas.dev.censei.cl/notes/$_noteId'),
      );
      expect(deepLinkedId, _noteId);

      await _pumpShell(
        tester,
        initialNoteId: deepLinkedId!,
        notesApi: notesApi,
      );

      expect(find.byType(NoteIdSearchScreen), findsOneWidget);
      expect(requests, hasLength(1));

      final field = tester.widget<TextField>(
        find.byKey(const Key('note-id-search-field')),
      );
      expect(field.controller?.text, _noteId);

      expect(find.byKey(const Key('note-search-result')), findsOneWidget);
      expect(find.text('Apunte compartido por Link'), findsOneWidget);
      expect(find.text('PRIVADO / COMPARTIDO'), findsOneWidget);
      final content = tester.widget<NoteContentView>(
        find.byKey(const Key('note-search-content')),
      );
      expect(content.note.content, contains('Cinemática'));
      expect(content.note.isOwn, isFalse);

      // No autor: puede copiar a sus apuntes y guardar, pero no editar ni
      // eliminar (el visor no expone acciones de escritura del autor).
      expect(find.byKey(const Key('note-search-copy')), findsOneWidget);
      expect(find.byKey(const Key('save-$_noteId')), findsOneWidget);
      expect(find.text('TÚ'), findsNothing);
      expect(find.byIcon(Icons.edit_rounded), findsNothing);
      expect(find.byIcon(Icons.delete_rounded), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'deep link Restricted ajeno responde 404 y no filtra contenido',
    (tester) async {
      await SessionManager.saveSession('jwt-test', {'id': _userId});
      final requests = <http.Request>[];
      final notesApi = NotesApi(
        baseUrl: 'http://notes',
        client: MockClient((req) async {
          requests.add(req);
          expect(req.headers['Authorization'], startsWith('Bearer '));
          return _json({
            'error': {'code': 'not_found', 'message': 'nota no encontrada'},
          }, 404);
        }),
      );
      addTearDown(notesApi.dispose);

      await _pumpShell(
        tester,
        initialNoteId: _noteId,
        notesApi: notesApi,
      );

      expect(requests, hasLength(1));
      expect(find.text('SIN RESULTADOS'), findsOneWidget);
      expect(find.textContaining('no tienes permiso'), findsOneWidget);
      expect(find.byKey(const Key('note-search-result')), findsNothing);
      expect(find.text('Apunte compartido por Link'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('login conserva el destino del deep link tras autenticarse', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final auth = AuthService(
      client: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.servicePath, '/auth/login');
        return _json({
          'access_token': 'jwt-login',
          'user': {'id': _userId},
        }, 200);
      }),
    );
    addTearDown(auth.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: LoginScreen(authService: auth, initialNoteId: _noteId),
      ),
    );
    await tester.pumpAndSettle();

    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'lector@alu.uct.cl');
    await tester.enterText(fields.at(1), 'Pass1234');
    await tester.tap(find.text('INGRESAR A LA PAGINA'));
    await tester.pumpAndSettle();

    // El visor queda encima del shell (ruta activa), por eso el shell está
    // offstage pero conserva el destino recibido.
    expect(find.byType(NoteIdSearchScreen), findsOneWidget);
    final shell = tester.widget<MainShell>(
      find.byType(MainShell, skipOffstage: false),
    );
    expect(shell.initialNoteId, _noteId);
    final field = tester.widget<TextField>(
      find.byKey(const Key('note-id-search-field')),
    );
    expect(field.controller?.text, _noteId);
  });
}
