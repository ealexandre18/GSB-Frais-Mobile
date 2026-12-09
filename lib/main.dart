import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:postgres/postgres.dart';

void main() {
  runApp(const GsbApp());
}

// -------------------------------------------------------------
// DONNÉES EN MÉMOIRE LOCALE (COMPTE VISITEUR & DÉPENSES)
// -------------------------------------------------------------
class GsbData {
  // Forfaits mensuels
  static int km = 120;
  static int repas = 5;
  static int nuits = 3;
  static int etapes = 2;

  // Profil du compte visiteur connecté
  static String visiteurNom = "David André";
  static String visiteurLogin = "dandre";
  static String visiteurMdp = "secret";
  static String visiteurId = "a17";
  static String ficheEtat = "CR";
  static bool aDesModifsLocales = false;

  static void reset() {
    km = 0;
    repas = 0;
    nuits = 0;
    etapes = 0;
    visiteurNom = "";
    visiteurLogin = "";
    visiteurMdp = "";
    visiteurId = "";
    ficheEtat = "CR";
    aDesModifsLocales = false;
    carteGriseNom = null;
    carteGriseData = null;
    carteGriseVehicule = "Non renseigné";
    baremeKm = 0.52;
    horsForfaitList = [];
  }

  // Carte grise raccordée au compte (pour le calcul des frais kilométriques)
  static String? carteGriseNom = "carte_grise_peugeot_208.pdf";
  static String? carteGriseData;
  static String carteGriseVehicule = "Peugeot 208 - 4CV Essence";
  static String carteGriseImmat = "AB-123-CD";
  static double baremeKm = 0.52; // Taux fiscal 4CV
  static String carteGriseDate = "14/10/2026";

  // Liste des frais hors forfait (avec pièces jointes factures/reçus)
  static List<Map<String, dynamic>> horsForfaitList = [
    {
      'id': 1,
      'jour': 10,
      'montant': 58.50,
      'libelle': 'Repas affaires Dr Dupont',
      'justificatif': 'facture_repas_dupont.pdf',
    },
    {
      'id': 2,
      'jour': 12,
      'montant': 120.00,
      'libelle': 'Achat matériel démo',
      'justificatif': 'ticket_materiel_demo.jpg',
    },
    {
      'id': 3,
      'jour': 23,
      'montant': 230.00,
      'libelle': 'Matériel test laboratoire',
      'justificatif': 'recu_materiel_test.png',
    },
  ];
}

class GsbApp extends StatelessWidget {
  const GsbApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'GSB Frais Mobile',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF121212),
        primaryColor: const Color(0xFF0055A5),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF1E1E1E),
          foregroundColor: Colors.white,
          centerTitle: true,
          elevation: 2,
        ),
      ),
      home: const LoginScreen(),
    );
  }
}

// -------------------------------------------------------------
// 0. ÉCRAN DE CONNEXION (RÉSERVÉ AUX VISITEURS MÉDICAUX - SUPABASE)
// -------------------------------------------------------------
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final TextEditingController loginCtrl = TextEditingController(text: 'dandre');
  final TextEditingController mdpCtrl = TextEditingController(text: 'secret');
  bool isLoading = false;

  void seConnecter() async {
    final login = loginCtrl.text.trim();
    final mdp = mdpCtrl.text.trim();

    if (login.isEmpty || mdp.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Veuillez saisir votre identifiant et mot de passe.'), backgroundColor: Colors.orange),
      );
      return;
    }

    setState(() => isLoading = true);

    try {
      final conn = await Connection.open(
        Endpoint(
          host: 'db.vwjbahcpsxetfsmxmqur.supabase.co',
          database: 'postgres',
          username: 'postgres',
          password: 'U6JdTXs8pgC8spfX',
        ),
        settings: const ConnectionSettings(sslMode: SslMode.require),
      );

      // On vérifie UNIQUEMENT dans la table visiteur (comptables et admins utilisent uniquement la version PC)
      final authResult = await conn.execute(
        Sql.named("SELECT id, nom, prenom, id_vehicule, carte_grise_url, COALESCE(statut, 'Actif') FROM visiteur WHERE login = @login AND mdp = @mdp"),
        parameters: {'login': login, 'mdp': mdp},
      );

      if (authResult.isEmpty) {
        await conn.close();
        throw Exception('Identifiant ou mot de passe incorrect.\n(Accès réservé aux visiteurs médicaux)');
      }

      final row = authResult.first;
      final String statut = (row[5] as String).trim();
      if (statut != 'Actif') {
        await conn.close();
        throw Exception('Votre compte visiteur est désactivé. Contactez l\'administrateur.');
      }

      final String idVisiteur = (row[0] as String).trim();
      final String nomComplet = "${row[2]} ${row[1]}";
      final int? idVehicule = row[3] as int?;
      final String? carteGrise = row[4] as String?;

      GsbData.reset();
      GsbData.visiteurId = idVisiteur;
      GsbData.visiteurNom = nomComplet;
      GsbData.visiteurLogin = login;
      GsbData.visiteurMdp = mdp;
      GsbData.carteGriseNom = carteGrise;

      // Récupération du véhicule associé
      if (idVehicule != null) {
        final vehResult = await conn.execute(
          Sql.named('SELECT carburant, puissance, montant_km FROM vehicule WHERE id = @id'),
          parameters: {'id': idVehicule},
        );
        if (vehResult.isNotEmpty) {
          final v = vehResult.first;
          GsbData.carteGriseVehicule = "${v[0]} - ${v[1]}";
          GsbData.baremeKm = double.tryParse(v[2].toString()) ?? 0.52;
        }
      }

      // Chargement de l'état de la fiche et des frais du mois en cours depuis Supabase
      final now = DateTime.now();
      final String mois = "${now.year}${now.month.toString().padLeft(2, '0')}";

      final ficheRes = await conn.execute(
        Sql.named('SELECT idetat FROM fichefrais WHERE idvisiteur = @id AND mois = @mois'),
        parameters: {'id': idVisiteur, 'mois': mois},
      );
      if (ficheRes.isNotEmpty) {
        GsbData.ficheEtat = (ficheRes.first[0] as String).trim();
      }

      final forfaitsRes = await conn.execute(
        Sql.named('SELECT idfraisforfait, quantite FROM lignefraisforfait WHERE idvisiteur = @id AND mois = @mois'),
        parameters: {'id': idVisiteur, 'mois': mois},
      );
      for (final f in forfaitsRes) {
        final code = (f[0] as String).trim();
        final qte = f[1] as int;
        if (code == 'KM') GsbData.km = qte;
        if (code == 'REP') GsbData.repas = qte;
        if (code == 'NUI') GsbData.nuits = qte;
        if (code == 'ETP') GsbData.etapes = qte;
      }

      final hfRes = await conn.execute(
        Sql.named("SELECT id, EXTRACT(DAY FROM date)::int, montant, libelle, justificatif_url, COALESCE(statut, 'EN_ATTENTE'), justificatif_data FROM lignefraishorsforfait WHERE idvisiteur = @id AND mois = @mois ORDER BY id"),
        parameters: {'id': idVisiteur, 'mois': mois},
      );
      for (final h in hfRes) {
        final String? justif = h[4] as String?;
        GsbData.horsForfaitList.add({
          'id': h[0],
          'jour': h[1] ?? 1,
          'montant': double.tryParse(h[2].toString()) ?? 0.0,
          'libelle': h[3].toString(),
          'justificatif': (justif != null && justif.isNotEmpty) ? justif : null,
          'statut': (h[5] as String).trim(),
          'justificatif_data': h[6] as String?,
        });
      }

      await conn.close();

      if (!mounted) return;
      setState(() => isLoading = false);

      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => const MainMenuScreen()),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$e'), backgroundColor: Colors.redAccent),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(26),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.medical_services, size: 75, color: Color(0xFF0055A5)),
                const SizedBox(height: 16),
                const Text(
                  'GSB Frais Mobile',
                  style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Espace Visiteur Médical',
                  style: TextStyle(fontSize: 15, color: Color(0xFF29B6F6), fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 32),
                TextField(
                  controller: loginCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Identifiant (login)',
                    border: OutlineInputBorder(),
                    filled: true,
                    fillColor: Color(0xFF222222),
                    prefixIcon: Icon(Icons.person),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: mdpCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Mot de passe',
                    border: OutlineInputBorder(),
                    filled: true,
                    fillColor: Color(0xFF222222),
                    prefixIcon: Icon(Icons.lock),
                  ),
                ),
                const SizedBox(height: 28),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF0055A5),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    icon: isLoading
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                        : const Icon(Icons.login),
                    label: Text(
                      isLoading ? 'Connexion...' : 'Se connecter',
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                    ),
                    onPressed: isLoading ? null : seConnecter,
                  ),
                ),
                const SizedBox(height: 18),
                const Text(
                  'Utilise les identifiants de la base commune Supabase.\n(Comptables et administrateurs : accès via la version PC)',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: Colors.white54),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// -------------------------------------------------------------
// 1. MENU PRINCIPAL AVEC BANDEAU PROFIL / CARTE GRISE
// -------------------------------------------------------------
class MainMenuScreen extends StatefulWidget {
  const MainMenuScreen({super.key});

  @override
  State<MainMenuScreen> createState() => _MainMenuScreenState();
}

class _MainMenuScreenState extends State<MainMenuScreen> {
  void seDeconnecter() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF222222),
        title: const Text('Déconnexion'),
        content: const Text('Voulez-vous vraiment vous déconnecter ?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annuler')),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              GsbData.reset();
              Navigator.pushReplacement(
                context,
                MaterialPageRoute(builder: (_) => const LoginScreen()),
              );
            },
            child: const Text('Déconnexion', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool aCarteGrise = GsbData.carteGriseNom != null;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Suivi de vos frais', style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            icon: const Icon(Icons.logout, color: Colors.redAccent),
            tooltip: 'Se déconnecter',
            onPressed: seDeconnecter,
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          child: Column(
            children: [
              // BANDEAU COMPTE VISITEUR & VÉHICULE (ACCÈS CARTE GRISE À PART)
              Card(
                color: const Color(0xFF1B2430),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: const BorderSide(color: Color(0xFF29B6F6), width: 1.2),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () async {
                    await Navigator.push(context, MaterialPageRoute(builder: (_) => const CarteGriseScreen()));
                    setState(() {}); // Rafraîchir l'affichage au retour
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        CircleAvatar(
                          backgroundColor: aCarteGrise ? const Color(0xFF0055A5) : Colors.orange.shade800,
                          foregroundColor: Colors.white,
                          child: Icon(aCarteGrise ? Icons.directions_car : Icons.warning_amber),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                "Ma Carte Grise",
                                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                aCarteGrise
                                    ? "Enregistrée : ${GsbData.carteGriseNom}"
                                    : "Téléverser ma carte grise",
                                style: TextStyle(
                                  fontSize: 12,
                                  color: aCarteGrise ? const Color(0xFF29B6F6) : Colors.amberAccent,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        const Icon(Icons.chevron_right, color: Color(0xFF29B6F6), size: 22),
                      ],
                    ),
                  ),
                ),
              ),

              const SizedBox(height: 10),

              // GRILLE OFFICIELLE DU SUJET BTS (6 CARTES)
              Expanded(
                child: GridView.count(
                  crossAxisCount: 2,
                  crossAxisSpacing: 14,
                  mainAxisSpacing: 14,
                  childAspectRatio: 1.25,
                  children: [
                    _MenuButton(
                      icon: Icons.directions_car,
                      label: 'Frais Km',
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const KmScreen())),
                    ),
                    _MenuButton(
                      icon: Icons.restaurant,
                      label: 'Repas',
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RepasScreen())),
                    ),
                    _MenuButton(
                      icon: Icons.hotel,
                      label: 'Nuitées',
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const NuitScreen())),
                    ),
                    _MenuButton(
                      icon: Icons.local_cafe,
                      label: 'Étapes',
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const EtapeScreen())),
                    ),
                    _MenuButton(
                      icon: Icons.help_outline,
                      label: 'Hors Forfait',
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const HorsForfaitSaisieScreen())),
                    ),
                    _MenuButton(
                      icon: Icons.receipt_long,
                      label: 'Récapitulatif',
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const HorsForfaitRecapScreen())),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 8),

              // BOUTON SYNCHRONISATION SUPABASE
              SizedBox(
                width: double.infinity,
                height: 52,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF0055A5),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  icon: const Icon(Icons.sync, size: 26),
                  label: const Text('Synchronisation', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                  onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SyncScreen())),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MenuButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _MenuButton({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF222222),
      borderRadius: BorderRadius.circular(16),
      elevation: 4,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 48, color: Colors.white),
            const SizedBox(height: 10),
            Text(label, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Colors.white70)),
          ],
        ),
      ),
    );
  }
}

// -------------------------------------------------------------
// SÉLECTEUR DE MOIS / DATE RÉUTILISABLE
// -------------------------------------------------------------
class MonthYearPickerWidget extends StatefulWidget {
  final bool showDay;
  const MonthYearPickerWidget({super.key, this.showDay = false});

  @override
  State<MonthYearPickerWidget> createState() => _MonthYearPickerWidgetState();
}

class _MonthYearPickerWidgetState extends State<MonthYearPickerWidget> {
  int day = 18;
  int monthIndex = 10; // Novembre
  int year = 2026;
  final List<String> months = ['Jan', 'Fév', 'Mar', 'Avr', 'Mai', 'Juin', 'Juil', 'Août', 'Sept', 'Oct', 'Nov', 'Déc'];

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 14),
      decoration: BoxDecoration(
        color: const Color(0xFF2A2A2A),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          if (widget.showDay) ...[
            _pickerColumn(
              title: '$day',
              onPlus: () => setState(() => day = (day < 31) ? day + 1 : 1),
              onMinus: () => setState(() => day = (day > 1) ? day - 1 : 31),
            ),
          ],
          _pickerColumn(
            title: months[monthIndex],
            onPlus: () => setState(() => monthIndex = (monthIndex + 1) % 12),
            onMinus: () => setState(() => monthIndex = (monthIndex - 1 + 12) % 12),
          ),
          _pickerColumn(
            title: '$year',
            onPlus: () => setState(() => year++),
            onMinus: () => setState(() => year--),
          ),
        ],
      ),
    );
  }

  Widget _pickerColumn({required String title, required VoidCallback onPlus, required VoidCallback onMinus}) {
    return Column(
      children: [
        IconButton(icon: const Icon(Icons.add_circle_outline, color: Colors.white70, size: 22), onPressed: onPlus),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(color: Colors.black45, borderRadius: BorderRadius.circular(6)),
          child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Colors.white)),
        ),
        IconButton(icon: const Icon(Icons.remove_circle_outline, color: Colors.white70, size: 22), onPressed: onMinus),
      ],
    );
  }
}

// -------------------------------------------------------------
// SÉLECTEUR DE FICHIER RÉEL (PDF / JPG / PNG) SUR LE TÉLÉPHONE
// -------------------------------------------------------------
Future<Map<String, String>?> pickRealDocument(BuildContext context) async {
  try {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'jpg', 'jpeg', 'png'],
    );

    if (files.isEmpty) return null;

    final file = files.first;
    if (file.path == null) {
      throw Exception("Impossible de lire le fichier sélectionné.");
    }
    final bytes = await File(file.path!).readAsBytes();

    if (bytes.length > 5 * 1024 * 1024) {
      throw Exception("Le fichier dépasse la taille maximale de 5 Mo.");
    }

    return {
      'name': file.name,
      'data': base64Encode(bytes),
    };
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erreur de téléversement : $e'), backgroundColor: Colors.redAccent),
      );
    }
    return null;
  }
}

// -------------------------------------------------------------
// 2. ÉCRAN DÉDIÉ : CARTE GRISE DU COMPTE VISITEUR (À PART)
// -------------------------------------------------------------
class CarteGriseScreen extends StatefulWidget {
  const CarteGriseScreen({super.key});

  @override
  State<CarteGriseScreen> createState() => _CarteGriseScreenState();
}

class _CarteGriseScreenState extends State<CarteGriseScreen> {
  String? documentNom = GsbData.carteGriseNom;
  bool isUploading = false;

  void modifierCarteGrise() async {
    final picked = await pickRealDocument(context);
    if (picked == null) return;

    setState(() => isUploading = true);
    try {
      final conn = await Connection.open(
        Endpoint(
          host: 'db.vwjbahcpsxetfsmxmqur.supabase.co',
          database: 'postgres',
          username: 'postgres',
          password: 'U6JdTXs8pgC8spfX',
        ),
        settings: const ConnectionSettings(sslMode: SslMode.require),
      );

      await conn.execute(
        Sql.named('UPDATE visiteur SET carte_grise_url = @cg, carte_grise_data = @data WHERE id = @id'),
        parameters: {
          'cg': picked['name'],
          'data': picked['data'],
          'id': GsbData.visiteurId,
        },
      );
      await conn.close();

      if (!mounted) return;
      setState(() {
        documentNom = picked['name'];
        GsbData.carteGriseNom = picked['name'];
        GsbData.carteGriseData = picked['data'];
        isUploading = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Carte grise téléversée : ${picked['name']}'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => isUploading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erreur de téléversement : $e'), backgroundColor: Colors.redAccent),
      );
    }
  }

  void supprimerCarteGrise() async {
    setState(() => isUploading = true);
    try {
      final conn = await Connection.open(
        Endpoint(
          host: 'db.vwjbahcpsxetfsmxmqur.supabase.co',
          database: 'postgres',
          username: 'postgres',
          password: 'U6JdTXs8pgC8spfX',
        ),
        settings: const ConnectionSettings(sslMode: SslMode.require),
      );
      await conn.execute(
        Sql.named('UPDATE visiteur SET carte_grise_url = NULL, carte_grise_data = NULL WHERE id = @id'),
        parameters: {'id': GsbData.visiteurId},
      );
      await conn.close();

      if (!mounted) return;
      setState(() {
        documentNom = null;
        GsbData.carteGriseNom = null;
        GsbData.carteGriseData = null;
        isUploading = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Carte grise retirée de votre compte.'), backgroundColor: Colors.orange),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => isUploading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erreur de suppression : $e'), backgroundColor: Colors.redAccent),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Mon Véhicule & Carte Grise')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Center(
              child: Icon(Icons.badge, size: 65, color: Color(0xFF29B6F6)),
            ),
            const SizedBox(height: 15),
            const Center(
              child: Text(
                "Document Véhicule & Fiscalité",
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(height: 6),
            const Center(
              child: Text(
                "Rattaché à votre compte visiteur pour le calcul des frais kilométriques.",
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white60, fontSize: 13),
              ),
            ),
            const SizedBox(height: 25),

            // DÉTAILS DU COMPTE & VÉHICULE EN BDD
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: const Color(0xFF1E2633),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white24),
              ),
              child: Column(
                children: [
                  _infoLigne("Titulaire du compte :", GsbData.visiteurNom),
                  const Divider(color: Colors.white12, height: 18),
                  _infoLigne("Identifiant BDD :", "${GsbData.visiteurLogin} (ID: ${GsbData.visiteurId})"),
                  const Divider(color: Colors.white12, height: 18),
                  _infoLigne("Véhicule déclaré :", GsbData.carteGriseVehicule),
                  const Divider(color: Colors.white12, height: 18),
                  _infoLigne("Immatriculation :", GsbData.carteGriseImmat),
                  const Divider(color: Colors.white12, height: 18),
                  _infoLigne("Barème fiscal appliqué :", "${GsbData.baremeKm.toStringAsFixed(2)} € / km"),
                ],
              ),
            ),

            const SizedBox(height: 25),

            // DOCUMENT CARTE GRISE TÉLÉVERSÉ
            const Text(
              "Document justificatif (Carte Grise) :",
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 10),

            if (documentNom != null) ...[
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF161E28),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.greenAccent, width: 1.2),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Icon(
                          documentNom!.toLowerCase().endsWith('.pdf') ? Icons.picture_as_pdf : Icons.image,
                          color: documentNom!.toLowerCase().endsWith('.pdf') ? Colors.redAccent : Colors.amberAccent,
                          size: 32,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                documentNom!,
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              const Text(
                                "Enregistrée",
                                style: TextStyle(color: Colors.greenAccent, fontSize: 11, fontWeight: FontWeight.w600),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                          tooltip: 'Supprimer ce document',
                          onPressed: supprimerCarteGrise,
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFF29B6F6),
                          side: const BorderSide(color: Color(0xFF29B6F6)),
                        ),
                        icon: const Icon(Icons.sync_alt, size: 18),
                        label: const Text('Choisir un autre document'),
                        onPressed: modifierCarteGrise,
                      ),
                    ),
                  ],
                ),
              ),
            ] else ...[
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFF2A1C1C),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.orangeAccent),
                ),
                child: Column(
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.warning, color: Colors.orangeAccent),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            "Aucune carte grise enregistrée.",
                            style: TextStyle(fontSize: 12, color: Colors.white70),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF28A745), foregroundColor: Colors.white),
                        icon: const Icon(Icons.upload_file),
                        label: const Text('Téléverser ma carte grise'),
                        onPressed: modifierCarteGrise,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _infoLigne(String label, String valeur) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(fontSize: 13, color: Colors.white60)),
        Text(valeur, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
      ],
    );
  }
}

// -------------------------------------------------------------
// 3. ÉCRAN FRAIS KILOMÉTRIQUES (LIÉ AU BARÈME FISCAL DE LA CARTE GRISE)
// -------------------------------------------------------------
class KmScreen extends StatefulWidget {
  const KmScreen({super.key});

  @override
  State<KmScreen> createState() => _KmScreenState();
}

class _KmScreenState extends State<KmScreen> {
  int quantite = GsbData.km;

  @override
  Widget build(BuildContext context) {
    final bool aCarteGrise = GsbData.carteGriseNom != null;

    return Scaffold(
      appBar: AppBar(title: const Text('Frais Kilométriques')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            if (!aCarteGrise) ...[
              Container(
                padding: const EdgeInsets.all(14),
                margin: const EdgeInsets.only(bottom: 18),
                decoration: BoxDecoration(
                  color: const Color(0xFF2D1E12),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.orangeAccent),
                ),
                child: Column(
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.warning_amber, color: Colors.orangeAccent),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            "Carte grise requise : vous devez téléverser votre carte grise pour déclarer des frais kilométriques.",
                            style: TextStyle(fontSize: 13, color: Colors.white),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(backgroundColor: Colors.orange.shade800, foregroundColor: Colors.white),
                        icon: const Icon(Icons.upload_file),
                        label: const Text('Téléverser ma carte grise'),
                        onPressed: () async {
                          await Navigator.push(context, MaterialPageRoute(builder: (_) => const CarteGriseScreen()));
                          setState(() {});
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const Icon(Icons.directions_car, size: 60, color: Color(0xFF0055A5)),
            const SizedBox(height: 15),
            const MonthYearPickerWidget(),
            const SizedBox(height: 25),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Text('Km', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                const SizedBox(width: 18),
                Container(
                  width: 130,
                  height: 50,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: const Color(0xFF2A2A2A),
                    border: Border.all(color: Colors.white38),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  // CHAMP SÉCURISÉ : LECTURE SEULE (PAS DE CLAVIER)
                  child: Text(
                    '$quantite',
                    style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: Colors.amberAccent),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [1, 10, 100].map((pas) {
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green.shade800,
                      foregroundColor: Colors.white,
                      minimumSize: const Size(74, 42),
                    ),
                    onPressed: () => setState(() => quantite += pas),
                    child: Text('+$pas', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [1, 10, 100].map((pas) {
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red.shade800,
                      foregroundColor: Colors.white,
                      minimumSize: const Size(74, 42),
                    ),
                    onPressed: () {
                      if (quantite >= pas) setState(() => quantite -= pas);
                    },
                    child: Text('-$pas', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              height: 46,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0055A5),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                onPressed: () {
                  if (GsbData.carteGriseNom == null) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Impossible : veuillez d\'abord téléverser votre carte grise.'),
                        backgroundColor: Colors.redAccent,
                      ),
                    );
                    return;
                  }
                  GsbData.km = quantite;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Quantité de kilomètres enregistrée !'), backgroundColor: Colors.green),
                  );
                },
                child: const Text('Valider les Km', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// -------------------------------------------------------------
// 4. ÉCRAN REPAS RESTAURANT
// -------------------------------------------------------------
class RepasScreen extends StatefulWidget {
  const RepasScreen({super.key});

  @override
  State<RepasScreen> createState() => _RepasScreenState();
}

class _RepasScreenState extends State<RepasScreen> {
  int quantite = GsbData.repas;

  @override
  Widget build(BuildContext context) {
    return _buildForfaitScaffold(
      title: 'Repas Restaurant',
      icon: Icons.restaurant,
      unitLabel: 'repas',
      value: quantite,
      onPlus: () => setState(() => quantite++),
      onMinus: () {
        if (quantite > 0) setState(() => quantite--);
      },
      onSave: () {
        GsbData.repas = quantite;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Repas enregistrés localement !'), backgroundColor: Colors.green),
        );
      },
    );
  }
}

// -------------------------------------------------------------
// 5. ÉCRAN NUITÉES HÔTEL
// -------------------------------------------------------------
class NuitScreen extends StatefulWidget {
  const NuitScreen({super.key});

  @override
  State<NuitScreen> createState() => _NuitScreenState();
}

class _NuitScreenState extends State<NuitScreen> {
  int quantite = GsbData.nuits;

  @override
  Widget build(BuildContext context) {
    return _buildForfaitScaffold(
      title: 'Nuitées Hôtel',
      icon: Icons.hotel,
      unitLabel: 'nuits',
      value: quantite,
      onPlus: () => setState(() => quantite++),
      onMinus: () {
        if (quantite > 0) setState(() => quantite--);
      },
      onSave: () {
        GsbData.nuits = quantite;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Nuitées enregistrées localement !'), backgroundColor: Colors.green),
        );
      },
    );
  }
}

// -------------------------------------------------------------
// 6. ÉCRAN SOIRÉES ÉTAPE
// -------------------------------------------------------------
class EtapeScreen extends StatefulWidget {
  const EtapeScreen({super.key});

  @override
  State<EtapeScreen> createState() => _EtapeScreenState();
}

class _EtapeScreenState extends State<EtapeScreen> {
  int quantite = GsbData.etapes;

  @override
  Widget build(BuildContext context) {
    return _buildForfaitScaffold(
      title: 'Soirées Étape',
      icon: Icons.local_cafe,
      unitLabel: 'étapes',
      value: quantite,
      onPlus: () => setState(() => quantite++),
      onMinus: () {
        if (quantite > 0) setState(() => quantite--);
      },
      onSave: () {
        GsbData.etapes = quantite;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Soirées étape enregistrées localement !'), backgroundColor: Colors.green),
        );
      },
    );
  }
}

Widget _buildForfaitScaffold({
  required String title,
  required IconData icon,
  required String unitLabel,
  required int value,
  required VoidCallback onPlus,
  required VoidCallback onMinus,
  required VoidCallback onSave,
}) {
  return Scaffold(
    appBar: AppBar(title: Text(title)),
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          Icon(icon, size: 70, color: const Color(0xFF0055A5)),
          const SizedBox(height: 20),
          const MonthYearPickerWidget(),
          const SizedBox(height: 30),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(unitLabel, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
              const SizedBox(width: 20),
              Container(
                width: 100,
                height: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: const Color(0xFF2A2A2A),
                  border: Border.all(color: Colors.white38),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text('$value', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Colors.amberAccent)),
              ),
              const SizedBox(width: 15),
              Column(
                children: [
                  IconButton(icon: const Icon(Icons.add_box, size: 36, color: Colors.greenAccent), onPressed: onPlus),
                  IconButton(icon: const Icon(Icons.indeterminate_check_box, size: 36, color: Colors.redAccent), onPressed: onMinus),
                ],
              ),
            ],
          ),
          const SizedBox(height: 40),
          SizedBox(
            width: double.infinity,
            height: 50,
            child: ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF0055A5),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              onPressed: onSave,
              child: const Text('Valider', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            ),
          ),
        ],
      ),
    ),
  );
}

// -------------------------------------------------------------
// 7. ÉCRAN SAISIE FRAIS HORS FORFAIT AVEC PIÈCE JOINTE PROPRE
// -------------------------------------------------------------
class HorsForfaitSaisieScreen extends StatefulWidget {
  const HorsForfaitSaisieScreen({super.key});

  @override
  State<HorsForfaitSaisieScreen> createState() => _HorsForfaitSaisieScreenState();
}

class _HorsForfaitSaisieScreenState extends State<HorsForfaitSaisieScreen> {
  final TextEditingController montantCtrl = TextEditingController();
  final TextEditingController libelleCtrl = TextEditingController();
  String? justificatifNom;
  String? justificatifData;

  void choisirJustificatif() async {
    final picked = await pickRealDocument(context);
    if (picked != null) {
      setState(() {
        justificatifNom = picked['name'];
        justificatifData = picked['data'];
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Saisie Hors Forfait')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            const Icon(Icons.help_outline, size: 60, color: Color(0xFF0055A5)),
            const SizedBox(height: 15),
            const MonthYearPickerWidget(showDay: true),
            const SizedBox(height: 20),
            TextField(
              controller: montantCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Montant (€)',
                border: OutlineInputBorder(),
                filled: true,
                fillColor: Color(0xFF2A2A2A),
                prefixIcon: Icon(Icons.euro),
              ),
            ),
            const SizedBox(height: 15),
            TextField(
              controller: libelleCtrl,
              decoration: const InputDecoration(
                labelText: 'Libellé de la dépense',
                border: OutlineInputBorder(),
                filled: true,
                fillColor: Color(0xFF2A2A2A),
                prefixIcon: Icon(Icons.edit_note),
              ),
            ),

            const SizedBox(height: 20),

            // ZONE PIÈCE JOINTE DU FRAIS HORS FORFAIT
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF1F2430),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white24),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.attach_file, color: Color(0xFF29B6F6), size: 20),
                      SizedBox(width: 8),
                      Text("Pièce Justificative (Facture / Reçu)", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (justificatifNom != null) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: const Color(0xFF121212),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            justificatifNom!.toLowerCase().endsWith('.pdf') ? Icons.picture_as_pdf : Icons.image,
                            color: justificatifNom!.toLowerCase().endsWith('.pdf') ? Colors.redAccent : Colors.amberAccent,
                            size: 22,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              justificatifNom!,
                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close, color: Colors.redAccent, size: 20),
                            tooltip: 'Retirer',
                            onPressed: () => setState(() => justificatifNom = null),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextButton.icon(
                      style: TextButton.styleFrom(foregroundColor: const Color(0xFF29B6F6)),
                      icon: const Icon(Icons.sync_alt, size: 16),
                      label: const Text('Choisir un autre document', style: TextStyle(fontSize: 12)),
                      onPressed: choisirJustificatif,
                    ),
                  ] else ...[
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF29B6F6),
                        side: const BorderSide(color: Color(0xFF29B6F6)),
                      ),
                      icon: const Icon(Icons.add_photo_alternate, size: 20),
                      label: const Text('Joindre une facture'),
                      onPressed: choisirJustificatif,
                    ),
                  ],
                ],
              ),
            ),

            const SizedBox(height: 25),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0055A5),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                icon: const Icon(Icons.add),
                label: const Text('Ajouter le frais', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                onPressed: () {
                  final double? montant = double.tryParse(montantCtrl.text.replaceAll(',', '.'));
                  final String libelle = libelleCtrl.text.trim();
                  if (montant == null || libelle.isEmpty) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Veuillez saisir un montant et un libellé valides.'), backgroundColor: Colors.red),
                    );
                    return;
                  }
                  GsbData.horsForfaitList.add({
                    'id': DateTime.now().millisecondsSinceEpoch,
                    'jour': 18,
                    'montant': montant,
                    'libelle': libelle,
                    'justificatif': justificatifNom,
                    'justificatif_data': justificatifData,
                  });
                  GsbData.aDesModifsLocales = true;
                  montantCtrl.clear();
                  libelleCtrl.clear();
                  setState(() {
                    justificatifNom = null;
                    justificatifData = null;
                  });
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Frais hors forfait ajouté avec succès !'), backgroundColor: Colors.green),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// -------------------------------------------------------------
// 8. ÉCRAN RÉCAPITULATIF HORS FORFAIT AVEC MODIFICATION DE JUSTIFICATIF
// -------------------------------------------------------------
class HorsForfaitRecapScreen extends StatefulWidget {
  const HorsForfaitRecapScreen({super.key});

  @override
  State<HorsForfaitRecapScreen> createState() => _HorsForfaitRecapScreenState();
}

class _HorsForfaitRecapScreenState extends State<HorsForfaitRecapScreen> {
  String moisSelectionne = "${DateTime.now().year}${DateTime.now().month.toString().padLeft(2, '0')}";
  String etatFiche = GsbData.ficheEtat;
  bool isLoading = false;

  final List<Map<String, String>> moisDisponibles = const [
    {'code': '202611', 'label': 'Novembre 2026'},
    {'code': '202610', 'label': 'Octobre 2026'},
    {'code': '202609', 'label': 'Septembre 2026'},
    {'code': '202608', 'label': 'Août 2026'},
  ];

  @override
  void initState() {
    super.initState();
    if (!GsbData.aDesModifsLocales && GsbData.visiteurId.isNotEmpty) {
      chargerMoisSupabase(moisSelectionne, silent: true);
    }
  }

  Future<void> chargerMoisSupabase(String mois, {bool silent = false}) async {
    setState(() {
      isLoading = true;
      moisSelectionne = mois;
    });

    try {
      final conn = await Connection.open(
        Endpoint(
          host: 'db.vwjbahcpsxetfsmxmqur.supabase.co',
          database: 'postgres',
          username: 'postgres',
          password: 'U6JdTXs8pgC8spfX',
        ),
        settings: const ConnectionSettings(sslMode: SslMode.require),
      );

      final ficheRes = await conn.execute(
        Sql.named('SELECT idetat FROM fichefrais WHERE idvisiteur = @id AND mois = @mois'),
        parameters: {'id': GsbData.visiteurId, 'mois': mois},
      );

      final String nouvelEtat = ficheRes.isNotEmpty ? (ficheRes.first[0] as String).trim() : 'CR';

      final hfRes = await conn.execute(
        Sql.named("SELECT id, EXTRACT(DAY FROM date)::int, montant, libelle, justificatif_url, COALESCE(statut, 'EN_ATTENTE'), justificatif_data FROM lignefraishorsforfait WHERE idvisiteur = @id AND mois = @mois ORDER BY id"),
        parameters: {'id': GsbData.visiteurId, 'mois': mois},
      );

      final List<Map<String, dynamic>> nouvelleListe = [];
      for (final h in hfRes) {
        final String? justif = h[4] as String?;
        nouvelleListe.add({
          'id': h[0],
          'jour': h[1] ?? 1,
          'montant': double.tryParse(h[2].toString()) ?? 0.0,
          'libelle': h[3].toString(),
          'justificatif': (justif != null && justif.isNotEmpty) ? justif : null,
          'statut': (h[5] as String).trim(),
          'justificatif_data': h[6] as String?,
        });
      }

      await conn.close();

      if (!mounted) return;
      setState(() {
        etatFiche = nouvelEtat;
        GsbData.ficheEtat = nouvelEtat;
        GsbData.horsForfaitList = nouvelleListe;
        isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => isLoading = false);
      if (!silent) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Impossible d\'actualiser : $e'), backgroundColor: Colors.redAccent),
        );
      }
    }
  }

  Widget _buildEtatBanner() {
    Color bgColor;
    Color borderColor;
    String label;
    IconData icon;

    if (etatFiche == 'VA') {
      bgColor = const Color(0xFF132D1B);
      borderColor = Colors.greenAccent;
      label = 'Fiche VALIDÉE par le comptable (VA)';
      icon = Icons.verified;
    } else if (etatFiche == 'RB') {
      bgColor = const Color(0xFF102A3A);
      borderColor = const Color(0xFF29B6F6);
      label = 'Fiche REMBOURSÉE (RB)';
      icon = Icons.paid;
    } else if (etatFiche == 'CL') {
      bgColor = const Color(0xFF2D2210);
      borderColor = Colors.orangeAccent;
      label = 'Fiche CLÔTURÉE - En attente comptable (CL)';
      icon = Icons.hourglass_top;
    } else {
      bgColor = const Color(0xFF242424);
      borderColor = Colors.amberAccent;
      label = 'Saisie en cours - Non validée (CR)';
      icon = Icons.edit_calendar;
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        children: [
          Icon(icon, color: borderColor, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: TextStyle(color: borderColor, fontWeight: FontWeight.bold, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  void modifierJustificatif(int index) async {
    final item = GsbData.horsForfaitList[index];
    final picked = await pickRealDocument(context);

    if (picked != null) {
      setState(() {
        item['justificatif'] = picked['name'];
        item['justificatif_data'] = picked['data'];
        GsbData.aDesModifsLocales = true;
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Justificatif mis à jour : ${picked['name']}'), backgroundColor: Colors.green),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Récapitulatif Hors Forfait'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Actualiser depuis Supabase',
            onPressed: isLoading ? null : () => chargerMoisSupabase(moisSelectionne),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          children: [
            // SÉLECTEUR DE MOIS CONNECTÉ À SUPABASE
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFF222222),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white24),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: moisDisponibles.any((m) => m['code'] == moisSelectionne) ? moisSelectionne : '202611',
                  isExpanded: true,
                  dropdownColor: const Color(0xFF2A2A2A),
                  items: moisDisponibles.map((m) {
                    return DropdownMenuItem<String>(
                      value: m['code'],
                      child: Text('Mois : ${m['label']}', style: const TextStyle(fontWeight: FontWeight.bold)),
                    );
                  }).toList(),
                  onChanged: (val) {
                    if (val != null) chargerMoisSupabase(val);
                  },
                ),
              ),
            ),
            const SizedBox(height: 12),
            _buildEtatBanner(),
            const SizedBox(height: 14),
            Expanded(
              child: isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : GsbData.horsForfaitList.isEmpty
                  ? const Center(child: Text('Aucun frais hors forfait pour ce mois.', style: TextStyle(color: Colors.white54)))
                  : ListView.builder(
                      itemCount: GsbData.horsForfaitList.length,
                      itemBuilder: (context, index) {
                        final item = GsbData.horsForfaitList[index];
                        final String? justif = item['justificatif'];
                        final isPdf = justif != null && justif.toLowerCase().endsWith('.pdf');
                        final String libelle = item['libelle'].toString();
                        final bool estRefuse = libelle.startsWith('REFUSE :') || (item['statut'] == 'REFUSE');
                        final bool estValide = !estRefuse && (etatFiche == 'VA' || etatFiche == 'RB');
                        final bool estVerrouille = (etatFiche == 'VA' || etatFiche == 'RB' || estRefuse);

                        return Card(
                          color: const Color(0xFF222222),
                          margin: const EdgeInsets.symmetric(vertical: 6),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                            child: ListTile(
                              leading: CircleAvatar(
                                backgroundColor: estRefuse ? Colors.red.shade800 : const Color(0xFF0055A5),
                                foregroundColor: Colors.white,
                                child: Text('${item['jour']}'),
                              ),
                              title: Text(
                                libelle,
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                  decoration: estRefuse ? TextDecoration.lineThrough : null,
                                  color: estRefuse ? Colors.redAccent : Colors.white,
                                ),
                              ),
                              subtitle: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      Text(
                                        '${item['montant'].toStringAsFixed(2)} €',
                                        style: const TextStyle(color: Colors.amberAccent, fontWeight: FontWeight.bold, fontSize: 14),
                                      ),
                                      const SizedBox(width: 10),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: estRefuse
                                              ? Colors.red.withValues(alpha: 0.2)
                                              : estValide
                                                  ? Colors.green.withValues(alpha: 0.2)
                                                  : Colors.orange.withValues(alpha: 0.2),
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          estRefuse ? '🔴 Refusé' : (estValide ? '🟢 Validé' : '🟡 En attente'),
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.bold,
                                            color: estRefuse ? Colors.redAccent : (estValide ? Colors.greenAccent : Colors.amberAccent),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  InkWell(
                                    onTap: estVerrouille ? null : () => modifierJustificatif(index),
                                    borderRadius: BorderRadius.circular(4),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: justif != null ? const Color(0xFF1E2A38) : const Color(0xFF2A2A2A),
                                        borderRadius: BorderRadius.circular(4),
                                        border: Border.all(color: justif != null ? const Color(0xFF29B6F6) : Colors.white24),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            justif != null ? (isPdf ? Icons.picture_as_pdf : Icons.image) : Icons.attach_file,
                                            size: 14,
                                            color: justif != null ? (isPdf ? Colors.redAccent : Colors.amberAccent) : Colors.white54,
                                          ),
                                          const SizedBox(width: 5),
                                          Flexible(
                                            child: Text(
                                              justif ?? (estVerrouille ? 'Aucun justificatif' : 'Ajouter un justificatif 📎'),
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: justif != null ? const Color(0xFF29B6F6) : Colors.white60,
                                                fontWeight: FontWeight.w600,
                                              ),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          if (!estVerrouille) ...[
                                            const SizedBox(width: 4),
                                            const Icon(Icons.edit, size: 12, color: Colors.white38),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              trailing: estVerrouille
                                  ? const Tooltip(
                                      message: 'Fiche validée / verrouillée',
                                      child: Icon(Icons.lock_outline, color: Colors.white38, size: 24),
                                    )
                                  : IconButton(
                                      icon: const Icon(Icons.cancel, color: Colors.redAccent, size: 28),
                                      tooltip: 'Supprimer ce frais',
                                      onPressed: () {
                                        showDialog(
                                          context: context,
                                          builder: (ctx) => AlertDialog(
                                            backgroundColor: const Color(0xFF222222),
                                            title: const Text('Suppression'),
                                            content: Text('Voulez-vous vraiment supprimer "${item['libelle']}" ?'),
                                            actions: [
                                              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annuler')),
                                              TextButton(
                                                onPressed: () {
                                                  setState(() {
                                                    GsbData.horsForfaitList.removeAt(index);
                                                  });
                                                  Navigator.pop(ctx);
                                                  ScaffoldMessenger.of(context).showSnackBar(
                                                    const SnackBar(content: Text('Frais supprimé.'), backgroundColor: Colors.orange),
                                                  );
                                                },
                                                child: const Text('Supprimer', style: TextStyle(color: Colors.redAccent)),
                                              ),
                                            ],
                                          ),
                                        );
                                      },
                                    ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

// -------------------------------------------------------------
// 9. ÉCRAN DE SYNCHRONISATION DISTANTE VERS SUPABASE
// -------------------------------------------------------------
class SyncScreen extends StatefulWidget {
  const SyncScreen({super.key});

  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen> {
  final TextEditingController loginCtrl = TextEditingController(text: GsbData.visiteurLogin);
  final TextEditingController mdpCtrl = TextEditingController(text: GsbData.visiteurMdp);
  bool isLoading = false;

  void synchroniser() async {
    final login = loginCtrl.text.trim();
    final mdp = mdpCtrl.text.trim();

    if (login.isEmpty || mdp.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Veuillez renseigner votre login et mot de passe.'), backgroundColor: Colors.orange),
      );
      return;
    }

    setState(() => isLoading = true);

    try {
      // 1. Connexion directe et réelle à la BDD PostgreSQL Supabase
      final conn = await Connection.open(
        Endpoint(
          host: 'db.vwjbahcpsxetfsmxmqur.supabase.co',
          database: 'postgres',
          username: 'postgres',
          password: 'U6JdTXs8pgC8spfX',
        ),
        settings: const ConnectionSettings(sslMode: SslMode.require),
      );

      // 2. Vérification des identifiants dans la table visiteur
      final authResult = await conn.execute(
        Sql.named('SELECT id, nom, prenom, id_vehicule, carte_grise_url FROM visiteur WHERE login = @login AND mdp = @mdp'),
        parameters: {'login': login, 'mdp': mdp},
      );

      if (authResult.isEmpty) {
        await conn.close();
        throw Exception('Identifiant ou mot de passe incorrect.');
      }

      final rowVisiteur = authResult.first;
      final String idVisiteur = (rowVisiteur[0] as String).trim();
      final String nomComplet = "${rowVisiteur[1]} ${rowVisiteur[2]}";
      final int? idVehicule = rowVisiteur[3] as int?;

      // 3. Récupération du barème fiscal du véhicule déclaré
      if (idVehicule != null) {
        final vehResult = await conn.execute(
          Sql.named('SELECT carburant, puissance, montant_km FROM vehicule WHERE id = @id'),
          parameters: {'id': idVehicule},
        );
        if (vehResult.isNotEmpty) {
          final rowVeh = vehResult.first;
          final carb = rowVeh[0] as String;
          final puiss = rowVeh[1] as String;
          final montantKm = double.tryParse(rowVeh[2].toString()) ?? 0.52;
          GsbData.carteGriseVehicule = "$carb - $puiss";
          GsbData.baremeKm = montantKm;
        }
      }

      // 4. Mise à jour de la carte grise rattachée au compte visiteur
      if (GsbData.carteGriseNom != null) {
        await conn.execute(
          Sql.named('UPDATE visiteur SET carte_grise_url = @cg, carte_grise_data = COALESCE(@cgdata, carte_grise_data) WHERE id = @id'),
          parameters: {'cg': GsbData.carteGriseNom, 'cgdata': GsbData.carteGriseData, 'id': idVisiteur},
        );
      }

      // 5. Création ou mise à jour de la fiche de frais du mois en cours
      final now = DateTime.now();
      final String mois = "${now.year}${now.month.toString().padLeft(2, '0')}";
      final int nbJustifs = GsbData.horsForfaitList.where((f) => f['justificatif'] != null).length;

      await conn.execute(
        Sql.named('''
          INSERT INTO fichefrais (idvisiteur, mois, nbjustificatifs, montantvalide, datemodif, idetat)
          VALUES (@id, @mois, @nbjustifs, 0, CURRENT_DATE, 'CR')
          ON CONFLICT (idvisiteur, mois) DO UPDATE SET datemodif = CURRENT_DATE, nbjustificatifs = @nbjustifs
        '''),
        parameters: {
          'id': idVisiteur,
          'mois': mois,
          'nbjustifs': nbJustifs,
        },
      );

      // 6. Envoi des 4 catégories de forfaits (KM, REP, NUI, ETP)
      final forfaits = [
        {'id': 'KM ', 'qte': GsbData.km},
        {'id': 'REP', 'qte': GsbData.repas},
        {'id': 'NUI', 'qte': GsbData.nuits},
        {'id': 'ETP', 'qte': GsbData.etapes},
      ];
      for (final f in forfaits) {
        await conn.execute(
          Sql.named('''
            INSERT INTO lignefraisforfait (idvisiteur, mois, idfraisforfait, quantite)
            VALUES (@id, @mois, @idfrais, @qte)
            ON CONFLICT (idvisiteur, mois, idfraisforfait) DO UPDATE SET quantite = @qte
          '''),
          parameters: {
            'id': idVisiteur,
            'mois': mois,
            'idfrais': f['id'],
            'qte': f['qte'],
          },
        );
      }

      // 7. Envoi des lignes de frais hors forfait (avec justificatifs)
      await conn.execute(
        Sql.named('DELETE FROM lignefraishorsforfait WHERE idvisiteur = @id AND mois = @mois'),
        parameters: {'id': idVisiteur, 'mois': mois},
      );

      for (final item in GsbData.horsForfaitList) {
        final int jour = item['jour'] ?? now.day;
        final String dateStr = "${now.year}-${now.month.toString().padLeft(2, '0')}-${jour.toString().padLeft(2, '0')}";
        await conn.execute(
          Sql.named('''
            INSERT INTO lignefraishorsforfait (idvisiteur, mois, libelle, date, montant, justificatif_url, justificatif_data, statut)
            VALUES (@id, @mois, @libelle, @date::date, @montant, @justif, @jdata, 'EN_ATTENTE')
          '''),
          parameters: {
            'id': idVisiteur,
            'mois': mois,
            'libelle': item['libelle'],
            'date': dateStr,
            'montant': item['montant'],
            'justif': item['justificatif'] ?? '',
            'jdata': item['justificatif_data'],
          },
        );
      }

      await conn.close();

      GsbData.visiteurNom = nomComplet;
      GsbData.visiteurLogin = login;
      GsbData.visiteurId = idVisiteur;
      GsbData.aDesModifsLocales = false;

      if (!mounted) return;
      setState(() => isLoading = false);

      final String carteGriseInfo = GsbData.carteGriseNom != null
          ? "• Carte grise liée au compte : ${GsbData.carteGriseNom} (${GsbData.carteGriseVehicule})\n"
          : "• Carte grise : Aucune\n";

      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF222222),
          icon: const Icon(Icons.check_circle, color: Colors.greenAccent, size: 50),
          title: const Text('Synchronisation RÉELLE réussie !', style: TextStyle(fontWeight: FontWeight.bold)),
          content: Text(
            'Toutes les données sont désormais enregistrées en DIRECT dans Supabase (visible sur Symfony) :\n\n'
            '• Compte : $nomComplet ($login)\n'
            '• Fiche Mois : $mois (Statut: CR)\n'
            '• Forfaits : ${GsbData.km} km, ${GsbData.repas} repas, ${GsbData.nuits} nuits, ${GsbData.etapes} étapes\n'
            '$carteGriseInfo'
            '• Hors Forfait : ${GsbData.horsForfaitList.length} dépenses enregistrées ($nbJustifs factures jointes)',
            textAlign: TextAlign.left,
            style: const TextStyle(fontSize: 13, height: 1.4),
          ),
          actions: [
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0055A5), foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Fermer'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => isLoading = false);
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF222222),
          icon: const Icon(Icons.error_outline, color: Colors.redAccent, size: 50),
          title: const Text('Erreur de synchronisation', style: TextStyle(fontWeight: FontWeight.bold)),
          content: Text('Impossible de synchroniser avec Supabase :\n\n$e', style: const TextStyle(fontSize: 12)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Fermer')),
          ],
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Synchronisation Supabase')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            const Icon(Icons.sync_alt, size: 65, color: Color(0xFF0055A5)),
            const SizedBox(height: 18),
            const Text(
              'Authentification Visiteur Médical',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            const Text(
              'Renseignez vos identifiants pour envoyer vos frais, votre carte grise et vos factures vers la base centrale.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white60, fontSize: 13),
            ),
            const SizedBox(height: 22),
            TextField(
              controller: loginCtrl,
              decoration: const InputDecoration(
                labelText: 'Identifiant (login)',
                border: OutlineInputBorder(),
                filled: true,
                fillColor: Color(0xFF2A2A2A),
                prefixIcon: Icon(Icons.person),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: mdpCtrl,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Mot de passe',
                border: OutlineInputBorder(),
                filled: true,
                fillColor: Color(0xFF2A2A2A),
                prefixIcon: Icon(Icons.lock),
              ),
            ),
            const SizedBox(height: 30),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF28A745),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
                icon: isLoading
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                    : const Icon(Icons.cloud_upload),
                label: Text(
                  isLoading ? 'Envoi en cours...' : 'Envoyer vers Supabase',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                onPressed: isLoading ? null : synchroniser,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
