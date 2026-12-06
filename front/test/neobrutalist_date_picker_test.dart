// 5_4_1: el cambio de fecha de una evaluación usa el selector con la
// identidad de Sigma Academy (showNeobrutalistDatePicker), no el Material
// violeta por defecto.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/core/theme/app_theme.dart';
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';

void main() {
  testWidgets('selector con paleta oficial, textos propios y fecha elegida', (
    tester,
  ) async {
    DateTime? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  picked = await showNeobrutalistDatePicker(
                    context: context,
                    initialDate: DateTime(2026, 12, 12),
                    firstDate: DateTime(2024),
                    lastDate: DateTime(2029),
                    helpText: 'NUEVA FECHA · PRUEBA 1',
                    confirmText: 'CONFIRMAR',
                    cancelText: 'CANCELAR',
                  );
                },
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('NUEVA FECHA · PRUEBA 1'), findsOneWidget);
    expect(find.text('CONFIRMAR'), findsOneWidget);
    expect(find.text('CANCELAR'), findsOneWidget);

    // Tema del diálogo: encabezado amarillo, fondo de superficie, sin el
    // tinte violeta de Material.
    final theme = Theme.of(tester.element(find.text('NUEVA FECHA · PRUEBA 1')));
    expect(theme.datePickerTheme.headerBackgroundColor, AppColors.accentYellow);
    expect(theme.datePickerTheme.backgroundColor, AppColors.surface);
    expect(theme.colorScheme.primary, AppColors.border);

    await tester.tap(find.text('19'));
    await tester.tap(find.text('CONFIRMAR'));
    await tester.pumpAndSettle();
    expect(picked, DateTime(2026, 12, 19));
  });

  testWidgets('cancelar no devuelve fecha', (tester) async {
    DateTime? picked = DateTime(2000);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                picked = await showNeobrutalistDatePicker(
                  context: context,
                  initialDate: DateTime(2026, 12, 12),
                  firstDate: DateTime(2024),
                  lastDate: DateTime(2029),
                  cancelText: 'CANCELAR',
                );
              },
              child: const Text('abrir'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CANCELAR'));
    await tester.pumpAndSettle();
    expect(picked, isNull);
  });
}
