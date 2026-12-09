// Ruta: front/lib/features/workspace/sprint_excel_import.dart
//
// Importación de tareas a la Hoja de Sprint desde una planilla.
// Lógica pura (sin widgets) para poder probarla de forma aislada:
//   1. [readSpreadsheetRows] convierte los bytes de un .xlsx o .csv en filas
//      de texto conservando el número de fila real de la planilla.
//   2. [parseSprintImport] detecta la fila de encabezados, mapea columnas
//      (tarea, responsable, estado, prioridad, horas) y valida cada fila
//      contra los miembros reales del grupo y el contrato del backend
//      (back/social/internal/handler/http/sprint_handler.go
//      CreateSprintTaskRequest: title<=300, priority alta|media|baja,
//      status sin_empezar|pendiente|en_proceso|listo, estimated_hours>=0).
//
// El formato .xls (binario antiguo de Excel) no se soporta: requeriría una
// dependencia pesada. Se informa al usuario que lo guarde como .xlsx o .csv.

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../../core/models/social_models.dart';

/// Extensiones aceptadas por el selector de archivos.
const sprintImportExtensions = <String>['xlsx', 'csv'];

/// Máximo de caracteres del título aceptado por el backend.
const sprintImportMaxTitleLength = 300;

/// Máximo de filas de datos por importación (evita ráfagas enormes de POST).
const sprintImportMaxRows = 200;

/// Error de lectura del archivo con un mensaje listo para mostrar.
class SpreadsheetFormatException implements Exception {
  const SpreadsheetFormatException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Fila leída de la planilla. [number] es el número visible en Excel (1-based).
class SpreadsheetRow {
  const SpreadsheetRow(this.number, this.cells);
  final int number;
  final List<String> cells;

  bool get isBlank => cells.every((c) => c.trim().isEmpty);
}

// ---------------------------------------------------------------------------
// Lectura de archivos
// ---------------------------------------------------------------------------

/// Lee las filas de un archivo .xlsx o .csv según su extensión.
/// Lanza [SpreadsheetFormatException] con un mensaje claro si no se puede.
List<SpreadsheetRow> readSpreadsheetRows(Uint8List bytes, String fileName) {
  final lower = fileName.toLowerCase().trim();
  if (bytes.isEmpty) {
    throw const SpreadsheetFormatException('El archivo está vacío.');
  }
  if (lower.endsWith('.xls')) {
    throw const SpreadsheetFormatException(
      'El formato .xls antiguo no es compatible. '
      'Guarda la planilla como .xlsx o .csv e inténtalo de nuevo.',
    );
  }
  if (lower.endsWith('.csv')) return _readCsv(bytes);
  if (lower.endsWith('.xlsx')) return _readXlsx(bytes);
  throw const SpreadsheetFormatException(
    'Formato no soportado. Usa un archivo .xlsx o .csv.',
  );
}

List<SpreadsheetRow> _readXlsx(Uint8List bytes) {
  final Archive zip;
  try {
    zip = ZipDecoder().decodeBytes(bytes);
  } catch (_) {
    throw const SpreadsheetFormatException(
      'No se pudo abrir el archivo .xlsx (¿está dañado o protegido?).',
    );
  }
  final sheetPath = _firstSheetPath(zip);
  final sheetXml = _readZipText(zip, sheetPath);
  if (sheetXml == null) {
    throw const SpreadsheetFormatException(
      'El archivo .xlsx no contiene ninguna hoja de cálculo.',
    );
  }
  final shared = _readSharedStrings(zip);
  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(sheetXml);
  } catch (_) {
    throw const SpreadsheetFormatException(
      'La hoja de cálculo del .xlsx tiene un formato inválido.',
    );
  }

  final rows = <SpreadsheetRow>[];
  var fallbackRowNumber = 0;
  for (final rowEl in _elements(doc, 'row')) {
    final rowNumber =
        int.tryParse(rowEl.getAttribute('r') ?? '') ?? fallbackRowNumber + 1;
    fallbackRowNumber = rowNumber;
    final cells = <String>[];
    var nextColumn = 0;
    for (final cell in rowEl.childElements.where((e) => e.localName == 'c')) {
      final ref = cell.getAttribute('r');
      final column = ref == null ? nextColumn : _columnIndex(ref);
      nextColumn = column + 1;
      while (cells.length < column) {
        cells.add('');
      }
      cells.add(_cellText(cell, shared));
    }
    rows.add(SpreadsheetRow(rowNumber, cells));
  }
  return rows;
}

/// Ruta de la primera hoja según workbook.xml + sus relaciones; si algo
/// falta, usa la ruta convencional.
String _firstSheetPath(Archive zip) {
  const fallback = 'xl/worksheets/sheet1.xml';
  final workbook = _readZipText(zip, 'xl/workbook.xml');
  final rels = _readZipText(zip, 'xl/_rels/workbook.xml.rels');
  if (workbook == null || rels == null) return fallback;
  try {
    final sheet = _elements(XmlDocument.parse(workbook), 'sheet').firstOrNull;
    final relId = sheet?.attributes
        .where((a) => a.localName == 'id')
        .map((a) => a.value)
        .firstOrNull;
    if (relId == null) return fallback;
    final rel = _elements(
      XmlDocument.parse(rels),
      'Relationship',
    ).where((r) => r.getAttribute('Id') == relId).firstOrNull;
    final target = rel?.getAttribute('Target');
    if (target == null || target.isEmpty) return fallback;
    if (target.startsWith('/')) return target.substring(1);
    return 'xl/$target';
  } catch (_) {
    return fallback;
  }
}

List<String> _readSharedStrings(Archive zip) {
  final text = _readZipText(zip, 'xl/sharedStrings.xml');
  if (text == null) return const [];
  try {
    return _elements(
      XmlDocument.parse(text),
      'si',
    ).map(_richText).toList(growable: false);
  } catch (_) {
    throw const SpreadsheetFormatException(
      'Los textos del .xlsx tienen un formato inválido.',
    );
  }
}

String _cellText(XmlElement cell, List<String> shared) {
  final type = cell.getAttribute('t');
  if (type == 'inlineStr') {
    final inline = cell.childElements
        .where((e) => e.localName == 'is')
        .firstOrNull;
    return inline == null ? '' : _richText(inline);
  }
  final value = cell.childElements
      .where((e) => e.localName == 'v')
      .firstOrNull
      ?.innerText;
  if (value == null) return '';
  if (type == 's') {
    final index = int.tryParse(value.trim());
    if (index == null || index < 0 || index >= shared.length) return '';
    return shared[index];
  }
  if (type == 'b') return value.trim() == '1' ? 'TRUE' : 'FALSE';
  return value;
}

/// Texto de un `<si>`/`<is>`, uniendo los fragmentos `<t>` con formato y omitiendo
/// las guías fonéticas (`<rPh>`).
String _richText(XmlElement element) {
  final buffer = StringBuffer();
  for (final t in _elements(element, 't')) {
    final parent = t.parentElement;
    if (parent != null && parent.localName == 'rPh') continue;
    buffer.write(t.innerText);
  }
  return buffer.toString();
}

/// "C12" -> 2 (0-based). Ignora los dígitos de la fila.
int _columnIndex(String ref) {
  var index = 0;
  for (final unit in ref.toUpperCase().codeUnits) {
    if (unit < 65 || unit > 90) break;
    index = index * 26 + (unit - 64);
  }
  return index == 0 ? 0 : index - 1;
}

/// Elementos por nombre local: tolera hojas escritas con prefijos (x:row).
Iterable<XmlElement> _elements(XmlNode root, String localName) => root
    .descendants
    .whereType<XmlElement>()
    .where((e) => e.localName == localName);

String? _readZipText(Archive zip, String path) {
  final file = zip.findFile(path);
  if (file == null || !file.isFile) return null;
  // Defensa ante archivos comprimidos maliciosos ("zip bombs").
  if (file.size > 20 * 1024 * 1024) {
    throw const SpreadsheetFormatException(
      'El contenido del .xlsx es demasiado grande para importarse.',
    );
  }
  return utf8.decode(file.content, allowMalformed: true);
}

/// CSV con separador detectado (`;` es habitual en Excel en español, o `,`)
/// y comillas dobles según RFC 4180.
List<SpreadsheetRow> _readCsv(Uint8List bytes) {
  var text = utf8.decode(bytes, allowMalformed: true);
  if (text.startsWith('﻿')) text = text.substring(1);
  final firstLine = text.split(RegExp(r'\r?\n')).first;
  final separator =
      ';'.allMatches(firstLine).length > ','.allMatches(firstLine).length
      ? ';'
      : ',';

  final rows = <SpreadsheetRow>[];
  var cells = <String>[];
  final field = StringBuffer();
  var inQuotes = false;
  var line = 1;
  var rowStartLine = 1;

  void endRow() {
    cells.add(field.toString());
    field.clear();
    rows.add(SpreadsheetRow(rowStartLine, cells));
    cells = <String>[];
  }

  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    if (inQuotes) {
      if (ch == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          field.write('"');
          i++;
        } else {
          inQuotes = false;
        }
      } else {
        if (ch == '\n') line++;
        field.write(ch);
      }
    } else if (ch == '"') {
      inQuotes = true;
    } else if (ch == separator) {
      cells.add(field.toString());
      field.clear();
    } else if (ch == '\r') {
      continue;
    } else if (ch == '\n') {
      endRow();
      line++;
      rowStartLine = line;
    } else {
      field.write(ch);
    }
  }
  if (field.isNotEmpty || cells.isNotEmpty) endRow();
  return rows;
}

// ---------------------------------------------------------------------------
// Mapeo de columnas y validación
// ---------------------------------------------------------------------------

/// Columnas reconocidas en la fila de encabezados.
enum SprintImportColumn { title, member, status, priority, hours }

/// Encabezados aceptados (normalizados: minúsculas, sin tildes ni signos).
const Map<SprintImportColumn, List<String>> sprintImportHeaderAliases = {
  SprintImportColumn.title: [
    'tarea',
    'titulo',
    'title',
    'task',
    'nombre tarea',
    'nombre de la tarea',
    'descripcion',
  ],
  SprintImportColumn.member: [
    'integrante',
    'responsable',
    'asignado',
    'asignado a',
    'miembro',
    'encargado',
    'correo',
    'email',
    'assignee',
  ],
  SprintImportColumn.status: ['estado', 'status'],
  SprintImportColumn.priority: ['prioridad', 'priority'],
  SprintImportColumn.hours: [
    'horas',
    'horas estimadas',
    'estimacion',
    'estimado',
    'estimadas',
    'hrs',
    'hours',
    'estimated hours',
  ],
};

/// Etiqueta legible de cada columna para la vista previa y los errores.
String sprintImportColumnLabel(SprintImportColumn column) => switch (column) {
  SprintImportColumn.title => 'Tarea',
  SprintImportColumn.member => 'Integrante',
  SprintImportColumn.status => 'Estado',
  SprintImportColumn.priority => 'Prioridad',
  SprintImportColumn.hours => 'Horas',
};

/// Fila válida, lista para enviarse a POST /groups/:id/sprint-sheet.
class SprintImportRow {
  const SprintImportRow({
    required this.rowNumber,
    required this.title,
    required this.member,
    required this.priority,
    required this.status,
    required this.estimatedHours,
  });

  final int rowNumber;
  final String title;
  final GroupMember member;

  /// Valores del contrato backend: alta|media|baja.
  final String priority;

  /// Valores del contrato backend: sin_empezar|pendiente|en_proceso|listo.
  final String status;
  final double estimatedHours;
}

/// Error de una fila concreta (o de la planilla si [rowNumber] es null).
class SprintImportIssue {
  const SprintImportIssue(this.rowNumber, this.message);
  final int? rowNumber;
  final String message;

  @override
  String toString() =>
      rowNumber == null ? message : 'Fila $rowNumber: $message';
}

class SprintImportResult {
  const SprintImportResult({
    required this.rows,
    required this.issues,
    required this.columns,
    required this.skippedBlankRows,
  });

  final List<SprintImportRow> rows;
  final List<SprintImportIssue> issues;

  /// Columna detectada -> índice (0-based) en la planilla.
  final Map<SprintImportColumn, int> columns;
  final int skippedBlankRows;

  /// true si la planilla misma es inutilizable (sin encabezados, etc.).
  bool get hasFatalIssue => issues.any((i) => i.rowNumber == null);
}

/// Detecta encabezados en las primeras filas no vacías y valida cada fila.
/// Las filas totalmente vacías se omiten sin error; las inválidas se
/// reportan con su número de fila y nunca se importan.
SprintImportResult parseSprintImport(
  List<SpreadsheetRow> sheet,
  List<GroupMember> members,
) {
  final nonBlank = sheet.where((r) => !r.isBlank).toList();
  SpreadsheetRow? headerRow;
  var columns = <SprintImportColumn, int>{};
  // El encabezado puede venir tras un título o notas: miramos las 5 primeras.
  for (final row in nonBlank.take(5)) {
    final detected = _detectColumns(row.cells);
    if (detected.containsKey(SprintImportColumn.title) &&
        detected.containsKey(SprintImportColumn.member)) {
      headerRow = row;
      columns = detected;
      break;
    }
  }
  if (headerRow == null) {
    return const SprintImportResult(
      rows: [],
      issues: [
        SprintImportIssue(
          null,
          'No se encontró la fila de encabezados. La planilla debe tener al '
          'menos las columnas "Tarea" e "Integrante" (opcionales: "Estado", '
          '"Prioridad", "Horas").',
        ),
      ],
      columns: {},
      skippedBlankRows: 0,
    );
  }

  final dataRows = sheet.where((r) => r.number > headerRow!.number).toList();
  final rows = <SprintImportRow>[];
  final issues = <SprintImportIssue>[];
  var blank = 0;
  var dataCount = 0;
  for (final row in dataRows) {
    if (row.isBlank) {
      blank++;
      continue;
    }
    dataCount++;
    if (dataCount > sprintImportMaxRows) {
      issues.add(
        SprintImportIssue(
          null,
          'La planilla supera el máximo de $sprintImportMaxRows tareas por '
          'importación. Divide el archivo en partes más pequeñas.',
        ),
      );
      return SprintImportResult(
        rows: const [],
        issues: issues,
        columns: columns,
        skippedBlankRows: blank,
      );
    }
    final parsed = _parseRow(row, columns, members);
    if (parsed.$1 != null) rows.add(parsed.$1!);
    issues.addAll(parsed.$2);
  }
  if (dataCount == 0) {
    issues.add(
      const SprintImportIssue(
        null,
        'La planilla no tiene filas de tareas bajo los encabezados.',
      ),
    );
  }
  return SprintImportResult(
    rows: rows,
    issues: issues,
    columns: columns,
    skippedBlankRows: blank,
  );
}

Map<SprintImportColumn, int> _detectColumns(List<String> cells) {
  final result = <SprintImportColumn, int>{};
  for (var i = 0; i < cells.length; i++) {
    final header = normalizeImportText(cells[i]);
    if (header.isEmpty) continue;
    for (final entry in sprintImportHeaderAliases.entries) {
      if (result.containsKey(entry.key)) continue;
      if (entry.value.contains(header)) {
        result[entry.key] = i;
        break;
      }
    }
  }
  return result;
}

(SprintImportRow?, List<SprintImportIssue>) _parseRow(
  SpreadsheetRow row,
  Map<SprintImportColumn, int> columns,
  List<GroupMember> members,
) {
  String cell(SprintImportColumn c) {
    final index = columns[c];
    if (index == null || index >= row.cells.length) return '';
    return row.cells[index].trim();
  }

  final errors = <String>[];

  final title = cell(SprintImportColumn.title).replaceAll(RegExp(r'\s+'), ' ');
  if (title.isEmpty) {
    errors.add('falta el nombre de la tarea.');
  } else if (title.length > sprintImportMaxTitleLength) {
    errors.add(
      'el nombre de la tarea supera los $sprintImportMaxTitleLength '
      'caracteres.',
    );
  }

  final memberText = cell(SprintImportColumn.member);
  GroupMember? member;
  if (memberText.isEmpty) {
    errors.add('falta el integrante asignado.');
  } else {
    final matches = matchGroupMembers(memberText, members);
    if (matches.isEmpty) {
      errors.add('"$memberText" no es integrante del grupo.');
    } else if (matches.length > 1) {
      errors.add(
        '"$memberText" coincide con varios integrantes; usa su correo.',
      );
    } else {
      member = matches.single;
    }
  }

  final statusText = cell(SprintImportColumn.status);
  final status = statusText.isEmpty
      ? 'sin_empezar'
      : normalizeImportStatus(statusText);
  if (status == null) {
    errors.add(
      'estado "$statusText" inválido (usa Sin empezar, Pendiente, '
      'En proceso o Listo).',
    );
  }

  final priorityText = cell(SprintImportColumn.priority);
  final priority = priorityText.isEmpty
      ? 'media'
      : normalizeImportPriority(priorityText);
  if (priority == null) {
    errors.add('prioridad "$priorityText" inválida (usa Alta, Media o Baja).');
  }

  final hoursText = cell(SprintImportColumn.hours);
  double? hours = 0;
  if (hoursText.isNotEmpty) {
    hours = parseImportHours(hoursText);
    if (hours == null) {
      errors.add('horas "$hoursText" no es un número válido.');
    } else if (hours < 0) {
      errors.add('las horas no pueden ser negativas.');
    } else if (hours > 999) {
      errors.add('las horas estimadas superan el máximo de 999.');
    }
  }

  if (errors.isNotEmpty) {
    return (null, [for (final e in errors) SprintImportIssue(row.number, e)]);
  }
  return (
    SprintImportRow(
      rowNumber: row.number,
      title: title,
      member: member!,
      priority: priority!,
      status: status!,
      // El backend guarda 2 decimales.
      estimatedHours: (hours! * 100).roundToDouble() / 100,
    ),
    const <SprintImportIssue>[],
  );
}

/// Minúsculas, sin tildes, sin signos y con espacios simples.
String normalizeImportText(String value) {
  const from = 'áàäâãéèëêíìïîóòöôõúùüûñç';
  const to = 'aaaaaeeeeiiiiooooouuuunc';
  final buffer = StringBuffer();
  for (final ch in value.toLowerCase().trim().split('')) {
    final i = from.indexOf(ch);
    buffer.write(i >= 0 ? to[i] : ch);
  }
  return buffer
      .toString()
      .replaceAll(RegExp(r'[_\-.:()/]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// Texto libre -> valor de estado del backend, o null si no se reconoce.
String? normalizeImportStatus(String value) {
  switch (normalizeImportText(value)) {
    case 'sin empezar':
    case 'no iniciada':
    case 'no iniciado':
    case 'por hacer':
    case 'todo':
    case 'to do':
    case 'nueva':
      return 'sin_empezar';
    case 'pendiente':
    case 'bloqueada':
    case 'bloqueado':
      return 'pendiente';
    case 'en proceso':
    case 'en progreso':
    case 'en curso':
    case 'haciendo':
    case 'in progress':
    case 'doing':
      return 'en_proceso';
    case 'listo':
    case 'lista':
    case 'hecho':
    case 'hecha':
    case 'terminado':
    case 'terminada':
    case 'completado':
    case 'completada':
    case 'finalizado':
    case 'finalizada':
    case 'done':
      return 'listo';
  }
  return null;
}

/// Texto libre -> alta|media|baja, o null si no se reconoce.
String? normalizeImportPriority(String value) {
  switch (normalizeImportText(value)) {
    case 'alta':
    case 'alto':
    case 'high':
    case 'urgente':
      return 'alta';
    case 'media':
    case 'medio':
    case 'normal':
    case 'medium':
      return 'media';
    case 'baja':
    case 'bajo':
    case 'low':
      return 'baja';
  }
  return null;
}

/// "2,5", "2.5", "3 h", "4hrs" -> número. null si no es numérico.
double? parseImportHours(String value) {
  final cleaned = value
      .toLowerCase()
      .replaceAll(RegExp(r'\s*(horas|hora|hrs|hr|h)\s*$'), '')
      .replaceAll(',', '.')
      .trim();
  if (cleaned.isEmpty) return null;
  return double.tryParse(cleaned);
}

/// Integrantes que coinciden con el texto: correo exacto, nombre visible
/// exacto (sin tildes ni mayúsculas) o parte local del correo.
List<GroupMember> matchGroupMembers(String text, List<GroupMember> members) {
  final needle = normalizeImportText(text);
  if (needle.isEmpty) return const [];
  bool emailMatch(GroupMember m) =>
      (m.email ?? '').trim().toLowerCase() == text.trim().toLowerCase();
  final byEmail = members.where(emailMatch).toList();
  if (byEmail.isNotEmpty) return byEmail;
  final byName = members
      .where((m) => normalizeImportText(m.displayName ?? '') == needle)
      .toList();
  if (byName.isNotEmpty) return byName;
  return members.where((m) {
    final email = (m.email ?? '').trim().toLowerCase();
    final at = email.indexOf('@');
    return at > 0 && normalizeImportText(email.substring(0, at)) == needle;
  }).toList();
}
