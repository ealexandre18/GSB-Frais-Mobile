import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gsb_mobile/main.dart';

void main() {
  testWidgets('Test ecran Connexion au demarrage', (WidgetTester tester) async {
    await tester.pumpWidget(const GsbApp());

    expect(find.text('GSB Frais Mobile'), findsOneWidget);
    expect(find.text('Espace Visiteur Médical'), findsOneWidget);
    expect(find.text('Se connecter'), findsOneWidget);
  });

  testWidgets('Test ecran Recapitulatif Hors Forfait', (WidgetTester tester) async {
    GsbData.aDesModifsLocales = true;
    await tester.pumpWidget(const MaterialApp(home: HorsForfaitRecapScreen()));

    expect(find.text('Récapitulatif Hors Forfait'), findsOneWidget);
    expect(find.text('Repas affaires Dr Dupont'), findsOneWidget);
  });
}
