/// Catálogo estático de las principales universidades de Chile (CRUCH y
/// privadas más grandes) para el combobox de institución.
///
/// El valor que se guarda en `identity.profiles.institution` es el nombre
/// oficial ([ChileUniversity.name]), un texto libre igual al que ya escribían
/// los usuarios. Así no hace falta migración: las cuentas antiguas siguen
/// funcionando y, si su texto coincide con un nombre o sigla, se reconocen.
library;

class ChileUniversity {
  const ChileUniversity({
    required this.name,
    required this.acronym,
    this.aliases = const [],
  });

  /// Nombre oficial; es lo que se persiste.
  final String name;

  /// Sigla principal que se muestra junto al nombre.
  final String acronym;

  /// Otras siglas o formas cortas con que la gente la busca.
  final List<String> aliases;
}

/// Opción explícita para instituciones fuera de la lista.
const String kOtherUniversityLabel = 'Otra';

const List<ChileUniversity> kChileUniversities = [
  // --- CRUCH: estatales ---
  ChileUniversity(
    name: 'Universidad de Chile',
    acronym: 'UCHILE',
    aliases: ['UCH', 'U de Chile'],
  ),
  ChileUniversity(name: 'Universidad de Santiago de Chile', acronym: 'USACH'),
  ChileUniversity(name: 'Universidad de Valparaíso', acronym: 'UV'),
  ChileUniversity(name: 'Universidad de Antofagasta', acronym: 'UA'),
  ChileUniversity(
    name: 'Universidad de La Serena',
    acronym: 'ULS',
    aliases: ['USERENA'],
  ),
  ChileUniversity(name: 'Universidad del Bío-Bío', acronym: 'UBB'),
  ChileUniversity(name: 'Universidad de La Frontera', acronym: 'UFRO'),
  ChileUniversity(
    name: 'Universidad de Los Lagos',
    acronym: 'ULAGOS',
    aliases: ['ULA'],
  ),
  ChileUniversity(name: 'Universidad de Magallanes', acronym: 'UMAG'),
  ChileUniversity(name: 'Universidad de Talca', acronym: 'UTALCA'),
  ChileUniversity(name: 'Universidad de Atacama', acronym: 'UDA'),
  ChileUniversity(name: 'Universidad de Tarapacá', acronym: 'UTA'),
  ChileUniversity(name: 'Universidad Arturo Prat', acronym: 'UNAP'),
  ChileUniversity(
    name: 'Universidad Metropolitana de Ciencias de la Educación',
    acronym: 'UMCE',
  ),
  ChileUniversity(name: 'Universidad de Playa Ancha', acronym: 'UPLA'),
  ChileUniversity(
    name: 'Universidad Tecnológica Metropolitana',
    acronym: 'UTEM',
  ),
  ChileUniversity(name: 'Universidad de Aysén', acronym: 'UAYSEN'),
  ChileUniversity(name: "Universidad de O'Higgins", acronym: 'UOH'),
  // --- CRUCH: privadas tradicionales ---
  ChileUniversity(
    name: 'Pontificia Universidad Católica de Chile',
    acronym: 'PUC',
    aliases: ['UC'],
  ),
  ChileUniversity(name: 'Universidad de Concepción', acronym: 'UDEC'),
  ChileUniversity(
    name: 'Pontificia Universidad Católica de Valparaíso',
    acronym: 'PUCV',
  ),
  ChileUniversity(
    name: 'Universidad Técnica Federico Santa María',
    acronym: 'USM',
    aliases: ['UTFSM'],
  ),
  ChileUniversity(name: 'Universidad Austral de Chile', acronym: 'UACH'),
  ChileUniversity(name: 'Universidad Católica del Norte', acronym: 'UCN'),
  ChileUniversity(name: 'Universidad Católica del Maule', acronym: 'UCM'),
  ChileUniversity(
    name: 'Universidad Católica de la Santísima Concepción',
    acronym: 'UCSC',
  ),
  ChileUniversity(name: 'Universidad Católica de Temuco', acronym: 'UCT'),
  ChileUniversity(name: 'Universidad Diego Portales', acronym: 'UDP'),
  ChileUniversity(name: 'Universidad Alberto Hurtado', acronym: 'UAH'),
  ChileUniversity(name: 'Universidad Adolfo Ibáñez', acronym: 'UAI'),
  ChileUniversity(name: 'Universidad de los Andes', acronym: 'UANDES'),
  ChileUniversity(name: 'Universidad del Desarrollo', acronym: 'UDD'),
  // --- Privadas ---
  ChileUniversity(name: 'Universidad Andrés Bello', acronym: 'UNAB'),
  ChileUniversity(name: 'Universidad San Sebastián', acronym: 'USS'),
  ChileUniversity(name: 'Universidad Mayor', acronym: 'UMAYOR'),
  ChileUniversity(name: 'Universidad Autónoma de Chile', acronym: 'UAUTONOMA'),
  ChileUniversity(name: 'Universidad Central de Chile', acronym: 'UCEN'),
  ChileUniversity(name: 'Universidad Finis Terrae', acronym: 'UFT'),
  ChileUniversity(name: 'Universidad de Las Américas', acronym: 'UDLA'),
  ChileUniversity(name: 'Universidad Santo Tomás', acronym: 'UST'),
  ChileUniversity(
    name: 'Universidad Católica Silva Henríquez',
    acronym: 'UCSH',
  ),
  ChileUniversity(name: "Universidad Bernardo O'Higgins", acronym: 'UBO'),
  ChileUniversity(name: 'Universidad de Viña del Mar', acronym: 'UVM'),
  ChileUniversity(
    name: 'Universidad Academia de Humanismo Cristiano',
    acronym: 'UAHC',
  ),
  ChileUniversity(name: 'Universidad Gabriela Mistral', acronym: 'UGM'),
  ChileUniversity(name: 'Universidad Adventista de Chile', acronym: 'UNACH'),
];

const Map<String, String> _accents = {
  'á': 'a',
  'é': 'e',
  'í': 'i',
  'ó': 'o',
  'ú': 'u',
  'ü': 'u',
  'ñ': 'n',
};

/// Minúsculas, sin tildes, sin puntuación y con espacios colapsados.
/// "U. de Concepción" -> "u de concepcion".
String normalizeUniversityText(String raw) {
  final lower = raw.toLowerCase();
  final buffer = StringBuffer();
  for (final rune in lower.runes) {
    final ch = String.fromCharCode(rune);
    buffer.write(_accents[ch] ?? ch);
  }
  return buffer
      .toString()
      .replaceAll(RegExp(r"[^a-z0-9 ]"), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

Iterable<String> _keysOf(ChileUniversity u) sync* {
  yield normalizeUniversityText(u.acronym);
  for (final alias in u.aliases) {
    yield normalizeUniversityText(alias);
  }
}

/// Filtra por nombre o sigla. Orden: sigla exacta, luego nombres/siglas que
/// empiezan con la consulta y por último coincidencias parciales. Con la
/// consulta vacía devuelve la lista completa en su orden original.
List<ChileUniversity> searchChileUniversities(String query) {
  final q = normalizeUniversityText(query);
  if (q.isEmpty) return List.of(kChileUniversities);

  final exact = <ChileUniversity>[];
  final prefix = <ChileUniversity>[];
  final partial = <ChileUniversity>[];
  for (final u in kChileUniversities) {
    final name = normalizeUniversityText(u.name);
    final keys = _keysOf(u).toList();
    if (keys.contains(q) || name == q) {
      exact.add(u);
    } else if (keys.any((k) => k.startsWith(q)) || name.startsWith(q)) {
      prefix.add(u);
    } else if (name.contains(q) ||
        // "catolica temuco" también debe encontrar la UCT.
        q.split(' ').every(name.contains)) {
      partial.add(u);
    }
  }
  return [...exact, ...prefix, ...partial];
}

/// Reconoce un valor guardado de `institution` (nombre oficial o sigla,
/// sin importar tildes ni mayúsculas). Devuelve null si no está en la lista:
/// en ese caso la UI lo trata como "Otra" con ese texto.
ChileUniversity? matchChileUniversity(String? value) {
  if (value == null) return null;
  final v = normalizeUniversityText(value);
  if (v.isEmpty) return null;
  for (final u in kChileUniversities) {
    if (normalizeUniversityText(u.name) == v || _keysOf(u).contains(v)) {
      return u;
    }
  }
  return null;
}
