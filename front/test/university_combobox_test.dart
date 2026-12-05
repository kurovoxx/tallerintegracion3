import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/core/data/chile_universities.dart';
import 'package:taller_integracion_front/core/widgets/university_combobox.dart';

// 5_2_4: combobox de universidades chilenas + "Otra", compatible con el texto
// libre de identity.profiles.institution.
void main() {
  group('catálogo y búsqueda', () {
    test('normaliza tildes, mayúsculas y puntuación', () {
      expect(normalizeUniversityText('  U. de Concepción '), 'u de concepcion');
    });

    test('la sigla exacta va primero', () {
      final r = searchChileUniversities('uct');
      expect(r.first.name, 'Universidad Católica de Temuco');
    });

    test('busca por palabras del nombre sin tildes', () {
      final names = searchChileUniversities(
        'catolica temuco',
      ).map((u) => u.name);
      expect(names, contains('Universidad Católica de Temuco'));
    });

    test('alias alternativos (UTFSM, UC) también encuentran', () {
      expect(searchChileUniversities('utfsm').first.acronym, 'USM');
      expect(searchChileUniversities('uc').first.acronym, 'PUC');
    });

    test('consulta vacía devuelve todo el catálogo', () {
      expect(searchChileUniversities('').length, kChileUniversities.length);
    });

    test('reconoce valores guardados por nombre o sigla', () {
      expect(
        matchChileUniversity('universidad catolica de temuco')?.acronym,
        'UCT',
      );
      expect(matchChileUniversity('USACH')?.acronym, 'USACH');
      expect(matchChileUniversity('Instituto AIEP'), isNull);
      expect(matchChileUniversity('  '), isNull);
    });

    test('incluye las universidades pedidas', () {
      const required = [
        'UCT',
        'UCHILE',
        'PUC',
        'USACH',
        'UDEC',
        'USM',
        'PUCV',
        'UACH',
        'UFRO',
        'UTEM',
        'UNAB',
        'UDP',
        'UAI',
        'UDD',
        'USS',
        'UMAYOR',
        'UA',
        'ULS',
        'UCN',
        'UTA',
        'UBB',
        'UTALCA',
        'UCM',
        'UCSC',
        'ULAGOS',
        'UMAG',
      ];
      final acronyms = kChileUniversities.map((u) => u.acronym).toSet();
      for (final a in required) {
        expect(acronyms, contains(a), reason: a);
      }
      expect(
        acronyms.length,
        kChileUniversities.length,
        reason: 'sin duplicados',
      );
    });
  });

  group('widget', () {
    late TextEditingController controller;
    late GlobalKey<FormState> formKey;

    Future<void> pump(WidgetTester tester, {bool isRequired = false}) {
      return tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Form(
              key: formKey,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: UniversityCombobox(
                  controller: controller,
                  isRequired: isRequired,
                ),
              ),
            ),
          ),
        ),
      );
    }

    setUp(() {
      controller = TextEditingController();
      formKey = GlobalKey<FormState>();
    });

    final search = find.byKey(const ValueKey('university-combobox-search'));
    final other = find.byKey(const ValueKey('university-combobox-other'));

    testWidgets('filtrar por sigla y elegir guarda el nombre oficial', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(search);
      await tester.enterText(search, 'ufro');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('university-option-UFRO')));
      await tester.pumpAndSettle();
      expect(controller.text, 'Universidad de La Frontera');
      expect(other, findsNothing);
    });

    testWidgets('"Otra" despliega texto libre y lo guarda en el controller', (
      tester,
    ) async {
      await pump(tester, isRequired: true);
      await tester.tap(search);
      await tester.enterText(search, 'zzz');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('university-option-other')));
      await tester.pumpAndSettle();
      expect(other, findsOneWidget);
      expect(formKey.currentState!.validate(), isFalse);
      await tester.enterText(other, 'Instituto Profesional AIEP');
      await tester.pump();
      expect(controller.text, 'Instituto Profesional AIEP');
      expect(formKey.currentState!.validate(), isTrue);
    });

    testWidgets('valor conocido se preselecciona; desconocido marca "Otra"', (
      tester,
    ) async {
      controller.text = 'UCT';
      await pump(tester);
      expect(find.text('Universidad Católica de Temuco'), findsOneWidget);
      expect(other, findsNothing);
      expect(controller.text, 'UCT', reason: 'no reescribe sin interacción');

      // Simula la carga asíncrona del perfil (cambio externo del controller).
      controller.text = 'Duoc UC';
      await tester.pump();
      expect(other, findsOneWidget);
      expect(find.text('Duoc UC'), findsOneWidget);
    });

    testWidgets('registro exige elegir; texto a medio escribir no valida', (
      tester,
    ) async {
      await pump(tester, isRequired: true);
      expect(formKey.currentState!.validate(), isFalse);
      await tester.pump();
      expect(
        find.text('Selecciona tu universidad o elige "Otra"'),
        findsOneWidget,
      );

      await tester.enterText(search, 'Universidad de');
      await tester.pump();
      expect(formKey.currentState!.validate(), isFalse);
      expect(controller.text, isEmpty);
    });

    testWidgets('escribir el nombre oficial completo cuenta como elegirlo', (
      tester,
    ) async {
      await pump(tester, isRequired: true);
      await tester.enterText(search, 'universidad de talca');
      await tester.pump();
      expect(controller.text, 'Universidad de Talca');
      expect(formKey.currentState!.validate(), isTrue);
    });

    testWidgets('perfil opcional: vacío es válido', (tester) async {
      await pump(tester);
      expect(formKey.currentState!.validate(), isTrue);
    });

    testWidgets('editar el texto tras elegir invalida la selección', (
      tester,
    ) async {
      controller.text = 'Universidad de Talca';
      await pump(tester);
      await tester.enterText(search, 'Universidad de Ta');
      await tester.pump();
      expect(controller.text, isEmpty);
      expect(formKey.currentState!.validate(), isFalse);
    });
  });
}
