import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:taller_integracion_front/core/models/social_models.dart';
import 'package:taller_integracion_front/core/services/notes_sharing_service.dart';
import 'package:taller_integracion_front/core/services/social_service.dart';
import 'package:taller_integracion_front/core/theme/app_theme.dart';
import 'package:taller_integracion_front/core/widgets/app_toast.dart';
import 'package:taller_integracion_front/features/notes/note_share_dialog.dart';

class _FakeSocialService extends SocialService {
  _FakeSocialService(this.groups);

  final List<MyGroup> groups;

  @override
  Future<List<MyGroup>> listMyGroups() async => groups;

  @override
  void dispose() {}
}

class _FakeSharingService extends NotesSharingService {
  _FakeSharingService({this.error});

  final NotesApiException? error;
  final List<(String, String)> calls = [];

  @override
  Future<String> shareNote({
    required String noteId,
    required String groupId,
  }) async {
    calls.add((noteId, groupId));
    if (error != null) throw error!;
    return 'shared-1';
  }

  @override
  void dispose() {}
}

Widget _harness({
  required SocialService social,
  required NotesSharingService sharing,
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
              socialService: social,
              sharingService: sharing,
            ),
            child: const Text('abrir'),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('abre directo el selector de grupos sin destinos ni modos', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        social: _FakeSocialService(const []),
        sharing: _FakeSharingService(),
      ),
    );

    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('COMPARTIR CON UN GRUPO'), findsOneWidget);
    expect(find.text('No perteneces a ningún grupo.'), findsOneWidget);
    expect(find.text('A GRUPO'), findsNothing);
    expect(find.text('LINK'), findsNothing);
    expect(find.text('RESTRICTED'), findsNothing);
    expect(find.text('MODO'), findsNothing);
    expect(find.text('ENLACE PÚBLICO'), findsNothing);
  });

  testWidgets('lista los grupos y muestra el error de permiso', (
    tester,
  ) async {
    final social = _FakeSocialService([
      const MyGroup(groupId: 'g-1', name: 'Grupo A', role: 'member'),
      const MyGroup(groupId: 'g-2', name: 'Grupo B', role: 'admin'),
    ]);
    final sharing = _FakeSharingService(
      error: NotesApiException('sin permiso', statusCode: 403),
    );

    await tester.pumpWidget(_harness(social: social, sharing: sharing));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('Grupo A'), findsOneWidget);
    expect(find.text('Grupo B'), findsOneWidget);
    expect(find.text('ADMIN'), findsOneWidget);

    await tester.tap(find.text('Grupo A'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Actualmente no tienes permiso para compartir apuntes a este grupo',
      ),
      findsOneWidget,
    );
    expect(find.text('OK'), findsOneWidget);
    expect(sharing.calls, [('note-1', 'g-1')]);

    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Actualmente no tienes permiso para compartir apuntes a este grupo',
      ),
      findsNothing,
    );
  });

  testWidgets('comparte directo en el grupo seleccionado', (tester) async {
    final social = _FakeSocialService([
      const MyGroup(groupId: 'g-1', name: 'Grupo A', role: 'member'),
    ]);
    final sharing = _FakeSharingService();

    await tester.pumpWidget(_harness(social: social, sharing: sharing));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grupo A'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(sharing.calls, [('note-1', 'g-1')]);
    expect(find.text('Apunte compartido con "Grupo A".'), findsOneWidget);
    expect(find.byKey(kAppSuccessToastKey), findsOneWidget);

    // Auto-cierre a los 3 s: evita dejar timers pendientes en la prueba.
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.byKey(kAppSuccessToastKey), findsNothing);
  });

  testWidgets(
    'toast de éxito visible sobre bottom sheet abierto, sin bloquear ni cerrarlo',
    (tester) async {
      final social = _FakeSocialService([
        const MyGroup(groupId: 'g-1', name: 'Grupo A', role: 'member'),
      ]);
      final sharing = _FakeSharingService();
      var sheetTaps = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    showModalBottomSheet<void>(
                      context: context,
                      builder: (_) => StatefulBuilder(
                        builder: (sheetContext, setSheetState) => SizedBox(
                          height: 320,
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ElevatedButton(
                                  onPressed: () => showNoteShareFlow(
                                    context: sheetContext,
                                    noteId: 'note-1',
                                    socialService: social,
                                    sharingService: sharing,
                                  ),
                                  child: const Text('compartir dentro'),
                                ),
                                TextButton(
                                  onPressed: () =>
                                      setSheetState(() => sheetTaps++),
                                  child: Text('toques: $sheetTaps'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                  child: const Text('abrir sheet'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('abrir sheet'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);

      await tester.tap(find.text('compartir dentro'));
      await tester.pumpAndSettle();
      expect(find.text('COMPARTIR CON UN GRUPO'), findsOneWidget);

      await tester.tap(find.text('Grupo A'));
      // Inmediato: sin esperar a que termine la animación del selector.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(kAppSuccessToastKey), findsOneWidget);
      expect(find.text('Apunte compartido con "Grupo A".'), findsOneWidget);

      await tester.pumpAndSettle();
      // El bottom sheet original sigue abierto debajo del toast.
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text('compartir dentro'), findsOneWidget);
      expect(find.byKey(kAppSuccessToastKey), findsOneWidget);

      // No bloquea interacción: el toast ignora el puntero.
      expect(
        find.ancestor(
          of: find.byKey(kAppSuccessToastKey),
          matching: find.byWidgetPredicate(
            (widget) => widget is IgnorePointer && widget.ignoring,
          ),
        ),
        findsWidgets,
      );
      await tester.tap(find.text('toques: 0'));
      await tester.pump();
      expect(find.text('toques: 1'), findsOneWidget);
      expect(find.byType(BottomSheet), findsOneWidget);

      // Se cierra solo pasados 3 s sin cerrar el bottom sheet.
      await tester.pump(const Duration(milliseconds: 2000));
      expect(find.byKey(kAppSuccessToastKey), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1200));
      await tester.pump();
      expect(find.byKey(kAppSuccessToastKey), findsNothing);
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text('compartir dentro'), findsOneWidget);
    },
  );

  testWidgets('error no relacionado con permisos usa diálogo de error', (
    tester,
  ) async {
    final social = _FakeSocialService([
      const MyGroup(groupId: 'g-1', name: 'Grupo A', role: 'member'),
    ]);
    final sharing = _FakeSharingService(
      error: NotesApiException('Fallo al compartir', statusCode: 500),
    );

    await tester.pumpWidget(_harness(social: social, sharing: sharing));
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grupo A'));
    await tester.pumpAndSettle();

    expect(find.text('Fallo al compartir'), findsOneWidget);
    expect(find.byKey(kAppSuccessToastKey), findsNothing);
    expect(find.text('OK'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('Fallo al compartir'), findsNothing);
  });
}
