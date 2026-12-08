import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:taller_integracion_front/core/models/social_models.dart';
import 'package:taller_integracion_front/core/services/notes_sharing_service.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/core/theme/app_theme.dart';
import 'package:taller_integracion_front/features/notes/note_share_dialog.dart';
import 'package:taller_integracion_front/features/notes/notes_api.dart'
    as notes;

class _FakeSocialService extends SocialService {
  _FakeSocialService(this.groups);

  final List<MyGroup> groups;

  @override
  Future<List<MyGroup>> listMyGroups() async => groups;

  @override
  void dispose() {}
}

class _FakeNotesApi extends notes.NotesApi {
  _FakeNotesApi({this.error});

  final notes.NotesApiException? error;
  int calls = 0;

  @override
  Future<notes.PublicShareLink> createPublicShareLink({
    required String noteId,
  }) async {
    calls++;
    if (error != null) throw error!;
    return const notes.PublicShareLink(
      token: 'abc123token',
      url: 'https://apuntes.test/n/abc123token',
    );
  }

  @override
  void dispose() {}
}

class _FakeSharingService extends NotesSharingService {
  _FakeSharingService({this.error});

  final NotesApiException? error;

  @override
  Future<String> shareNote({
    required String noteId,
    required String groupId,
    required String accessMode,
  }) async {
    if (error != null) throw error!;
    return 'shared-1';
  }

  @override
  void dispose() {}
}

Widget _harness({
  required SocialService social,
  required NotesSharingService sharing,
  bool isPublic = false,
  notes.NotesApi? notesApi,
}) {
  return MaterialApp(
    theme: AppTheme.light,
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: ElevatedButton(
            onPressed: () => showNoteShareFlow(
              context: context,
              noteId: 'note-1',
              noteTitle: 'Apunte de prueba',
              isPublic: isPublic,
              socialService: social,
              sharingService: sharing,
              notesApi: notesApi,
            ),
            child: const Text('abrir'),
          ),
        ),
      ),
    ),
  );
}

Future<void> _openGroupFlow(WidgetTester tester) async {
  await tester.tap(find.text('abrir'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('A GRUPO'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Grupo A'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('muestra las opciones A grupo y Link', (tester) async {
    await tester.pumpWidget(
      _harness(
        social: _FakeSocialService(const []),
        sharing: _FakeSharingService(),
      ),
    );

    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('COMPARTIR'), findsOneWidget);
    expect(find.text('A GRUPO'), findsOneWidget);
    expect(find.text('LINK'), findsOneWidget);
  });

  testWidgets('lista los grupos y muestra el error de permiso', (tester) async {
    final social = _FakeSocialService([
      const MyGroup(groupId: 'g-1', name: 'Grupo A', role: 'member'),
      const MyGroup(groupId: 'g-2', name: 'Grupo B', role: 'admin'),
    ]);
    final sharing = _FakeSharingService(
      error: NotesApiException('sin permiso', statusCode: 403),
    );

    await tester.pumpWidget(_harness(social: social, sharing: sharing));
    await _openGroupFlow(tester);
    await tester.tap(find.text('COMPARTIR'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Actualmente no tienes permiso para compartir apuntes a este grupo',
      ),
      findsOneWidget,
    );
    expect(find.text('OK'), findsOneWidget);

    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Actualmente no tienes permiso para compartir apuntes a este grupo',
      ),
      findsNothing,
    );
  });

  testWidgets('crea y muestra el enlace público de un apunte público', (
    tester,
  ) async {
    final api = _FakeNotesApi();
    await tester.pumpWidget(
      _harness(
        social: _FakeSocialService(const []),
        sharing: _FakeSharingService(),
        isPublic: true,
        notesApi: api,
      ),
    );

    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('LINK'));
    await tester.pumpAndSettle();

    expect(api.calls, 1);
    expect(find.text('ENLACE PÚBLICO'), findsOneWidget);
    expect(find.text('https://apuntes.test/n/abc123token'), findsOneWidget);
    expect(find.text('COPIAR ENLACE'), findsOneWidget);
  });

  testWidgets('no crea enlace para un apunte privado', (tester) async {
    final api = _FakeNotesApi();
    await tester.pumpWidget(
      _harness(
        social: _FakeSocialService(const []),
        sharing: _FakeSharingService(),
        notesApi: api,
      ),
    );

    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('LINK'));
    await tester.pumpAndSettle();

    expect(api.calls, 0);
    expect(
      find.text('Solo puedes generar un enlace público de apuntes públicos.'),
      findsOneWidget,
    );
  });

  testWidgets('comparte en el grupo seleccionado', (tester) async {
    final social = _FakeSocialService([
      const MyGroup(groupId: 'g-1', name: 'Grupo A', role: 'member'),
    ]);

    await tester.pumpWidget(
      _harness(social: social, sharing: _FakeSharingService()),
    );
    await _openGroupFlow(tester);
    await tester.tap(find.text('COMPARTIR'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Apunte compartido con "Grupo A".'), findsOneWidget);
  });
}
