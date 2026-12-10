// Ruta: front/lib/features/workspace/sprint_import_dialog.dart
//
// Vista previa y confirmación de una importación de tareas desde planilla.
// Muestra el mapeo de columnas detectado, las filas válidas que se crearán
// y los errores por fila (que NO se importan). Devuelve true solo si el
// usuario confirma y hay al menos una fila válida.

import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/neobrutalism.dart';
import 'sprint_excel_import.dart';

/// Archivo elegido por el usuario (nombre + bytes).
typedef PickedSpreadsheet = ({String name, Uint8List bytes});

/// Selector inyectable: los tests lo reemplazan para no abrir diálogos nativos.
typedef SprintSpreadsheetPicker = Future<PickedSpreadsheet?> Function();

/// Límite de tamaño del archivo a importar.
const sprintImportMaxFileBytes = 5 * 1024 * 1024;

/// Abre el selector nativo filtrado a .xlsx/.csv.
Future<PickedSpreadsheet?> pickSprintSpreadsheet() async {
  final file = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(
        label: 'Planilla',
        extensions: sprintImportExtensions,
        mimeTypes: [
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
          'text/csv',
        ],
        uniformTypeIdentifiers: [
          'org.openxmlformats.spreadsheetml.sheet',
          'public.comma-separated-values-text',
        ],
      ),
    ],
  );
  if (file == null) return null;
  if (await file.length() > sprintImportMaxFileBytes) {
    throw const SpreadsheetFormatException(
      'El archivo supera el límite de 5 MB.',
    );
  }
  return (name: file.name, bytes: await file.readAsBytes());
}

const _statusLabels = <String, String>{
  'sin_empezar': 'Sin empezar',
  'pendiente': 'Pendiente',
  'en_proceso': 'En proceso',
  'listo': 'Listo',
};

const _priorityLabels = <String, String>{
  'alta': 'Alta',
  'media': 'Media',
  'baja': 'Baja',
};

Future<bool> showSprintImportPreview(
  BuildContext context, {
  required String fileName,
  required SprintImportResult result,
}) async {
  final count = result.rows.length;
  final canImport = count > 0 && !result.hasFatalIssue;
  final ok = await showNeobrutalistDialog<bool>(
    context: context,
    dialog: NeobrutalistDialog(
      title: 'IMPORTAR TAREAS',
      maxWidth: 640,
      cancelLabel: canImport ? 'Cancelar' : 'Cerrar',
      confirmLabel: canImport
          ? 'IMPORTAR $count ${count == 1 ? 'TAREA' : 'TAREAS'}'
          : null,
      closeOnConfirm: false,
      onConfirm: () => Navigator.of(context).pop(true),
      content: SprintImportPreview(fileName: fileName, result: result),
    ),
  );
  return ok == true;
}

class SprintImportPreview extends StatelessWidget {
  const SprintImportPreview({
    super.key,
    required this.fileName,
    required this.result,
  });

  final String fileName;
  final SprintImportResult result;

  @override
  Widget build(BuildContext context) {
    final rowIssues = result.issues.where((i) => i.rowNumber != null).toList();
    final invalidRows = rowIssues.map((i) => i.rowNumber).toSet().length;
    final sheetIssues = result.issues.where((i) => i.rowNumber == null);
    return Column(
      key: const ValueKey('sprint-import-preview'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          fileName,
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 13,
            color: AppColors.text,
          ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        Text(
          '${result.rows.length} válidas · $invalidRows con errores · '
          '${result.skippedBlankRows} vacías omitidas',
          key: const ValueKey('sprint-import-summary'),
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: AppColors.mutedStrong,
          ),
        ),
        if (result.columns.isNotEmpty) ...[
          const SizedBox(height: AppDimens.spaceMd),
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            children: [
              for (final column in SprintImportColumn.values)
                _ColumnChip(
                  label: sprintImportColumnLabel(column),
                  index: result.columns[column],
                ),
            ],
          ),
        ],
        for (final issue in sheetIssues) ...[
          const SizedBox(height: AppDimens.spaceMd),
          _IssueText(issue.toString()),
        ],
        if (result.rows.isNotEmpty) ...[
          const SizedBox(height: AppDimens.spaceLg),
          const _SectionLabel('SE CREARÁN'),
          const SizedBox(height: AppDimens.spaceSm),
          for (final row in result.rows) _RowCard(row: row),
        ],
        if (rowIssues.isNotEmpty) ...[
          const SizedBox(height: AppDimens.spaceLg),
          const _SectionLabel('FILAS CON ERRORES (NO SE IMPORTARÁN)'),
          const SizedBox(height: AppDimens.spaceSm),
          for (final issue in rowIssues) _IssueText(issue.toString()),
        ],
      ],
    );
  }
}

String _columnLetter(int index) {
  var n = index + 1;
  var out = '';
  while (n > 0) {
    final rem = (n - 1) % 26;
    out = String.fromCharCode(65 + rem) + out;
    n = (n - 1) ~/ 26;
  }
  return out;
}

class _ColumnChip extends StatelessWidget {
  const _ColumnChip({required this.label, required this.index});
  final String label;
  final int? index;

  @override
  Widget build(BuildContext context) {
    final found = index != null;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: found ? AppColors.surfaceLow : AppColors.surface,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: Text(
        found
            ? '$label → col. ${_columnLetter(index!)}'
            : '$label → por defecto',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          color: found ? AppColors.text : AppColors.muted,
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w900,
      letterSpacing: 0.6,
      color: AppColors.text,
    ),
  );
}

class _RowCard extends StatelessWidget {
  const _RowCard({required this.row});
  final SprintImportRow row;

  @override
  Widget build(BuildContext context) {
    final hours = row.estimatedHours == row.estimatedHours.roundToDouble()
        ? row.estimatedHours.toStringAsFixed(0)
        : row.estimatedHours.toStringAsFixed(2);
    return Container(
      margin: const EdgeInsets.only(bottom: AppDimens.spaceSm),
      padding: const EdgeInsets.all(AppDimens.spaceMd),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            row.title,
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 13,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'Fila ${row.rowNumber} · ${row.member.displayLabel} · '
            '${_statusLabels[row.status] ?? row.status} · '
            'Prioridad ${_priorityLabels[row.priority] ?? row.priority} · '
            '$hours h',
            style: TextStyle(fontSize: 11.5, color: AppColors.mutedStrong),
          ),
        ],
      ),
    );
  }
}

class _IssueText extends StatelessWidget {
  const _IssueText(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.error_outline_rounded, size: 14, color: AppColors.error),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.error,
            ),
          ),
        ),
      ],
    ),
  );
}
