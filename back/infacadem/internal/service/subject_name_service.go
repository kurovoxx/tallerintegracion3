package service

import (
	"context"
	"log"
	"sort"
	"strings"
	"sync"
	"time"
	"unicode"
)

// Recomendación de nombres de materia al crear un curso (5_2_3).
//
// Flujo: 1) normalizar el texto del estudiante; 2) puntuar contra el
// catálogo canónico (academic.subject_name_catalog) y los nombres que más
// usuarios ya escribieron; 3) solo si no hay coincidencia local confiable y
// el cliente lo pide explícitamente (ai=true), preguntar a back/ai.

// SubjectNameSource entrega los candidatos locales.
type SubjectNameSource interface {
	ListCatalogNames(ctx context.Context) ([]string, error)
	// ListFrequentSubjectNames devuelve nombres de ramos usados por al menos
	// minUsers usuarios distintos (nunca nombres de un solo estudiante).
	ListFrequentSubjectNames(ctx context.Context, minUsers, limit int) ([]string, error)
}

// SubjectNameAI sugiere un nombre limpio cuando no hay coincidencia local.
// authHeader es el "Authorization" del usuario: back/ai exige su JWT.
type SubjectNameAI interface {
	SuggestSubjectName(ctx context.Context, authHeader, query string) (string, error)
}

const (
	// Puntaje mínimo para que un candidato aparezca como similar.
	minSimilarScore = 0.45
	// Puntaje mínimo para recomendar un nombre con confianza.
	recommendScore = 0.75
	// Bajo este puntaje la coincidencia local no es confiable y se permite IA.
	aiFallbackBelow = 0.6
	maxSimilar      = 6
	maxQueryLen     = 120
	minQueryLen     = 2
	// Nombres frecuentes: usados por ≥3 usuarios distintos (privacidad).
	frequentMinUsers = 3
	frequentLimit    = 500
	candidatesTTL    = 10 * time.Minute
	aiTimeout        = 4 * time.Second
	aiCacheMax       = 500
)

// Fuentes de una sugerencia.
const (
	SourceCatalog  = "catalog"
	SourceFrequent = "frequent"
	SourceAI       = "ai"
)

type NameSuggestion struct {
	Name   string  `json:"name"`
	Score  float64 `json:"score"`
	Source string  `json:"source"`
}

type SubjectNameSuggestions struct {
	Query       string           `json:"query"`
	Normalized  string           `json:"normalized"`
	Recommended *NameSuggestion  `json:"recommended"`
	Similar     []NameSuggestion `json:"similar"`
	// AIAvailable: hay back/ai configurado y la consulta califica para IA
	// (sin coincidencia local confiable). El front solo ofrece el botón ahí.
	AIAvailable bool `json:"ai_available"`
	AIUsed      bool `json:"ai_used"`
}

type nameCandidate struct {
	name    string
	key     string // tokens sin stopwords, unidos por espacio
	numbers []string
	source  string
}

type SubjectNameService struct {
	source SubjectNameSource
	ai     SubjectNameAI // nil = IA deshabilitada
	now    func() time.Time

	mu         sync.Mutex
	candidates []nameCandidate
	loadedAt   time.Time
	aiCache    map[string]string
}

func NewSubjectNameService(source SubjectNameSource, ai SubjectNameAI) *SubjectNameService {
	return &SubjectNameService{source: source, ai: ai, now: time.Now, aiCache: map[string]string{}}
}

// Suggest arma la recomendación para el texto del estudiante.
func (s *SubjectNameService) Suggest(ctx context.Context, query string, allowAI bool, authHeader string) (*SubjectNameSuggestions, error) {
	query = strings.TrimSpace(query)
	if len([]rune(query)) > maxQueryLen {
		query = string([]rune(query)[:maxQueryLen])
	}
	out := &SubjectNameSuggestions{
		Query:      query,
		Normalized: NormalizeSubjectName(query),
		Similar:    []NameSuggestion{},
	}
	qTokens := subjectKeyTokens(query)
	if len([]rune(strings.Join(qTokens, ""))) < minQueryLen {
		return out, nil
	}

	candidates, err := s.loadCandidates(ctx)
	if err != nil {
		return nil, err
	}

	qKey := strings.Join(qTokens, " ")
	qNumbers := numericTokens(qTokens)
	scored := make([]NameSuggestion, 0, maxSimilar)
	for _, c := range candidates {
		score := scoreSubjectName(qKey, qTokens, qNumbers, c)
		if score >= minSimilarScore {
			scored = append(scored, NameSuggestion{Name: c.name, Score: round2(score), Source: c.source})
		}
	}
	sort.SliceStable(scored, func(i, j int) bool {
		if scored[i].Score != scored[j].Score {
			return scored[i].Score > scored[j].Score
		}
		// Empate: catálogo antes que frecuentes, luego el nombre más corto.
		if scored[i].Source != scored[j].Source {
			return scored[i].Source == SourceCatalog
		}
		return len(scored[i].Name) < len(scored[j].Name)
	})

	best := 0.0
	if len(scored) > 0 {
		best = scored[0].Score
		if best >= recommendScore {
			rec := scored[0]
			out.Recommended = &rec
			scored = scored[1:]
		}
	}
	if len(scored) > maxSimilar {
		scored = scored[:maxSimilar]
	}
	out.Similar = scored

	lowConfidence := best < aiFallbackBelow
	out.AIAvailable = s.ai != nil && lowConfidence && len([]rune(qKey)) >= 3
	if allowAI && out.AIAvailable {
		if name, ok := s.suggestWithAI(ctx, authHeader, query, qKey); ok {
			out.Recommended = &NameSuggestion{Name: name, Score: 0, Source: SourceAI}
			out.AIUsed = true
		}
	}
	return out, nil
}

// suggestWithAI consulta back/ai con timeout corto. Cualquier error degrada
// en silencio (sin recomendación de IA): crear el curso nunca se bloquea.
func (s *SubjectNameService) suggestWithAI(ctx context.Context, authHeader, query, key string) (string, bool) {
	s.mu.Lock()
	cached, hit := s.aiCache[key]
	s.mu.Unlock()
	if hit {
		return cached, cached != ""
	}
	aiCtx, cancel := context.WithTimeout(ctx, aiTimeout)
	defer cancel()
	raw, err := s.ai.SuggestSubjectName(aiCtx, authHeader, query)
	if err != nil {
		log.Printf("subject-names: IA no disponible: %v", err)
		return "", false
	}
	name := sanitizeAIName(raw)
	s.mu.Lock()
	if len(s.aiCache) >= aiCacheMax {
		s.aiCache = map[string]string{}
	}
	s.aiCache[key] = name
	s.mu.Unlock()
	return name, name != ""
}

// loadCandidates cachea catálogo + frecuentes por candidatesTTL. Si la
// recarga falla pero hay una copia previa, se sigue usando la anterior.
func (s *SubjectNameService) loadCandidates(ctx context.Context) ([]nameCandidate, error) {
	s.mu.Lock()
	if s.candidates != nil && s.now().Sub(s.loadedAt) < candidatesTTL {
		c := s.candidates
		s.mu.Unlock()
		return c, nil
	}
	stale := s.candidates
	s.mu.Unlock()

	catalog, err := s.source.ListCatalogNames(ctx)
	if err != nil {
		if stale != nil {
			log.Printf("subject-names: recarga de catálogo falló, uso caché: %v", err)
			return stale, nil
		}
		return nil, err
	}
	frequent, err := s.source.ListFrequentSubjectNames(ctx, frequentMinUsers, frequentLimit)
	if err != nil {
		// Los frecuentes son un extra: sin ellos se sigue con el catálogo.
		log.Printf("subject-names: nombres frecuentes no disponibles: %v", err)
		frequent = nil
	}

	seen := map[string]bool{}
	built := make([]nameCandidate, 0, len(catalog)+len(frequent))
	add := func(name, source string) {
		tokens := subjectKeyTokens(name)
		key := strings.Join(tokens, " ")
		if key == "" || seen[key] {
			return
		}
		seen[key] = true
		built = append(built, nameCandidate{name: strings.TrimSpace(name), key: key, numbers: numericTokens(tokens), source: source})
	}
	for _, n := range catalog {
		add(n, SourceCatalog)
	}
	for _, n := range frequent {
		add(n, SourceFrequent)
	}

	s.mu.Lock()
	s.candidates = built
	s.loadedAt = s.now()
	s.mu.Unlock()
	return built, nil
}

// ---------------------------------------------------------------------------
// Normalización y similitud (funciones puras)
// ---------------------------------------------------------------------------

var accentFold = map[rune]rune{
	'á': 'a', 'é': 'e', 'í': 'i', 'ó': 'o', 'ú': 'u', 'ü': 'u', 'ñ': 'n',
	'à': 'a', 'è': 'e', 'ì': 'i', 'ò': 'o', 'ù': 'u',
}

var romanToArabic = map[string]string{
	"i": "1", "ii": "2", "iii": "3", "iv": "4", "v": "5",
	"vi": "6", "vii": "7", "viii": "8", "ix": "9", "x": "10",
}

// Abreviaturas frecuentes en nombres de ramos chilenos.
var subjectAbbreviations = map[string]string{
	"calc": "calculo", "cal": "calculo",
	"alg": "algebra", "lin": "lineal",
	"prog": "programacion", "progra": "programacion",
	"intro": "introduccion", "fis": "fisica", "quim": "quimica",
	"mat": "matematicas", "mate": "matematicas", "matematica": "matematicas",
	"est": "estadistica", "estad": "estadistica",
	"ec": "ecuaciones", "ecs": "ecuaciones", "dif": "diferenciales",
	"edo": "ecuaciones diferenciales",
	"bd":  "bases datos", "bbdd": "bases datos", "base": "bases",
	"poo": "programacion orientada objetos",
	"ia":  "inteligencia artificial", "so": "sistemas operativos",
	"ing": "ingenieria", "adm": "administracion", "admin": "administracion",
	"eco": "economia",
}

var subjectStopwords = map[string]bool{
	"de": true, "del": true, "la": true, "las": true, "el": true, "los": true,
	"a": true, "al": true, "y": true, "e": true, "en": true, "para": true,
}

// NormalizeSubjectName: minúsculas, sin tildes ni puntuación, espacios
// colapsados y números romanos como arábigos ("Cálculo II" -> "calculo 2").
func NormalizeSubjectName(raw string) string {
	return strings.Join(baseTokens(raw), " ")
}

func baseTokens(raw string) []string {
	var b strings.Builder
	for _, r := range strings.ToLower(raw) {
		if f, ok := accentFold[r]; ok {
			r = f
		}
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			b.WriteRune(r)
		} else {
			b.WriteRune(' ')
		}
	}
	fields := strings.Fields(b.String())
	for i, t := range fields {
		if n, ok := romanToArabic[t]; ok {
			fields[i] = n
		}
	}
	// "calculo2" -> "calculo 2": separa un número pegado al final.
	out := make([]string, 0, len(fields))
	for _, t := range fields {
		cut := len(t)
		for cut > 0 && t[cut-1] >= '0' && t[cut-1] <= '9' {
			cut--
		}
		if cut > 0 && cut < len(t) {
			out = append(out, t[:cut], t[cut:])
		} else {
			out = append(out, t)
		}
	}
	return out
}

// subjectKeyTokens: tokens base con abreviaturas expandidas y sin stopwords.
func subjectKeyTokens(raw string) []string {
	var out []string
	for _, t := range baseTokens(raw) {
		expanded := []string{t}
		if full, ok := subjectAbbreviations[t]; ok {
			expanded = strings.Fields(full)
		}
		for _, e := range expanded {
			if !subjectStopwords[e] {
				out = append(out, e)
			}
		}
	}
	return out
}

func numericTokens(tokens []string) []string {
	var nums []string
	for _, t := range tokens {
		if t != "" && strings.Trim(t, "0123456789") == "" {
			nums = append(nums, t)
		}
	}
	return nums
}

// scoreSubjectName devuelve 0..1: 1 exacto; ~0.85-0.95 prefijo (escritura
// en vivo); ~0.7-0.85 cada palabra es prefijo de una palabra del candidato;
// si no, similitud difusa (bigramas / Levenshtein) acotada a 0.8. Un número
// distinto ("Cálculo 4" vs "Cálculo I") castiga fuerte.
func scoreSubjectName(qKey string, qTokens, qNumbers []string, c nameCandidate) float64 {
	if qKey == c.key {
		return 1
	}
	var score float64
	switch {
	case strings.HasPrefix(c.key, qKey):
		score = 0.85 + 0.1*float64(len(qKey))/float64(len(c.key))
	case tokensArePrefixes(qTokens, strings.Fields(c.key)):
		score = 0.7 + 0.15*float64(len(qKey))/float64(len(c.key))
	default:
		score = 0.8 * maxFloat(diceBigrams(qKey, c.key), levenshteinSimilarity(qKey, c.key))
	}
	if len(qNumbers) > 0 {
		switch {
		case len(c.numbers) == 0:
			score *= 0.7
		case !sameStrings(qNumbers, c.numbers):
			score *= 0.5
		}
	}
	return score
}

// tokensArePrefixes: cada token de la consulta es prefijo de un token
// distinto del candidato ("prog objetos" ~ "programacion orientada objetos").
func tokensArePrefixes(q, c []string) bool {
	if len(q) == 0 || len(q) > len(c) {
		return false
	}
	used := make([]bool, len(c))
	for _, qt := range q {
		found := false
		for i, ct := range c {
			if !used[i] && strings.HasPrefix(ct, qt) {
				used[i] = true
				found = true
				break
			}
		}
		if !found {
			return false
		}
	}
	return true
}

func diceBigrams(a, b string) float64 {
	ba, bb := bigrams(a), bigrams(b)
	if len(ba) == 0 || len(bb) == 0 {
		return 0
	}
	counts := map[string]int{}
	for _, g := range ba {
		counts[g]++
	}
	inter := 0
	for _, g := range bb {
		if counts[g] > 0 {
			counts[g]--
			inter++
		}
	}
	return 2 * float64(inter) / float64(len(ba)+len(bb))
}

func bigrams(s string) []string {
	r := []rune(s)
	if len(r) < 2 {
		return nil
	}
	out := make([]string, 0, len(r)-1)
	for i := 0; i < len(r)-1; i++ {
		out = append(out, string(r[i:i+2]))
	}
	return out
}

func levenshteinSimilarity(a, b string) float64 {
	ra, rb := []rune(a), []rune(b)
	longest := max(len(ra), len(rb))
	if longest == 0 {
		return 1
	}
	prev := make([]int, len(rb)+1)
	cur := make([]int, len(rb)+1)
	for j := range prev {
		prev[j] = j
	}
	for i := 1; i <= len(ra); i++ {
		cur[0] = i
		for j := 1; j <= len(rb); j++ {
			cost := 1
			if ra[i-1] == rb[j-1] {
				cost = 0
			}
			cur[j] = min(prev[j]+1, cur[j-1]+1, prev[j-1]+cost)
		}
		prev, cur = cur, prev
	}
	return 1 - float64(prev[len(rb)])/float64(longest)
}

// sanitizeAIName se queda con la primera línea, sin comillas ni puntuación
// final, y rechaza respuestas que no parecen un nombre de ramo.
func sanitizeAIName(raw string) string {
	line := strings.TrimSpace(strings.SplitN(strings.TrimSpace(raw), "\n", 2)[0])
	line = strings.Trim(line, "\"'`*«»“”. ")
	line = strings.TrimPrefix(line, "Nombre:")
	line = strings.TrimSpace(line)
	if line == "" || len([]rune(line)) > 80 || len(strings.Fields(line)) > 8 {
		return ""
	}
	return line
}

func sameStrings(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func maxFloat(a, b float64) float64 {
	if a > b {
		return a
	}
	return b
}

func round2(v float64) float64 {
	return float64(int(v*100+0.5)) / 100
}
