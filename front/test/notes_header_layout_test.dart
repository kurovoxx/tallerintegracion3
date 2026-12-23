// Encabezado de Apuntes: quita «Buscar por ID», iguala el estilo de
// Guardados con Explorar públicos, mueve PDF → Markdown al extremo derecho y
// reemplaza los chips de filtro por un combobox.
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taller_integracion_front/core/database/app_database.dart';
import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';
import 'package:taller_integracion_front/features/notes/all_notes_screen.dart';

void main() {
  late AppDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.clear();
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> pumpScreen(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(home: AllNotesScreen(database: db)),
    );
    // Drift usa I/O real: se le da una ventana fuera del reloj falso.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 250)),
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
  }

  testWidgets('desktop: sin Buscar por ID, filtro en la fila y PDF al extremo', (
    tester,
  ) async {
    await pumpScreen(tester, const Size(1440, 900));

    expect(find.byKey(const Key('notes-open-id-search')), findsNothing);
    expect(find.text('BUSCAR POR ID'), findsNothing);

    final public = tester.widget<NeobrutalistButton>(
      find.byKey(const Key('notes-open-public')),
    );
    final saved = tester.widget<NeobrutalistIconButton>(
      find.byKey(const Key('notes-open-saved')),
    );
    expect(public.variant, NeobrutalistButtonVariant.secondary);
    expect(saved.variant, NeobrutalistButtonVariant.secondary);

    // Orden de la fila: filtro, Explorar públicos y el ícono de guardados.
    final filterRect = tester.getRect(
      find.byKey(const Key('notes-filter-select')),
    );
    final publicRect = tester.getRect(
      find.byKey(const Key('notes-open-public')),
    );
    final savedRect = tester.getRect(find.byKey(const Key('notes-open-saved')));
    expect(filterRect.right, lessThan(publicRect.left));
    expect(savedRect.left, greaterThan(publicRect.right));
    // Misma fila (centros verticales alineados).
    expect(filterRect.center.dy, closeTo(publicRect.center.dy, 2));
    expect(savedRect.center.dy, closeTo(publicRect.center.dy, 2));

    // PDF es el último de la fila: su borde derecho coincide con el padding
    // del contenido (32 px en desktop).
    final pdf = tester.getRect(find.byKey(const Key('notes-pdf-to-markdown')));
    expect(pdf.left, greaterThan(savedRect.right));
    expect(pdf.right, closeTo(1440 - 32, 2));

    expect(tester.takeException(), isNull);
  });

  testWidgets('compacto: dos filas completas, con el PDF al extremo derecho', (
    tester,
  ) async {
    await pumpScreen(tester, const Size(560, 900));

    Rect rectOf(String key) => tester.getRect(find.byKey(Key(key)));
    final filter = rectOf('notes-filter-select');
    final saved = rectOf('notes-open-saved');
    final public = rectOf('notes-open-public');
    final pdf = rectOf('notes-pdf-to-markdown');

    // Arriba, el filtro usa todo el ancho que deja el ícono de guardados.
    expect(filter.left, closeTo(16, 2));
    expect(saved.left, greaterThan(filter.right));
    expect(saved.right, closeTo(560 - 16, 2));
    // Debajo, Explorar públicos y el PDF, de borde a borde.
    expect(public.top, greaterThan(filter.bottom));
    expect(public.left, closeTo(16, 2));
    expect(pdf.center.dy, closeTo(public.center.dy, 2));
    expect(pdf.left, greaterThan(public.right));
    expect(pdf.right, closeTo(560 - 16, 2));

    expect(tester.takeException(), isNull);
  });

  testWidgets('el filtro es un combobox con las cuatro opciones', (
    tester,
  ) async {
    await pumpScreen(tester, const Size(1440, 900));

    final filter = find.byKey(const Key('notes-filter-select'));
    expect(filter, findsOneWidget);
    expect(
      find.descendant(of: filter, matching: find.text('Todas')),
      findsOneWidget,
    );

    await tester.ensureVisible(filter);
    await tester.tap(filter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    for (var i = 0; i < 4; i++) {
      expect(find.byKey(Key('select-option-$i')), findsOneWidget);
    }

    await tester.tap(find.text('Públicas'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      find.descendant(of: filter, matching: find.text('Públicas')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
