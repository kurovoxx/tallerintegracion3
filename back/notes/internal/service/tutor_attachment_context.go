package service

// Selección CONTEXTUAL de adjuntos del Tutor IA (5_4_3).
//
// Además de las referencias explícitas («el PDF», «la segunda imagen»), usa
// la conversación: los estados guardados de las respuestas anteriores dicen
// qué archivos se leyeron. Una pregunta de seguimiento que busca un dato de
// esos archivos («¿qué fecha aparece?», «¿y el estado de esa solicitud?»)
// vuelve a enviarlos (su contenido no sigue disponible para Gemini entre
// turnos). Una pregunta que se responde con lo ya dicho o con el texto del
// apunte no envía archivos (1 unidad de cuota). Si la pregunta pide un dato
// que no está en el texto y no hay archivos activos, se ofrece elegir.
//
// Todo es local (sin llamadas extra a Gemini) y ocurre antes de cobrar.

import (
	"strings"

	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

// Razones de la selección (se devuelven en la vista previa/aclaración).
const (
	selectionExplicit    = "explicit"       // la pregunta nombra el archivo
	selectionFollowUp    = "follow_up"      // continúa con archivos ya leídos
	selectionMaybeInFile = "maybe_in_files" // dato que no está en el texto
)

// tutorSelectionContext: lo que la selección sabe de la conversación.
type tutorSelectionContext struct {
	NoteText string
	// Recent: últimos mensajes guardados de ESTA conversación (con estados).
	Recent []*model.TutorMessage
}

// followUpWindow: cuántas respuestas recientes se miran para decidir qué
// archivos siguen «activos» en la conversación.
const followUpWindow = 3

var (
	// Señales de que la pregunta busca un dato concreto (del archivo).
	tutorLookupWords = wordSet("fecha fechas estado estados pagina paginas pag valor valores dato datos numero numeros codigo codigos cifra cifras cantidad cantidades nombre nombres total totales resultado resultados tabla tablas fila filas columna columnas porcentaje monto montos cuanto cuanta cuantos cuantas aparece aparecen dice dicen pone muestra muestran indica indican figura figuran sale salen escrito escrita menciona mencionan segun alli ahi linea lineas parrafo seccion titulo firma autor responsable solicitud registro hora lugar precio medida medidas unidad unidades eje leyenda etiqueta barra barras punto puntos cual cuales quien quienes cuando donde")
	// Señales fuertes: aun con «explícame», piden mirar el archivo.
	tutorStrongLookup = wordSet("aparece aparecen pagina paginas pag fecha estado valor valores dato datos codigo cuanto cuanta cuantos cuantas dice pone muestra figura segun alli ahi")
	// Referencias a lo ya dicho en la conversación (no al archivo).
	tutorExplainPhrases = []string{"acabas de", "mencionaste", "dijiste", "explicaste", "tu respuesta", "lo que dijiste", "en palabras simples", "en palabras sencillas", "que significa", "por que", "como funciona", "dame un ejemplo", "un ejemplo", "resume", "resumen", "simplifica", "explicame mejor", "no entiendo"}
	// Palabras vacías para comparar términos.
	tutorStopWords = wordSet("que cual cuales como cuando donde quien quienes para pero porque sobre entre desde hasta este esta estos estas ese esa esos esas eso esto aquel aquella tiene tienen tenia era eran fue fueron esta estan hay habia puede pueden debe deben del los las una uno unos unas por con sin mas menos muy tambien solo cada todo toda todos todas otra otro otros otras puedes podrias dime decir explica explicame quiero saber sabes ahora entonces luego bien cosa cosas")
)

// activeAttachments: archivos leídos en la respuesta más reciente que usó
// archivos, si está dentro de la ventana de seguimiento.
func activeAttachments(cands []*tutorAttachmentCandidate, recent []*model.TutorMessage) ([]*tutorAttachmentCandidate, string) {
	byID := map[string]*tutorAttachmentCandidate{}
	for _, c := range cands {
		byID[strings.ToLower(c.att.ID)] = c
	}
	seen := 0
	for i := len(recent) - 1; i >= 0 && seen < followUpWindow; i-- {
		m := recent[i]
		if m.Role != model.TutorRoleAssistant {
			continue
		}
		seen++
		var out []*tutorAttachmentCandidate
		for _, r := range m.Attachments {
			if r.Status != AttachmentStatusRead {
				continue
			}
			if c := byID[strings.ToLower(r.ID)]; c != nil {
				out = append(out, c)
			}
		}
		if len(out) > 0 {
			return out, m.Content
		}
	}
	return nil, ""
}

func hasPhrase(normalized string, phrases []string) bool {
	for _, p := range phrases {
		if strings.Contains(normalized, p) {
			return true
		}
	}
	return false
}

// significantTerms: palabras con contenido (≥ 4 letras, no vacías ni de
// tipo de archivo ni señales genéricas).
func significantTerms(s string) []string {
	var out []string
	for _, t := range tutorTokens(s) {
		if len([]rune(t)) < 4 || isDigits(t) || tutorStopWords[t] || tutorLookupWords[t] ||
			tutorImageWords[t] || tutorPDFWords[t] || tutorAnyWords[t] {
			continue
		}
		out = append(out, t)
	}
	return out
}

// stemTerm compara singulares y plurales simples («experimento» /
// «experimentos», «solicitud» / «solicitudes»).
func stemTerm(t string) string {
	r := []rune(t)
	switch {
	case len(r) > 5 && strings.HasSuffix(t, "es"):
		return string(r[:len(r)-2])
	case len(r) > 4 && strings.HasSuffix(t, "s"):
		return string(r[:len(r)-1])
	}
	return t
}

// stemSet: raíces de las palabras de un texto.
func stemSet(s string) map[string]bool {
	out := map[string]bool{}
	for _, t := range tutorTokens(s) {
		out[stemTerm(t)] = true
	}
	return out
}

// selectTutorAttachmentsInContext decide los adjuntos de una pregunta usando
// también la conversación. Devuelve la razón (para la vista previa).
func selectTutorAttachmentsInContext(question string, cands []*tutorAttachmentCandidate, sc tutorSelectionContext) (tutorAttachmentSelection, string) {
	sel := selectTutorAttachments(question, cands)
	if len(sel.Selected) > 0 || sel.Clarify {
		return sel, selectionExplicit
	}
	if len(cands) == 0 {
		return sel, ""
	}
	norm := " " + strings.Join(tutorTokens(question), " ") + " "
	toks := tutorTokens(question)
	lookup, strong := false, false
	for _, t := range toks {
		if tutorLookupWords[t] {
			lookup = true
		}
		if tutorStrongLookup[t] {
			strong = true
		}
	}
	explain := hasPhrase(norm, tutorExplainPhrases)
	noteStems := stemSet(sc.NoteText)

	// 1. Seguimiento de archivos ya leídos en la conversación.
	if active, fileAnswer := activeAttachments(cands, sc.Recent); len(active) > 0 {
		if explain && !strong {
			return sel, "" // se responde con lo ya dicho: sin archivos
		}
		follows := lookup
		if !follows {
			// Términos que solo salieron del archivo (están en la respuesta
			// que lo usó, pero no en el texto del apunte).
			answerStems := stemSet(fileAnswer)
			for _, t := range significantTerms(question) {
				if answerStems[stemTerm(t)] && !noteStems[stemTerm(t)] {
					follows = true
					break
				}
			}
		}
		if follows {
			sel.Selected = active
			if len(sel.Selected) > 0 {
				return sel, selectionFollowUp
			}
		}
		return sel, ""
	}

	// 2. Sin archivos activos: un dato concreto que el texto del apunte no
	// contiene puede estar en los archivos → ofrecer elegir (sin cuota).
	if lookup && !explain {
		terms := significantTerms(question)
		missing := 0
		for _, t := range terms {
			if !noteStems[stemTerm(t)] {
				missing++
			}
		}
		if len(terms) > 0 && missing*2 >= len(terms) {
			sel.Clarify, sel.Options = true, cands
			return sel, selectionMaybeInFile
		}
	}
	return sel, ""
}
