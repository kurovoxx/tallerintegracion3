import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/theme/app_theme.dart';
import 'package:taller_integracion_front/core/widgets/user_avatar.dart';
import 'package:taller_integracion_front/features/academic/public_profile_screen.dart';
import 'package:taller_integracion_front/features/groups/group_note_author.dart';

const _publicId = 'a8kp92mqwx7r';
const _internalUuid = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const _photo =
    'data:image/png;base64,'
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: child)),
);

BoxDecoration _decorationOf(WidgetTester tester, String code) {
  final container = tester.widget<AnimatedContainer>(
    find.byKey(ValueKey('group-note-author-hover-$code')),
  );
  return container.decoration! as BoxDecoration;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.clear();
  });

  testWidgets(
    'muestra nombre y foto como metadata sutil; hover, tooltip y clic navegan al perfil',
    (tester) async {
      final opened = <String>[];
      final semantics = tester.ensureSemantics();

      await tester.pumpWidget(
        _host(
          GroupNoteAuthor(
            publicId: ' A8KP92MQWX7R ',
            displayName: 'Ana Pérez',
            photoUrl: _photo,
            onOpenProfile: opened.add,
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Ana Pérez'), findsOneWidget);
      expect(find.byTooltip('Ver perfil y apuntes del autor'), findsOneWidget);
      expect(find.bySemanticsLabel('Ver perfil de Ana Pérez'), findsOneWidget);
      expect(find.textContaining(_internalUuid), findsNothing);

      final avatar = find.descendant(
        of: find.byType(UserAvatar),
        matching: find.byType(Image),
      );
      expect(avatar, findsOneWidget);
      expect(tester.widget<Image>(avatar).image, isA<MemoryImage>());

      // Avatar y nombre comparten el mismo objetivo clicable.
      final authorLink = find.byKey(
        const ValueKey('group-note-author-link-$_publicId'),
      );
      expect(
        find.descendant(of: authorLink, matching: find.text('Ana Pérez')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: authorLink, matching: find.byType(UserAvatar)),
        findsOneWidget,
      );

      Text nameText() => tester.widget<Text>(find.text('Ana Pérez'));

      // Reposo: solo metadata, sin fondo, borde ni sombra de botón.
      var decoration = _decorationOf(tester, _publicId);
      expect(decoration.color, isNull);
      expect(decoration.border, isNull);
      expect(decoration.boxShadow, isNull);
      expect(nameText().style?.color, AppColors.text);
      expect(nameText().style?.decoration, TextDecoration.none);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(authorLink));
      await tester.pump();

      // Hover sutil: tinte bajo y subrayado, sin borde ni sombra.
      decoration = _decorationOf(tester, _publicId);
      expect(decoration.color, AppColors.surfaceLow);
      expect(decoration.border, isNull);
      expect(decoration.boxShadow, isNull);
      expect(nameText().style?.color, AppColors.accentBlueDeep);
      expect(nameText().style?.decoration, TextDecoration.underline);

      await mouse.moveTo(const Offset(1, 1));
      await tester.pump();
      decoration = _decorationOf(tester, _publicId);
      expect(decoration.color, isNull);
      expect(decoration.border, isNull);
      expect(decoration.boxShadow, isNull);
      expect(nameText().style?.color, AppColors.text);
      expect(nameText().style?.decoration, TextDecoration.none);

      // Nombre y avatar comparten el mismo objetivo clicable.
      await tester.tap(find.text('Ana Pérez'));
      await tester.pump();
      await tester.tap(find.byType(UserAvatar));
      await tester.pump();
      expect(opened, [_publicId, _publicId]);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );

  testWidgets(
    'nombre e iniciales largos se recortan sin desbordar en ancho angosto y texto al 200 %',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 180,
                child: GroupNoteAuthor(
                  publicId: _publicId,
                  displayName:
                      'Nombre público extremadamente largo de la autora',
                  onOpenProfile: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.text('Nombre público extremadamente largo de la autora'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'sin onOpenProfile abre PublicProfileScreen con el código público',
    (tester) async {
      await tester.pumpWidget(
        _host(
          const GroupNoteAuthor(publicId: _publicId, displayName: 'Ana Pérez'),
        ),
      );
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('group-note-author-link-$_publicId')),
      );
      await tester.pumpAndSettle();

      final screen = tester.widget<PublicProfileScreen>(
        find.byType(PublicProfileScreen),
      );
      expect(screen.publicId, _publicId);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'sin código público usa fallback estático con nombre e iniciales',
    (tester) async {
      final called = <String>[];
      await tester.pumpWidget(
        _host(
          GroupNoteAuthor(
            publicId: null,
            displayName: 'Ana Pérez',
            onOpenProfile: called.add,
          ),
        ),
      );

      expect(find.text('Ana Pérez'), findsOneWidget);
      expect(
        find.descendant(of: find.byType(UserAvatar), matching: find.text('AP')),
        findsOneWidget,
      );
      expect(find.byTooltip('Ver perfil y apuntes del autor'), findsNothing);
      expect(find.byType(InkWell), findsNothing);

      await tester.tap(find.text('Ana Pérez'));
      await tester.pump();
      expect(called, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'código inválido (UUID) nunca habilita navegación ni muestra el UUID',
    (tester) async {
      final called = <String>[];
      await tester.pumpWidget(
        _host(
          GroupNoteAuthor(
            publicId: _internalUuid,
            displayName: 'Ana Pérez',
            onOpenProfile: called.add,
          ),
        ),
      );

      expect(find.text('Ana Pérez'), findsOneWidget);
      expect(find.textContaining(_internalUuid), findsNothing);
      expect(find.textContaining('aaaaaaaa'), findsNothing);
      expect(find.byTooltip('Ver perfil y apuntes del autor'), findsNothing);

      await tester.tap(find.text('Ana Pérez'));
      await tester.pump();
      expect(called, isEmpty);
      expect(find.byType(PublicProfileScreen), findsNothing);
    },
  );

  testWidgets('sin nombre ni código muestra «Autor» y avatar de respaldo', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(const GroupNoteAuthor(publicId: null, displayName: '   ')),
    );

    expect(find.text('Autor'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(UserAvatar), matching: find.text('?')),
      findsOneWidget,
    );
    expect(find.byTooltip('Ver perfil y apuntes del autor'), findsNothing);
  });

  testWidgets(
    'código válido sin nombre conserva fallback «Autor código» clicable',
    (tester) async {
      final called = <String>[];
      await tester.pumpWidget(
        _host(
          GroupNoteAuthor(
            publicId: _publicId,
            displayName: null,
            onOpenProfile: called.add,
          ),
        ),
      );

      expect(find.text('Autor $_publicId'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('group-note-author-link-$_publicId')),
      );
      await tester.pump();
      expect(called, [_publicId]);
    },
  );
}
