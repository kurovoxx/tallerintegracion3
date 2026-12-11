// Ruta: front/lib/features/workspace/sprint_template.dart
//
// Plantilla de ejemplo para «Importar Excel» de la Hoja de Sprint.
//
// El archivo vive en assets/ y se descarga tal cual (sin transformarlo): el
// usuario lo abre en Excel/LibreOffice, reemplaza los integrantes por los de
// su grupo y lo sube con «Importar Excel». El formato que espera el parser
// está en sprint_excel_import.dart (columnas Tarea e Integrante obligatorias;
// Estado, Prioridad y Horas opcionales).
//
// Se mantiene separado de la pantalla para poder probarlo sin abrir diálogos
// nativos y para que la ruta del asset viva en un solo lugar.

import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

import '../notes/attachment_bytes_opener.dart' show saveAttachmentBytes;

/// Asset registrado en pubspec.yaml.
const String kSprintTemplateAsset = 'assets/Ejemplo de Formato.xlsx';

/// Nombre con el que se guarda/descarga (el que verá el usuario).
const String kSprintTemplateFileName = 'Ejemplo de Formato.xlsx';

/// MIME oficial de .xlsx (lo usan el blob del navegador y el guardado nativo).
const String kSprintTemplateMimeType =
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

/// Carga inyectable (pruebas): por defecto, el asset real.
typedef SprintTemplateLoader = Future<Uint8List> Function();

/// Descarga inyectable (pruebas): por defecto, la descarga por plataforma.
typedef SprintTemplateSaver =
    Future<String?> Function(Uint8List bytes, String fileName, String mimeType);

/// Carga la plantilla desde el bundle de la app.
Future<Uint8List> loadSprintTemplate() async {
  final data = await rootBundle.load(kSprintTemplateAsset);
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

/// Descarga la plantilla: blob en web, Descargas/Documentos en escritorio.
/// Devuelve el nombre guardado, o null si la plataforma no pudo escribirla.
Future<String?> saveSprintTemplate(
  Uint8List bytes,
  String fileName,
  String mimeType,
) => saveAttachmentBytes(bytes, fileName, mimeType);
