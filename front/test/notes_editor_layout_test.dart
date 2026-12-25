import 'support/service_uri.dart';
import 'dart:convert';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/database/app_database.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';
import 'package:taller_integracion_front/features/notes/all_notes_screen.dart';

// El diálogo NUEVO APUNTE ocupa casi toda la pantalla y el editor + vista
// previa se estiran con el alto disponible, sin desbordes.
void main() {
  String jwt() =>
      'e30.${base64Url.encode(utf8.encode(jsonEncode({'user_id': 'owner', 'exp': 9999999999}))).replaceAll('=', '')}.test';

  Future<void> openCreate(
    WidgetTester t,
    Size size, {
    List<String> notes = const [],
  }) async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession(jwt(), {'id': 'owner'});
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    notesHttpClientOverride = MockClient((r) async {
      http.Response json(Object body) => http.Response(
        jsonEncode(body),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
      const id = '12345678-1234-4234-8234-123456789abc';
      if (r.url.servicePath == '/notes/me') {
        return json({
          'notes': [
            for (final title in notes) {'id': id, 'title': title, 'version': 1},
          ],
        });
      }
      if (r.url.servicePath == '/notes/$id') {
        return json({
          'id': id,
          'title': notes.first,
          'user_id': 'owner',
          'version': 1,
          'content': 'línea 0',
          'attachments': const <Object>[],
        });
      }
      return http.Response('{}', 404);
    });
    addTearDown(() async {
      notesHttpClientOverride = null;
      await SessionManager.clear();
    });
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(MaterialApp(home: AllNotesScreen(database: db)));
    await t.pumpAndSettle();
    if (notes.isNotEmpty) return;
    final headerBtn = find.widgetWithText(NeobrutalistButton, 'NUEVO APUNTE');
    final open = headerBtn.evaluate().isNotEmpty
        ? headerBtn.first
        : find.text('CREAR PRIMER APUNTE');
    await t.ensureVisible(open);
    await t.pumpAndSettle();
    await t.tap(open);
    await t.pumpAndSettle();
    expect(find.text('NUEVO APUNTE'), findsWidgets);
  }

  testWidgets('desktop: diálogo casi pantalla completa y editor alto', (
    t,
  ) async {
    const size = Size(1440, 900);
    await openCreate(t, size);

    final dialog = t.getSize(find.byType(NeobrutalistDialog));
    expect(dialog.width, greaterThanOrEqualTo(size.width * 0.92));
    expect(dialog.height, greaterThanOrEqualTo(size.height * 0.92));

    expect(find.byKey(const Key('live-editor-split')), findsOneWidget);
    final preview = t.getSize(find.byKey(const Key('live-editor-preview')));
    final editor = t.getSize(
      find.widgetWithText(TextField, 'Contenido Markdown'),
    );
    // Antes la vista previa tenía un tope fijo de 280 px.
    expect(preview.height, greaterThan(350));
    expect(editor.height, closeTo(preview.height, 1));
    // Botones del pie visibles dentro de la ventana.
    final guardar = t.getRect(
      find.widgetWithText(NeobrutalistButton, 'GUARDAR'),
    );
    expect(guardar.bottom, lessThanOrEqualTo(size.height));
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  /// Sube el teclado de a poco, como en un celular.
  Future<void> openKeyboard(WidgetTester t, double height) async {
    for (final part in [.3, .7, 1.0]) {
      t.view.viewInsets = FakeViewPadding(bottom: height * part);
      await t.pump(const Duration(milliseconds: 40));
    }
    await t.pumpAndSettle();
  }

  /// Dónde se está escribiendo, en la pantalla.
  Rect caret(WidgetTester t) {
    final editable = t
        .state<EditableTextState>(
          find.byWidgetPredicate(
            (w) => w is EditableText && w.focusNode.hasFocus,
          ),
        )
        .renderEditable;
    final rect = editable.getLocalRectForCaret(editable.selection!.extent);
    return rect.shift(editable.localToGlobal(Offset.zero));
  }

  for (final (name, size, keyboard) in [
    ('alto', const Size(412, 915), 300.0),
    ('chico', const Size(360, 640), 280.0),
    ('acostado', const Size(800, 360), 236.0),
  ]) {
    testWidgets('celular $name: se ve lo que se escribe en un apunte nuevo', (
      t,
    ) async {
      addTearDown(t.view.reset);
      await openCreate(t, size);
      final field = find.widgetWithText(TextField, 'Contenido Markdown');
      await t.ensureVisible(field);
      await t.pumpAndSettle();
      await t.tapAt(t.getTopLeft(field) + const Offset(60, 24));
      await openKeyboard(t, keyboard);

      // Si el campo se rearmaba al subir el teclado, este se cerraba solo.
      expect(t.testTextInput.isVisible, isTrue);
      t.testTextInput.enterText(
        [for (var i = 0; i < 30; i++) 'x$i'].join('\n'),
      );
      await t.pumpAndSettle();
      expect(caret(t).top, greaterThanOrEqualTo(0));
      expect(caret(t).bottom, lessThanOrEqualTo(size.height - keyboard));

      // Lo mismo con las etiquetas, al final del formulario.
      t.view.viewInsets = FakeViewPadding.zero;
      await t.pumpAndSettle();
      final tag = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            (w.decoration?.hintText ?? '').startsWith('Escribe una etiqueta'),
      );
      await t.ensureVisible(tag);
      await t.pumpAndSettle();
      await t.tap(tag);
      await openKeyboard(t, keyboard);
      expect(t.testTextInput.isVisible, isTrue);
      expect(caret(t).top, greaterThanOrEqualTo(0));
      expect(caret(t).bottom, lessThanOrEqualTo(size.height - keyboard));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('celular $name: se ve lo que se escribe al editar un apunte', (
      t,
    ) async {
      addTearDown(t.view.reset);
      await openCreate(t, size, notes: const ['Prueba']);
      await t.scrollUntilVisible(
        find.text('Prueba'),
        120,
        scrollable: find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first,
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Prueba'));
      await t.pumpAndSettle();
      await t.scrollUntilVisible(
        find.text('Editar'),
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await t.tap(find.text('Editar'));
      await t.pumpAndSettle();
      final field = find.widgetWithText(
        TextField,
        'línea 0',
        skipOffstage: false,
      );
      await t.ensureVisible(field);
      await t.pumpAndSettle();
      await t.tapAt(t.getTopLeft(field) + const Offset(60, 24));
      await openKeyboard(t, keyboard);

      t.testTextInput.enterText(
        [for (var i = 0; i < 30; i++) 'x$i'].join('\n'),
      );
      await t.pumpAndSettle();
      expect(caret(t).top, greaterThanOrEqualTo(0));
      expect(caret(t).bottom, lessThanOrEqualTo(size.height - keyboard));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('móvil: diálogo a pantalla completa con pestañas', (t) async {
    const size = Size(390, 844);
    await openCreate(t, size);

    final dialog = t.getSize(find.byType(NeobrutalistDialog));
    expect(dialog.width, size.width);
    expect(find.byKey(const Key('live-editor-tabs')), findsOneWidget);
    final editor = t.getSize(
      find.widgetWithText(TextField, 'Contenido Markdown'),
    );
    expect(editor.height, greaterThan(200));
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
