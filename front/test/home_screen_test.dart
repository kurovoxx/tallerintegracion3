import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/models/profile_models.dart';
import 'package:taller_integracion_front/core/services/profile_service.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/home/home_screen.dart';
import 'package:taller_integracion_front/features/notes/notes_api.dart';

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Map<String, dynamic> _subject({
  String id = 's1',
  String name = 'Cálculo II',
  String status = 'in_progress',
  int semester = 3,
}) => {
  'id': id,
  'curriculum_id': 'c1',
  'name': name,
  'code': 'MAT200',
  'professor': 'Ada Lovelace',
  'semester': semester,
  'status': status,
  'content_done': 4,
  'content_total': 10,
  'grades_count': 2,
};

Map<String, dynamic> _group({
  String id = 'g1',
  String name = 'Equipo Alpha',
  String role = 'admin',
  int members = 4,
}) => {
  'group_id': id,
  'name': name,
  'role': role,
  'member_count': members,
  'joined_at': '2026-11-01T10:00:00Z',
};

Map<String, dynamic> _invitation({String id = 'i1', String group = 'Beta'}) => {
  'id': id,
  'group_id': 'g2',
  'group_name': group,
  'invited_by_user_id': 'u2',
  'invited_by_name': 'Beto',
  'status': 'pending',
  'created_at': '2026-12-10T10:00:00Z',
};

Map<String, dynamic> _note({
  String id = 'n1',
  String title = 'Apunte de prueba',
  String visibility = 'private',
}) => {
  'id': id,
  'title': title,
  'content': 'contenido',
  'visibility': visibility,
  'subject_id': null,
  'updated_at': DateTime.now()
      .subtract(const Duration(minutes: 5))
      .toIso8601String(),
};

Map<String, dynamic> _event({
  String id = 'e1',
  String title = 'Entrega TP',
  String type = 'delivery',
}) => {
  'id': id,
  'title': title,
  'type': type,
  'event_date': DateTime.now()
      .add(const Duration(days: 3))
      .toIso8601String()
      .substring(0, 10),
  'description': null,
};

SocialService _social({
  List<Map<String, dynamic>> groups = const [],
  List<Map<String, dynamic>> invitations = const [],
}) {
  return SocialService(
    client: MockClient((request) async {
      final path = request.url.path;
      if (path.endsWith('/group-invitations/pending')) {
        return _json({'data': invitations});
      }
      if (path.endsWith('/me/overview')) {
        return _json({
          'user_id': 'u',
          'sidebar': {'groups': groups},
          'groups': groups,
          'stats': {
            'groups_count': groups.length,
            'admin_groups_count': groups
                .where((g) => g['role'] == 'admin')
                .length,
          },
        });
      }
      return _json({'data': []});
    }),
  );
}

AcademicApi _academic({
  List<Map<String, dynamic>> curricula = const [
    {'id': 'c1', 'name': 'Malla 2026', 'semester_count': 8},
  ],
  List<Map<String, dynamic>> subjects = const [],
  List<Map<String, dynamic>> events = const [],
  bool failFirstCurricula = false,
}) {
  var curriculaCalls = 0;
  return AcademicApi(
    baseUrl: 'http://acad',
    client: MockClient((request) async {
      final path = request.url.path;
      if (path.endsWith('/curricula')) {
        curriculaCalls++;
        if (failFirstCurricula && curriculaCalls == 1) {
          return http.Response('{"error":{"message":"boom"}}', 500);
        }
        return _json({'items': curricula});
      }
      if (path.endsWith('/calendar-events')) {
        return _json({'items': events});
      }
      if (path.contains('/subjects')) {
        return _json({'items': subjects});
      }
      return _json({'items': []});
    }),
  );
}

NotesApi _notes({List<Map<String, dynamic>> notes = const []}) {
  return NotesApi(
    baseUrl: 'http://notes',
    client: MockClient((request) async {
      if (request.url.path.endsWith('/notes/me')) {
        return _json({'notes': notes});
      }
      return _json({'notes': []});
    }),
  );
}

Future<void> _pump(
  WidgetTester tester, {
  required SocialService social,
  required AcademicApi academic,
  required NotesApi notes,
  VoidCallback? onOpenCourses,
  VoidCallback? onOpenGroups,
  VoidCallback? onOpenNotes,
  VoidCallback? onOpenSchedule,
  VoidCallback? onOpenCalculator,
  VoidCallback? onCreateNote,
  Size size = const Size(1400, 1600),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: HomeScreen(
        socialService: social,
        academicApi: academic,
        notesApi: notes,
        onOpenCourses: onOpenCourses,
        onOpenGroups: onOpenGroups,
        onOpenNotes: onOpenNotes,
        onOpenSchedule: onOpenSchedule,
        onOpenCalculator: onOpenCalculator,
        onCreateNote: onCreateNote,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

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

  testWidgets('muestra cursos, grupos, apuntes y próximas fechas', (
    tester,
  ) async {
    ProfileService.current.value = UserProfile(
      displayName: 'Ana Pérez',
      visibility: 'public',
    );
    final social = _social(groups: [_group()], invitations: [_invitation()]);
    final academic = _academic(
      subjects: [
        _subject(),
        _subject(id: 's2', name: 'Física I', semester: 1),
        _subject(id: 's3', name: 'Aprobado', status: 'approved'),
      ],
      events: [_event()],
    );
    final notes = _notes(notes: [_note()]);
    addTearDown(social.dispose);
    addTearDown(academic.dispose);
    addTearDown(notes.dispose);

    await _pump(tester, social: social, academic: academic, notes: notes);

    expect(find.text('INICIO'), findsOneWidget);
    expect(find.textContaining('Ana Pérez'), findsOneWidget);
    expect(find.text('TU ESPACIO DE ESTUDIO'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-hero')), findsOneWidget);
    expect(find.text('Cursos en progreso'), findsOneWidget);
    expect(find.text('Cálculo II'), findsOneWidget);
    expect(find.text('Física I'), findsOneWidget);
    expect(find.text('Aprobado'), findsNothing);
    expect(find.text('Mis grupos'), findsOneWidget);
    expect(find.text('Equipo Alpha'), findsOneWidget);
    expect(find.text('INVITACIONES PENDIENTES'), findsOneWidget);
    expect(find.text('Beta'), findsOneWidget);
    expect(find.text('Apuntes recientes'), findsOneWidget);
    expect(find.text('Apunte de prueba'), findsOneWidget);
    expect(find.text('Próximas fechas'), findsOneWidget);
    expect(find.text('PRÓXIMAS 2 SEMANAS'), findsOneWidget);
    expect(find.text('Entrega TP'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-create-note')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('las acciones navegan a su sección', (tester) async {
    var courses = 0;
    var groups = 0;
    var notesNav = 0;
    var schedule = 0;
    var calc = 0;
    var create = 0;
    final social = _social(groups: [_group()]);
    final academic = _academic(subjects: [_subject()], events: [_event()]);
    final notes = _notes(notes: [_note()]);
    addTearDown(social.dispose);
    addTearDown(academic.dispose);
    addTearDown(notes.dispose);

    await _pump(
      tester,
      social: social,
      academic: academic,
      notes: notes,
      onOpenCourses: () => courses++,
      onOpenGroups: () => groups++,
      onOpenNotes: () => notesNav++,
      onOpenSchedule: () => schedule++,
      onOpenCalculator: () => calc++,
      onCreateNote: () => create++,
    );

    await tester.tap(find.text('VER CURSOS'));
    await tester.tap(find.text('VER GRUPOS'));
    await tester.tap(find.text('VER APUNTES'));
    await tester.tap(find.text('VER HORARIO'));
    await tester.ensureVisible(find.text('CREAR APUNTE'));
    await tester.tap(find.text('CREAR APUNTE'));
    await tester.ensureVisible(find.text('CALCULADORA'));
    await tester.tap(find.text('CALCULADORA'));
    await tester.pump();

    expect(courses, 1);
    expect(groups, 1);
    expect(notesNav, 1);
    expect(schedule, 1);
    expect(create, 1);
    expect(calc, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('muestra estados vacíos cuando no hay datos', (tester) async {
    final social = _social();
    final academic = _academic(curricula: const []);
    final notes = _notes();
    addTearDown(social.dispose);
    addTearDown(academic.dispose);
    addTearDown(notes.dispose);

    await _pump(tester, social: social, academic: academic, notes: notes);

    expect(find.text('No tienes cursos en curso.'), findsOneWidget);
    expect(find.text('Aún no perteneces a ningún grupo.'), findsOneWidget);
    expect(find.text('Todavía no has creado apuntes.'), findsOneWidget);
    expect(find.text('No tienes fechas próximas.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('un fallo se aísla en su tarjeta y se puede reintentar', (
    tester,
  ) async {
    final social = _social(groups: [_group()]);
    final academic = _academic(
      subjects: [_subject()],
      failFirstCurricula: true,
    );
    final notes = _notes(notes: [_note()]);
    addTearDown(social.dispose);
    addTearDown(academic.dispose);
    addTearDown(notes.dispose);

    await _pump(tester, social: social, academic: academic, notes: notes);

    expect(find.text('No se pudieron cargar tus cursos.'), findsOneWidget);
    // El resto de tarjetas sigue funcionando.
    expect(find.text('Equipo Alpha'), findsOneWidget);
    expect(find.text('Apunte de prueba'), findsOneWidget);

    await tester.tap(find.text('REINTENTAR'));
    await tester.pumpAndSettle();

    expect(find.text('No se pudieron cargar tus cursos.'), findsNothing);
    expect(find.text('Cálculo II'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('en móvil se apila sin desbordes', (tester) async {
    final social = _social(groups: [_group()], invitations: [_invitation()]);
    final academic = _academic(subjects: [_subject()], events: [_event()]);
    final notes = _notes(notes: [_note(visibility: 'public')]);
    addTearDown(social.dispose);
    addTearDown(academic.dispose);
    addTearDown(notes.dispose);

    await _pump(
      tester,
      social: social,
      academic: academic,
      notes: notes,
      size: const Size(380, 1200),
    );

    expect(find.text('INICIO'), findsOneWidget);
    expect(find.text('Cursos en progreso'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-hero')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('muestra como máximo 3 grupos y resume el resto', (tester) async {
    final social = _social(
      groups: [
        _group(id: 'g1', name: 'Equipo 1'),
        _group(id: 'g2', name: 'Equipo 2'),
        _group(id: 'g3', name: 'Equipo 3'),
        _group(id: 'g4', name: 'Equipo 4'),
      ],
    );
    final academic = _academic();
    final notes = _notes();
    addTearDown(social.dispose);
    addTearDown(academic.dispose);
    addTearDown(notes.dispose);

    await _pump(tester, social: social, academic: academic, notes: notes);

    expect(find.text('Equipo 1'), findsOneWidget);
    expect(find.text('Equipo 2'), findsOneWidget);
    expect(find.text('Equipo 3'), findsOneWidget);
    expect(find.text('Equipo 4'), findsNothing);
    expect(find.text('y 1 grupo más'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
