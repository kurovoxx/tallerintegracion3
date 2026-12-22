import 'support/service_uri.dart';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/database/app_database.dart';
import 'package:taller_integracion_front/core/database/local_notes_repository.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/theme/app_theme.dart';
import 'package:taller_integracion_front/features/notes/all_notes_screen.dart';

// Editar etiquetas de un apunte existente desde el flujo de edición:
// - muestra las etiquetas actuales y permite agregar/quitar/cambiar;
// - sugiere carreras/cursos/facultades al escribir;
// - valida formato y máximo de 10;
// - CANCELAR no envía PATCH ni muta la nota;
// - GUARDAR envía `tags` solo si cambiaron y actualiza UI + Drift;
// - en modo local actualiza Drift sin llamar al backend.
void main() {
  const id = '12345678-1234-4234-8234-123456789abc';
  final jwt =
      'eyJhbGciOiJIUzI1NiJ9.${base64Url.encode(utf8.encode(jsonEncode({'user_id': 'owner', 'exp': 9999999999}))).replaceAll('=', '')}.sig';

  Future<void> settle(WidgetTester t) async {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  http.Response json(Object data, [int code = 200]) => http.Response(
    jsonEncode(data),
    code,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  Future<void> openEditor(WidgetTester t) async {
    await t.scrollUntilVisible(
      find.text('Editar'),
      250,
      scrollable: find.byType(Scrollable).last,
    );
    await t.tap(find.text('Editar'));
    await settle(t);
  }

  Future<void> openDetail(WidgetTester t, String title) async {
    await t.tap(find.text(title).first);
    await settle(t);
  }

  Future<void> tapVisible(WidgetTester t, Finder finder) async {
    await t.ensureVisible(finder);
    await t.pump();
    await t.tap(finder);
    await t.pump();
  }

  Future<void> saveEdit(WidgetTester t) async {
    await t.ensureVisible(find.text('GUARDAR'));
    await t.tap(find.text('GUARDAR'));
    await settle(t);
  }

  testWidgets('agrega, quita y cambia etiquetas; PATCH tags, UI y Drift', (
    t,
  ) async {
    AppThemeController.mode.value = AppColorMode.neobrutalist;
    addTearDown(
      () => AppThemeController.mode.value = AppColorMode.neobrutalist,
    );
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession(jwt, {
      'id': 'owner',
    }, refreshToken: 'test-refresh');
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final repo = LocalNotesRepository(db);
    var version = 3;
    var tags = <String>['cálculo', 'ejemplo'];
    const title = 'Apunte con etiquetas';
    const content = 'contenido';
    final patches = <Map<String, dynamic>>[];
    await t.runAsync(
      () => repo.upsertNote(
        LocalNote(
          needsSync: false,
          id: id,
          title: title,
          content: content,
          visibility: 'private',
          tagsJson: jsonEncode(tags),
          updatedAt: DateTime.now(),
          ownerUserId: 'owner',
          version: version,
        ),
      ),
    );
    notesHttpClientOverride = MockClient((r) async {
      if (r.method == 'PATCH') {
        final data = jsonDecode(r.body) as Map<String, dynamic>;
        patches.add(data);
        version++;
        if (data['tags'] is List) {
          tags = (data['tags'] as List).whereType<String>().toList();
        }
        return json({
          'id': id,
          'title': data['title'],
          'visibility': 'private',
          'version': version,
          'tags': tags,
        });
      }
      if (r.url.servicePath == '/notes/me') {
        return json({
          'notes': [
            {
              'id': id,
              'title': title,
              'version': version,
              'visibility': 'private',
              'tags': tags,
            },
          ],
        });
      }
      if (r.url.servicePath == '/notes/$id') {
        return json({
          'id': id,
          'user_id': 'owner',
          'title': title,
          'content': content,
          'visibility': 'private',
          'version': version,
          'tags': tags,
          'attachments': [],
        });
      }
      return json({}, 404);
    });
    addTearDown(() async {
      notesHttpClientOverride = null;
      await SessionManager.clear();
    });
    t.view.physicalSize = const Size(1400, 1800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);

    await t.pumpWidget(MaterialApp(home: AllNotesScreen(database: db)));
    await settle(t);
    await openDetail(t, title);
    expect(
      find.byKey(const ValueKey('note-detail-tag-cálculo')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('note-detail-tag-ejemplo')),
      findsOneWidget,
    );

    await openEditor(t);
    expect(
      find.byKey(const ValueKey('edit-note-remove-tag-cálculo')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('edit-note-remove-tag-ejemplo')),
      findsOneWidget,
    );

    // Quitar una etiqueta existente.
    await tapVisible(
      t,
      find.byKey(const ValueKey('edit-note-remove-tag-ejemplo')),
    );
    expect(
      find.byKey(const ValueKey('edit-note-remove-tag-ejemplo')),
      findsNothing,
    );

    // Agregar desde sugerencias (carreras/cursos/facultades).
    final input = find.byKey(const Key('edit-note-tag-input'));
    await t.ensureVisible(input);
    await t.enterText(input, 'algeb');
    await t.pump();
    final suggestion = find.byKey(
      const ValueKey('edit-note-tag-suggestion-Álgebra'),
    );
    expect(suggestion, findsOneWidget);
    await tapVisible(t, suggestion);
    expect(
      find.byKey(const ValueKey('edit-note-remove-tag-álgebra')),
      findsOneWidget,
    );

    // Agregar una etiqueta libre normalizada (mayúsculas/espacios/#).
    await t.enterText(input, '#Nueva   Etiqueta');
    await tapVisible(t, find.byKey(const Key('edit-note-add-tag')));
    expect(
      find.byKey(const ValueKey('edit-note-remove-tag-nueva etiqueta')),
      findsOneWidget,
    );

    await saveEdit(t);
    expect(patches, hasLength(1));
    expect(
      patches.single['tags'],
      equals(['cálculo', 'álgebra', 'nueva etiqueta']),
    );
    expect(
      find.byKey(const ValueKey('note-detail-tag-álgebra')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('note-detail-tag-nueva etiqueta')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('note-detail-tag-ejemplo')), findsNothing);
    final stored = await t.runAsync(() => repo.getAllNotes(ownerId: 'owner'));
    expect(
      (jsonDecode(stored!.single.tagsJson!) as List).whereType<String>(),
      equals(['cálculo', 'álgebra', 'nueva etiqueta']),
    );
    expect(t.takeException(), isNull);
    await t.runAsync(db.close);
  });

  testWidgets('cancelar descarta cambios de etiquetas y no envía PATCH', (
    t,
  ) async {
    AppThemeController.mode.value = AppColorMode.neobrutalist;
    addTearDown(
      () => AppThemeController.mode.value = AppColorMode.neobrutalist,
    );
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession(jwt, {
      'id': 'owner',
    }, refreshToken: 'test-refresh');
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final repo = LocalNotesRepository(db);
    var version = 2;
    var tags = <String>['cálculo', 'ejemplo'];
    const title = 'Apunte cancelable';
    final patches = <Map<String, dynamic>>[];
    await t.runAsync(
      () => repo.upsertNote(
        LocalNote(
          needsSync: false,
          id: id,
          title: title,
          content: 'contenido',
          visibility: 'private',
          tagsJson: jsonEncode(tags),
          updatedAt: DateTime.now(),
          ownerUserId: 'owner',
          version: version,
        ),
      ),
    );
    notesHttpClientOverride = MockClient((r) async {
      if (r.method == 'PATCH') {
        final data = jsonDecode(r.body) as Map<String, dynamic>;
        patches.add(data);
        version++;
        return json({
          'id': id,
          'title': data['title'],
          'visibility': 'private',
          'version': version,
        });
      }
      if (r.url.servicePath == '/notes/me') {
        return json({
          'notes': [
            {
              'id': id,
              'title': title,
              'version': version,
              'visibility': 'private',
              'tags': tags,
            },
          ],
        });
      }
      if (r.url.servicePath == '/notes/$id') {
        return json({
          'id': id,
          'user_id': 'owner',
          'title': title,
          'content': 'contenido',
          'visibility': 'private',
          'version': version,
          'tags': tags,
          'attachments': [],
        });
      }
      return json({}, 404);
    });
    addTearDown(() async {
      notesHttpClientOverride = null;
      await SessionManager.clear();
    });
    t.view.physicalSize = const Size(1400, 1800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);

    await t.pumpWidget(MaterialApp(home: AllNotesScreen(database: db)));
    await settle(t);
    await openDetail(t, title);
    await openEditor(t);

    await tapVisible(
      t,
      find.byKey(const ValueKey('edit-note-remove-tag-cálculo')),
    );
    final input = find.byKey(const Key('edit-note-tag-input'));
    await t.ensureVisible(input);
    await t.enterText(input, 'temporal');
    await tapVisible(t, find.byKey(const Key('edit-note-add-tag')));
    expect(
      find.byKey(const ValueKey('edit-note-remove-tag-temporal')),
      findsOneWidget,
    );

    await t.ensureVisible(find.text('CANCELAR'));
    await t.tap(find.text('CANCELAR'));
    await settle(t);
    expect(patches, isEmpty);
    expect(
      find.byKey(const ValueKey('note-detail-tag-cálculo')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('note-detail-tag-temporal')),
      findsNothing,
    );
    var stored = await t.runAsync(() => repo.getAllNotes(ownerId: 'owner'));
    expect(
      (jsonDecode(stored!.single.tagsJson!) as List).whereType<String>(),
      equals(['cálculo', 'ejemplo']),
    );

    // Reabrir y guardar sin tocar etiquetas: no se envía `tags`.
    await openEditor(t);
    await saveEdit(t);
    expect(patches, hasLength(1));
    expect(patches.single.containsKey('tags'), isFalse);
    stored = await t.runAsync(() => repo.getAllNotes(ownerId: 'owner'));
    expect(
      (jsonDecode(stored!.single.tagsJson!) as List).whereType<String>(),
      equals(['cálculo', 'ejemplo']),
    );
    expect(t.takeException(), isNull);
    await t.runAsync(db.close);
  });

  testWidgets('valida máximo de 10 etiquetas y caracteres inválidos', (
    t,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession(jwt, {
      'id': 'owner',
    }, refreshToken: 'test-refresh');
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final repo = LocalNotesRepository(db);
    final initialTags = [for (var i = 0; i < 10; i++) 'etiqueta$i'];
    const title = 'Apunte con muchas etiquetas';
    await t.runAsync(
      () => repo.upsertNote(
        LocalNote(
          needsSync: false,
          id: id,
          title: title,
          content: 'contenido',
          visibility: 'private',
          tagsJson: jsonEncode(initialTags),
          updatedAt: DateTime.now(),
          ownerUserId: 'owner',
          version: 1,
        ),
      ),
    );
    notesHttpClientOverride = MockClient((r) async {
      if (r.url.servicePath == '/notes/me') {
        return json({
          'notes': [
            {
              'id': id,
              'title': title,
              'version': 1,
              'visibility': 'private',
              'tags': initialTags,
            },
          ],
        });
      }
      if (r.url.servicePath == '/notes/$id') {
        return json({
          'id': id,
          'user_id': 'owner',
          'title': title,
          'content': 'contenido',
          'visibility': 'private',
          'version': 1,
          'tags': initialTags,
          'attachments': [],
        });
      }
      return json({}, 404);
    });
    addTearDown(() async {
      notesHttpClientOverride = null;
      await SessionManager.clear();
    });
    t.view.physicalSize = const Size(1400, 1800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);

    await t.pumpWidget(MaterialApp(home: AllNotesScreen(database: db)));
    await settle(t);
    await openDetail(t, title);
    await openEditor(t);

    final input = find.byKey(const Key('edit-note-tag-input'));
    await t.ensureVisible(input);
    await t.enterText(input, 'décima');
    await tapVisible(t, find.byKey(const Key('edit-note-add-tag')));
    expect(find.text('Puedes agregar hasta 10 etiquetas.'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('edit-note-remove-tag-décima')),
      findsNothing,
    );

    // Una etiqueta inválida se rechaza.
    await t.enterText(input, 'etiqueta/inválida');
    await tapVisible(t, find.byKey(const Key('edit-note-add-tag')));
    expect(find.textContaining('Usa letras, números'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('edit-note-remove-tag-décima')),
      findsNothing,
    );
    expect(t.takeException(), isNull);
    await t.runAsync(db.close);
  });

  testWidgets('apunte solo local guarda etiquetas en Drift sin PATCH', (
    t,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession(jwt, {
      'id': 'owner',
    }, refreshToken: 'test-refresh');
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final repo = LocalNotesRepository(db);
    const localId = '1234567891234';
    const title = 'Apunte local etiquetado';
    var patchCalled = false;
    await t.runAsync(
      () => repo.upsertNote(
        LocalNote(
          needsSync: false,
          id: localId,
          title: title,
          content: 'contenido local',
          visibility: 'private',
          tagsJson: jsonEncode(['cálculo']),
          updatedAt: DateTime.now(),
          ownerUserId: 'owner',
        ),
      ),
    );
    notesHttpClientOverride = MockClient((r) async {
      if (r.method == 'PATCH') patchCalled = true;
      if (r.url.servicePath == '/notes/me') return json({'notes': []});
      return json({}, 404);
    });
    addTearDown(() async {
      notesHttpClientOverride = null;
      await SessionManager.clear();
    });
    t.view.physicalSize = const Size(1400, 1800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);

    await t.pumpWidget(MaterialApp(home: AllNotesScreen(database: db)));
    await settle(t);
    await openDetail(t, title);
    await openEditor(t);
    final input = find.byKey(const Key('edit-note-tag-input'));
    await t.ensureVisible(input);
    // Escribir sin pulsar +: GUARDAR incorpora la etiqueta pendiente.
    await t.enterText(input, 'Redes');
    await saveEdit(t);
    expect(patchCalled, isFalse);
    expect(find.byKey(const ValueKey('note-detail-tag-redes')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('note-detail-tag-cálculo')),
      findsOneWidget,
    );
    final stored = await t.runAsync(() => repo.getAllNotes(ownerId: 'owner'));
    expect(
      (jsonDecode(stored!.single.tagsJson!) as List).whereType<String>(),
      equals(['cálculo', 'redes']),
    );
    expect(t.takeException(), isNull);
    await t.runAsync(db.close);
  });
}
