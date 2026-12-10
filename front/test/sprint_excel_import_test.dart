import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/core/models/social_models.dart';
import 'package:taller_integracion_front/features/workspace/sprint_excel_import.dart';

const _gid = '11111111-1111-1111-1111-111111111111';

final _members = <GroupMember>[
  GroupMember(
    id: 'm1',
    groupId: _gid,
    userId: 'u-ana',
    role: 'admin',
    displayName: 'Ana Muñoz',
    email: 'ana.munoz@uct.cl',
  ),
  GroupMember(
    id: 'm2',
    groupId: _gid,
    userId: 'u-beto',
    role: 'member',
    displayName: 'Beto Rojas',
    email: 'brojas@uct.cl',
  ),
];

/// Construye un .xlsx mínimo real (zip + XML) con textos compartidos, texto
/// en línea, números y celdas salteadas, como lo escribiría Excel.
Uint8List buildXlsx({String sheetXml = _sheetXml}) {
  final zip = Archive();
  void add(String path, String text) {
    final bytes = utf8.encode(text);
    zip.addFile(ArchiveFile(path, bytes.length, bytes));
  }

  add('[Content_Types].xml', '<Types/>');
  add(
    'xl/workbook.xml',
    '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheets><sheet name="Tareas" sheetId="1" r:id="rId7"/></sheets></workbook>',
  );
  add(
    'xl/_rels/workbook.xml.rels',
    '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId7" Target="worksheets/tareas.xml"/></Relationships>',
  );
  add(
    'xl/sharedStrings.xml',
    '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<si><t>Tarea</t></si>'
        '<si><t>Integrante</t></si>'
        '<si><t>Estado</t></si>'
        '<si><r><t>Prio</t></r><r><t>ridad</t></r></si>'
        '<si><t>Horas</t></si>'
        '<si><t>Diseñar login</t></si>'
        '<si><t>ana.munoz@uct.cl</t></si>'
        '<si><t>En proceso</t></si>'
        '<si><t>Alta</t></si>'
        '</sst>',
  );
  add('xl/worksheets/tareas.xml', sheetXml);
  return Uint8List.fromList(ZipEncoder().encode(zip));
}

const _sheetXml =
    '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>'
    '<row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c>'
    '<c r="C1" t="s"><v>2</v></c><c r="D1" t="s"><v>3</v></c><c r="E1" t="s"><v>4</v></c></row>'
    '<row r="2"><c r="A2" t="s"><v>5</v></c><c r="B2" t="s"><v>6</v></c>'
    '<c r="C2" t="s"><v>7</v></c><c r="D2" t="s"><v>8</v></c><c r="E2"><v>2.5</v></c></row>'
    '<row r="4"><c r="A4" t="inlineStr"><is><t>Escribir tests</t></is></c>'
    '<c r="B4" t="inlineStr"><is><t>beto rojas</t></is></c><c r="E4"><v>3</v></c></row>'
    '</sheetData></worksheet>';

List<SpreadsheetRow> _rows(List<List<String>> cells) => [
  for (var i = 0; i < cells.length; i++) SpreadsheetRow(i + 1, cells[i]),
];

void main() {
  group('readSpreadsheetRows', () {
    test('lee un .xlsx real respetando columnas y números de fila', () {
      final rows = readSpreadsheetRows(buildXlsx(), 'sprint.xlsx');
      expect(rows.map((r) => r.number), [1, 2, 4]);
      expect(rows[0].cells, [
        'Tarea',
        'Integrante',
        'Estado',
        'Prioridad',
        'Horas',
      ]);
      expect(rows[1].cells, [
        'Diseñar login',
        'ana.munoz@uct.cl',
        'En proceso',
        'Alta',
        '2.5',
      ]);
      // C4 y D4 vacías: la columna E sigue en el índice 4.
      expect(rows[2].cells, ['Escribir tests', 'beto rojas', '', '', '3']);
    });

    test('lee CSV con ; y comillas', () {
      final csv =
          '﻿Tarea;Integrante;Horas\r\n'
          '"Revisar ""API""; v2";Beto Rojas;1,5\r\n';
      final rows = readSpreadsheetRows(
        Uint8List.fromList(utf8.encode(csv)),
        'tareas.CSV',
      );
      expect(rows, hasLength(2));
      expect(rows[1].cells, ['Revisar "API"; v2', 'Beto Rojas', '1,5']);
    });

    test('rechaza .xls, extensiones desconocidas, vacíos y zip dañado', () {
      final some = Uint8List.fromList([1, 2, 3]);
      expect(
        () => readSpreadsheetRows(some, 'viejo.xls'),
        throwsA(
          isA<SpreadsheetFormatException>().having(
            (e) => e.message,
            'message',
            contains('.xlsx'),
          ),
        ),
      );
      expect(
        () => readSpreadsheetRows(some, 'a.pdf'),
        throwsA(isA<SpreadsheetFormatException>()),
      );
      expect(
        () => readSpreadsheetRows(Uint8List(0), 'a.xlsx'),
        throwsA(isA<SpreadsheetFormatException>()),
      );
      expect(
        () => readSpreadsheetRows(some, 'a.xlsx'),
        throwsA(isA<SpreadsheetFormatException>()),
      );
    });
  });

  group('parseSprintImport', () {
    test('xlsx completo: mapea columnas y resuelve integrantes', () {
      final result = parseSprintImport(
        readSpreadsheetRows(buildXlsx(), 'sprint.xlsx'),
        _members,
      );
      expect(result.issues, isEmpty);
      expect(result.columns, {
        SprintImportColumn.title: 0,
        SprintImportColumn.member: 1,
        SprintImportColumn.status: 2,
        SprintImportColumn.priority: 3,
        SprintImportColumn.hours: 4,
      });
      expect(result.rows, hasLength(2));
      final first = result.rows[0];
      expect(first.rowNumber, 2);
      expect(first.title, 'Diseñar login');
      expect(first.member.userId, 'u-ana');
      expect(first.status, 'en_proceso');
      expect(first.priority, 'alta');
      expect(first.estimatedHours, 2.5);
      // Estado y prioridad vacíos toman los valores por defecto del backend.
      final second = result.rows[1];
      expect(second.member.userId, 'u-beto');
      expect(second.status, 'sin_empezar');
      expect(second.priority, 'media');
      expect(second.estimatedHours, 3);
    });

    test('encabezado tras filas de título y alias en otro orden', () {
      final result = parseSprintImport(
        _rows([
          ['Planificación Sprint 3'],
          [],
          ['Hrs', 'Responsable', 'Título', 'Status'],
          ['1', 'brojas', 'Deploy', 'Done'],
        ]),
        _members,
      );
      expect(result.issues, isEmpty);
      expect(result.rows.single.title, 'Deploy');
      expect(result.rows.single.member.userId, 'u-beto');
      expect(result.rows.single.status, 'listo');
      expect(result.rows.single.rowNumber, 4);
    });

    test(
      'filas vacías se omiten y filas inválidas se reportan sin importar',
      () {
        final result = parseSprintImport(
          _rows([
            ['Tarea', 'Integrante', 'Estado', 'Prioridad', 'Horas'],
            ['Ok', 'Ana Munoz', 'pendiente', 'baja', '2 h'],
            ['', '', '', '', ''],
            ['', 'Ana Muñoz', '', '', ''],
            ['X', 'Desconocido', '', '', ''],
            ['Y', 'Ana Muñoz', 'Volando', 'Crítica', 'mucho'],
            ['Z', 'Beto Rojas', '', '', '-1'],
            ['W' * 301, 'Beto Rojas', '', '', ''],
          ]),
          _members,
        );
        expect(result.rows, hasLength(1));
        expect(result.rows.single.priority, 'baja');
        expect(result.rows.single.status, 'pendiente');
        expect(result.rows.single.estimatedHours, 2);
        expect(result.skippedBlankRows, 1);
        final messages = result.issues.map((i) => i.toString()).toList();
        expect(messages, contains('Fila 4: falta el nombre de la tarea.'));
        expect(
          messages,
          contains('Fila 5: "Desconocido" no es integrante del grupo.'),
        );
        expect(messages.where((m) => m.startsWith('Fila 6:')), hasLength(3));
        expect(
          messages,
          contains('Fila 7: las horas no pueden ser negativas.'),
        );
        expect(messages.any((m) => m.startsWith('Fila 8:')), isTrue);
        expect(result.hasFatalIssue, isFalse);
      },
    );

    test('sin columnas obligatorias informa un error de planilla', () {
      final result = parseSprintImport(
        _rows([
          ['Nombre', 'Fecha'],
          ['a', 'b'],
        ]),
        _members,
      );
      expect(result.rows, isEmpty);
      expect(result.hasFatalIssue, isTrue);
      expect(result.issues.single.message, contains('"Tarea"'));
    });

    test('encabezados sin filas de datos', () {
      final result = parseSprintImport(
        _rows([
          ['Tarea', 'Integrante'],
          ['', ''],
        ]),
        _members,
      );
      expect(result.rows, isEmpty);
      expect(result.hasFatalIssue, isTrue);
    });

    test('integrante ambiguo exige correo', () {
      final dup = [
        ..._members,
        GroupMember(
          id: 'm3',
          groupId: _gid,
          userId: 'u-ana2',
          role: 'member',
          displayName: 'Ana Muñoz',
          email: 'otra.ana@uct.cl',
        ),
      ];
      final result = parseSprintImport(
        _rows([
          ['Tarea', 'Integrante'],
          ['A', 'Ana Muñoz'],
          ['B', 'otra.ana@uct.cl'],
        ]),
        dup,
      );
      expect(result.rows.single.member.userId, 'u-ana2');
      expect(result.issues.single.message, contains('varios integrantes'));
    });

    test('limita la cantidad de filas por importación', () {
      final result = parseSprintImport(
        _rows([
          ['Tarea', 'Integrante'],
          for (var i = 0; i <= sprintImportMaxRows; i++) ['T$i', 'Beto Rojas'],
        ]),
        _members,
      );
      expect(result.rows, isEmpty);
      expect(result.hasFatalIssue, isTrue);
    });
  });

  test('normalizadores', () {
    expect(normalizeImportStatus('EN PROGRESO'), 'en_proceso');
    expect(normalizeImportStatus('sin_empezar'), 'sin_empezar');
    expect(normalizeImportStatus('Terminada'), 'listo');
    expect(normalizeImportStatus('??'), isNull);
    expect(normalizeImportPriority('Medio'), 'media');
    expect(normalizeImportPriority('HIGH'), 'alta');
    expect(normalizeImportPriority('x'), isNull);
    expect(parseImportHours('1,25'), 1.25);
    expect(parseImportHours('4hrs'), 4);
    expect(parseImportHours('abc'), isNull);
  });
}
