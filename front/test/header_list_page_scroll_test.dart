import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:taller_integracion_front/core/widgets/neobrutalism.dart';
import 'package:taller_integracion_front/core/widgets/section_header.dart';

void main() {
  testWidgets(
    'en escritorio la cabecera hero se desplaza con la lista, no queda fija',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SafeArea(
              child: HeaderListPage(
                padding: const EdgeInsets.all(16),
                header: const SectionHeroHeader(
                  tag: 'MÓDULO ACADÉMICO',
                  title: 'MIS GRUPOS',
                ),
                sliver: SliverList.builder(
                  itemCount: 30,
                  itemBuilder: (_, i) =>
                      SizedBox(height: 80, child: Text('Elemento $i')),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('MIS GRUPOS'), findsOneWidget);
      // La cabecera está dentro del scroll: al bajar sale de pantalla.
      await tester.drag(find.text('Elemento 0'), const Offset(0, -300));
      await tester.pumpAndSettle();

      expect(find.text('MIS GRUPOS'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'en pantallas anchas el scroll ocupa todo el ancho y el contenido queda '
    'centrado con su ancho máximo',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SafeArea(
              child: HeaderListPage(
                padding: const EdgeInsets.all(16),
                header: const SectionHeroHeader(
                  tag: 'MÓDULO ACADÉMICO',
                  title: 'MIS GRUPOS',
                ),
                sliver: SliverList.builder(
                  itemCount: 30,
                  itemBuilder: (_, i) =>
                      SizedBox(height: 80, child: Text('Elemento $i')),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scroll = tester.getRect(find.byType(CustomScrollView));
      expect(scroll.left, 0);
      expect(scroll.right, 1600);
      final hero = tester.getRect(find.byType(SectionHeroHeader));
      expect(hero.width, lessThanOrEqualTo(1280));
      expect(hero.center.dx, closeTo(800, 1));
      expect(tester.takeException(), isNull);
    },
  );
}
