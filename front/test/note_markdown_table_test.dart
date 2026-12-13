import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/features/notes/note_live_editor.dart';
import 'package:taller_integracion_front/features/notes/note_markdown_body.dart';

/// Tabla de 10 columnas con celdas largas: mucho más ancha que cualquier
/// panel de vista previa.
String _wideTable({int rows = 3}) {
  const columns = 10;
  final header = [for (var c = 1; c <= columns; c++) 'Columna $c'];
  final buf = StringBuffer()
    ..writeln('| ${header.join(' | ')} |')
    ..writeln('|${List.filled(columns, ' --- ').join('|')}|');
  for (var r = 1; r <= rows; r++) {
    buf.writeln(
      '| ${[for (var c = 1; c <= columns; c++) 'Fila $r col $c con texto bastante largo'].join(' | ')} |',
    );
  }
  return buf.toString();
}

Future<void> _pumpBody(
  WidgetTester tester,
  String content, {
  Size size = const Size(420, 900),
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: NoteMarkdownBody(content: content),
        ),
      ),
    ),
  );
}

void main() {
  group('parser de tablas', () {
    test('reconoce filas delimitadoras GFM y rechaza separadores', () {
      expect(isMarkdownTableDelimiter('| --- | :---: | ---: |'), isTrue);
      expect(isMarkdownTableDelimiter('---|---'), isTrue);
      expect(isMarkdownTableDelimiter('|:-|'), isTrue);
      expect(isMarkdownTableDelimiter('---'), isFalse);
      expect(isMarkdownTableDelimiter('| a | b |'), isFalse);
      expect(isMarkdownTableDelimiter('| -- x |'), isFalse);
    });

    test('separa celdas respetando barras escapadas y código inline', () {
      expect(splitMarkdownTableRow('| a | b |'), ['a', 'b']);
      expect(splitMarkdownTableRow('a|b'), ['a', 'b']);
      expect(splitMarkdownTableRow(r'| a \| b | c |'), ['a | b', 'c']);
      expect(splitMarkdownTableRow('| `x|y` | z |'), ['`x|y`', 'z']);
      expect(splitMarkdownTableRow('| a |  |'), ['a', '']);
    });

    test('lee la alineación de cada columna', () {
      expect(markdownTableAlignments('| :--- | :---: | ---: | --- |'), [
        TextAlign.left,
        TextAlign.center,
        TextAlign.right,
        TextAlign.left,
      ]);
    });
  });

  testWidgets('renderiza una tabla con encabezado, celdas y formato inline', (
    tester,
  ) async {
    await _pumpBody(
      tester,
      'Antes\n\n'
      '| Tema | Estado | Horas |\n'
      '| :--- | :---: | ---: |\n'
      '| **Grafos** | listo | 4 |\n'
      '| Flujo | pendiente |\n'
      '\nDespués',
    );

    expect(find.byKey(const Key('note-markdown-table')), findsOneWidget);
    expect(find.byType(Table), findsOneWidget);
    // Sin barras crudas: las celdas se pintan como texto propio.
    expect(find.textContaining('|'), findsNothing);
    expect(find.text('Tema'), findsOneWidget);
    expect(find.text('Grafos'), findsOneWidget);
    expect(find.text('pendiente'), findsOneWidget);
    expect(find.text('Antes'), findsOneWidget);
    expect(find.text('Después'), findsOneWidget);

    final table = tester.widget<Table>(find.byType(Table));
    expect(table.children, hasLength(3));
    // La fila corta se completa hasta el número de columnas del encabezado.
    expect(table.children.every((r) => r.children.length == 3), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tabla ancha usa scroll horizontal sin desbordar el panel', (
    tester,
  ) async {
    await _pumpBody(tester, '# Comparación\n\n${_wideTable()}\nFin del apunte');
    expect(tester.takeException(), isNull);

    final scroll = find.byKey(const Key('note-markdown-table-scroll'));
    expect(scroll, findsOneWidget);
    final view = tester.widget<SingleChildScrollView>(scroll);
    expect(view.scrollDirection, Axis.horizontal);

    // El marco de la tabla no supera el ancho disponible (420 - 2*16).
    final frame = tester.getRect(find.byKey(const Key('note-markdown-table')));
    expect(frame.width, lessThanOrEqualTo(388.0 + 0.1));

    // El contenido sí es más ancho: hay recorrido horizontal.
    final position = view.controller!.position;
    expect(position.maxScrollExtent, greaterThan(0));
    expect(find.byType(Scrollbar), findsOneWidget);

    // Arrastrar hacia la izquierda desplaza la tabla, no la página.
    await tester.drag(scroll, const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0));
    expect(find.text('Fin del apunte'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('celdas largas hacen salto de línea con ancho tope', (
    tester,
  ) async {
    final longText = List.filled(40, 'palabra').join(' ');
    await _pumpBody(tester, '| Nota |\n| --- |\n| $longText |\n');
    expect(tester.takeException(), isNull);
    final cell = tester.getSize(find.text(longText));
    // Ancho tope de columna (280) menos el padding horizontal de la celda.
    expect(cell.width, lessThanOrEqualTo(280));
    expect(cell.height, greaterThan(40));
  });

  testWidgets('celdas con LaTeX inline y código se renderizan sin errores', (
    tester,
  ) async {
    await _pumpBody(
      tester,
      '| Fórmula | Código |\n| --- | --- |\n| \$x^2 + y^2\$ | `a|b` |\n',
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(Table), findsOneWidget);
    expect(find.textContaining('x^2'), findsNothing);
  });

  testWidgets('una línea con barras sin fila delimitadora sigue siendo texto', (
    tester,
  ) async {
    await _pumpBody(tester, 'a | b | c\notra línea');
    expect(find.byType(Table), findsNothing);
    expect(find.textContaining('a | b | c'), findsOneWidget);
  });

  testWidgets('la VISTA PREVIA del editor muestra tablas anchas sin overflow', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final controller = TextEditingController(text: _wideTable(rows: 6));
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              height: 500,
              child: MarkdownLiveEditor(
                controller: controller,
                expand: true,
                editor: TextField(
                  controller: controller,
                  expands: true,
                  maxLines: null,
                  minLines: null,
                ),
                previewBuilder: (text) => NoteMarkdownBody(content: text),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);

    final preview = find.byKey(const Key('live-editor-preview'));
    final table = find.descendant(
      of: preview,
      matching: find.byKey(const Key('note-markdown-table')),
    );
    expect(table, findsOneWidget);
    // La tabla queda dentro del panel de vista previa (split a la derecha).
    final panel = tester.getRect(preview);
    final frame = tester.getRect(table);
    expect(frame.left, greaterThanOrEqualTo(panel.left));
    expect(frame.right, lessThanOrEqualTo(panel.right + 0.1));

    final scroll = tester.widget<SingleChildScrollView>(
      find.byKey(const Key('note-markdown-table-scroll')),
    );
    expect(scroll.controller!.position.maxScrollExtent, greaterThan(0));
  });
}
