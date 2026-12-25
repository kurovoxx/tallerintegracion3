import 'dart:io';

import 'package:flutter/services.dart';

/// La fuente de los tests es cuadrada; para saber si un texto cabe de verdad
/// hace falta la del celular, que viene con el SDK de Flutter.
Future<void> loadRoboto() async {
  final artifacts = File(Platform.resolvedExecutable).parent.parent.parent;
  final fonts = Directory('${artifacts.path}/material_fonts').listSync();
  final loader = FontLoader('Roboto');
  for (final weight in ['regular', 'medium', 'bold', 'black']) {
    final file = fonts.whereType<File>().firstWhere(
      (f) => f.path.toLowerCase().endsWith('roboto-$weight.ttf'),
    );
    loader.addFont(file.readAsBytes().then(ByteData.sublistView));
  }
  await loader.load();
}
