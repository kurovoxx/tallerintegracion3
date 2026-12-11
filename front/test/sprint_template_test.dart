// Verifica que la plantilla real que descarga la Hoja de Sprint
// («Ejemplo de Formato.xlsx») sea importable con el parser real.
//
// Si alguien edita el Excel y cambia los encabezados, deja celdas combinadas o
// usa otra hoja, este test falla antes de subir el cambio: es el contrato
// entre el asset y `sprint_excel_import.dart`.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/core/models/social_models.dart';
import 'package:taller_integracion_front/features/workspace/sprint_excel_import.dart';
import 'package:taller_integracion_front/features/workspace/sprint_template.dart';

GroupMember _member(int n) => GroupMember(
  id: 'm$n',
  groupId: 'g1',
  userId: 'u$n',
  role: 'member',
  displayName: 'Integrante $n',
  email: 'integrante$n@uct.cl',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('la plantilla del asset se lee y trae las filas de ejemplo', () async {
    final Uint8List bytes = await loadSprintTemplate();
    expect(bytes, isNotEmpty);

    final rows = readSpreadsheetRows(bytes, kSprintTemplateFileName);
    final result = parseSprintImport(rows, [_member(1), _member(2)]);

    expect(
      result.issues,
      isEmpty,
      reason: 'La plantilla no debe tener filas inválidas: '
          '${result.issues.map((i) => i.toString()).join(' | ')}',
    );
    expect(result.rows, hasLength(3));

    // Columnas detectadas: Tarea, Integrante, Prioridad y Horas.
    expect(result.columns.keys.toSet(), {
      SprintImportColumn.title,
      SprintImportColumn.member,
      SprintImportColumn.priority,
      SprintImportColumn.hours,
    });

    expect(result.rows.map((r) => r.title), [
      'Ejemplo Tarea 1',
      'Ejemplo Tarea 2',
      'Ejemplo Tarea 3',
    ]);
    // Sin columna Estado: el backend recibe el estado inicial.
    expect(result.rows.map((r) => r.status), everyElement('sin_empezar'));
    expect(result.rows.map((r) => r.priority), ['alta', 'media', 'baja']);
    expect(result.rows.map((r) => r.estimatedHours), [0.5, 1.0, 2.0]);
  });

  test('los encabezados del asset son alias aceptados por el parser', () async {
    final rows = readSpreadsheetRows(
      await loadSprintTemplate(),
      kSprintTemplateFileName,
    );
    final header = rows.firstWhere(
      (row) =>
          !row.isBlank &&
          row.cells.any((c) => normalizeImportText(c) == 'tarea'),
    );
    for (final cell in header.cells) {
      final normalized = normalizeImportText(cell);
      if (normalized.isEmpty) continue;
      final known = sprintImportHeaderAliases.values.any(
        (aliases) => aliases.contains(normalized),
      );
      expect(known, isTrue, reason: 'Cabecera desconocida: "$cell"');
    }
  });

  test('la descarga usa nombre y MIME de Excel', () {
    expect(kSprintTemplateFileName.toLowerCase(), endsWith('.xlsx'));
    expect(kSprintTemplateMimeType, contains('spreadsheetml.sheet'));
    expect(kSprintTemplateAsset, contains(kSprintTemplateFileName));
  });
}
