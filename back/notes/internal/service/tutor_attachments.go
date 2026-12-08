package service

// Adjuntos del Tutor IA (5_4_3, multimodal): qué PDF e imágenes del apunte
// necesita una pregunta, con qué etiqueta se presentan, cómo se descargan de
// Drive (con la cuenta del autor, tras comprobar el acceso del solicitante) y
// cómo se validan antes de enviarlos a la IA.
//
// La selección es determinista y local (sin llamadas extra a Gemini): usa el
// tipo de archivo, ordinales («la segunda imagen»), su etiqueta («Imagen 2»),
// el nombre del archivo y el texto alternativo del Markdown. Si hay varios
// candidatos posibles y nada permite elegir, pide aclaración en vez de enviar
// todos.

import (
	"container/list"
	"context"
	"errors"
	"fmt"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/aitutor"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/drive"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

// TutorAttachmentConsentVersion es la versión del aviso de consentimiento
// del Tutor IA (envío de los adjuntos del apunte a Google Gemini). Exclusivo
// del tutor: PDF → Markdown no lo usa. Cambiarla obliga a volver a aceptar.
const TutorAttachmentConsentVersion = "2026-12-08.2"

// Estados de un adjunto en una respuesta del tutor.
const (
	AttachmentStatusRead          = "read"                 // enviado a Gemini junto con la pregunta
	AttachmentStatusUnreadable    = "unreadable"           // dañado, cifrado, no disponible en Drive o contenido no coincide
	AttachmentStatusTooLarge      = "too_large"            // supera el máximo por archivo
	AttachmentStatusTooManyPages  = "too_many_pages"       // PDF con más páginas que el máximo
	AttachmentStatusLimitExceeded = "limit_exceeded"       // supera el número o el total de bytes por pregunta
	AttachmentStatusUnsupported   = "unsupported"          // tipo no compatible (solo PDF, JPEG y PNG)
	AttachmentStatusNoConsent     = "not_sent_no_consent"  // sin consentimiento vigente
	AttachmentStatusDeclined      = "not_sent_declined"    // el usuario eligió responder solo con el texto
	AttachmentStatusUnavailable   = "not_sent_unavailable" // lectura de adjuntos desactivada (migración 010 ausente)
)

// TutorAttachmentUse describe qué pasó con un adjunto en una pregunta (se
// guarda tal cual, solo metadatos, en la respuesta del historial).
type TutorAttachmentUse = model.TutorAttachmentRecord

// TutorAttachmentOption: adjunto que el usuario puede elegir al aclarar.
type TutorAttachmentOption struct {
	ID        string `json:"id"`
	Label     string `json:"label"`
	Name      string `json:"name"`
	MimeType  string `json:"mime_type"`
	SizeBytes int    `json:"size_bytes,omitempty"`
}

// tutorAttachmentCandidate: adjunto del apunte con su etiqueta estable.
type tutorAttachmentCandidate struct {
	att      *model.Attachment
	label    string // «Imagen 2», «PDF 1»
	kind     string // image | pdf | other
	index    int    // posición dentro de su tipo (1-based)
	name     string
	alt      string
	nameToks map[string]bool
}

func (c *tutorAttachmentCandidate) option() TutorAttachmentOption {
	o := TutorAttachmentOption{ID: c.att.ID, Label: c.label, Name: c.name, MimeType: c.att.FileType}
	if c.att.FileSizeBytes != nil {
		o.SizeBytes = *c.att.FileSizeBytes
	}
	return o
}

func (c *tutorAttachmentCandidate) use(status, reason string) TutorAttachmentUse {
	return TutorAttachmentUse{ID: c.att.ID, Label: c.label, Name: c.name, MimeType: c.att.FileType, Status: status, Reason: reason}
}

var tutorAttachmentRefRe = regexp.MustCompile(`(!?)\[([^\]\n]*)\]\(\s*attachment:([0-9a-fA-F-]{36})\s*\)`)

// buildTutorAttachmentCandidates ordena los adjuntos como los ve el usuario
// (primero los insertados, en orden de aparición en el texto; después el
// resto por fecha) y les asigna etiquetas «Imagen N» / «PDF N».
func buildTutorAttachmentCandidates(atts []*model.Attachment, markdown string) []*tutorAttachmentCandidate {
	pos := map[string]int{}
	alts := map[string]string{}
	for _, m := range tutorAttachmentRefRe.FindAllStringSubmatchIndex(markdown, -1) {
		id := strings.ToLower(markdown[m[6]:m[7]])
		if _, seen := pos[id]; !seen {
			pos[id] = m[0]
			alts[id] = strings.TrimSpace(markdown[m[4]:m[5]])
		}
	}
	ordered := make([]*model.Attachment, 0, len(atts))
	for _, a := range atts {
		if a != nil {
			ordered = append(ordered, a)
		}
	}
	sort.SliceStable(ordered, func(i, j int) bool {
		pi, iok := pos[strings.ToLower(ordered[i].ID)]
		pj, jok := pos[strings.ToLower(ordered[j].ID)]
		switch {
		case iok && jok:
			return pi < pj
		case iok != jok:
			return iok
		case !ordered[i].CreatedAt.Equal(ordered[j].CreatedAt):
			return ordered[i].CreatedAt.Before(ordered[j].CreatedAt)
		default:
			// Empate de fecha (reloj de baja resolución): orden estable por
			// nombre y luego id, para que «Imagen 1» sea siempre la misma.
			ni, nj := attachmentSortName(ordered[i]), attachmentSortName(ordered[j])
			if ni != nj {
				return ni < nj
			}
			return ordered[i].ID < ordered[j].ID
		}
	})
	counts := map[string]int{}
	out := make([]*tutorAttachmentCandidate, 0, len(ordered))
	for _, a := range ordered {
		kind := "other"
		switch strings.ToLower(a.FileType) {
		case drive.MimePNG, drive.MimeJPEG:
			kind = "image"
		case drive.MimePDF:
			kind = "pdf"
		}
		counts[kind]++
		name := ""
		if a.FileName != nil {
			name = strings.TrimSpace(*a.FileName)
		}
		label := map[string]string{"image": "Imagen", "pdf": "PDF", "other": "Archivo"}[kind] + " " + strconv.Itoa(counts[kind])
		if name == "" {
			name = label
		}
		alt := alts[strings.ToLower(a.ID)]
		toks := map[string]bool{}
		for _, t := range tutorTokens(strings.TrimSuffix(name, filepath.Ext(name)) + " " + alt) {
			// Palabras de tipo («gráfico», «pdf», «documento»…) no
			// identifican un archivo concreto: deciden el grupo, no el nombre.
			if len([]rune(t)) >= 4 && !tutorGenericNameWords[t] && !isDigits(t) &&
				!tutorImageWords[t] && !tutorPDFWords[t] && !tutorAnyWords[t] {
				toks[t] = true
			}
		}
		out = append(out, &tutorAttachmentCandidate{att: a, label: label, kind: kind, index: counts[kind], name: name, alt: alt, nameToks: toks})
	}
	return out
}

// replaceTutorAttachmentRefs sustituye las referencias internas
// `attachment:<uuid>` del Markdown por etiquetas legibles, para que el modelo
// sepa qué adjunto es cada uno (y nunca vea identificadores sin sentido).
func replaceTutorAttachmentRefs(markdown string, cands []*tutorAttachmentCandidate) string {
	byID := map[string]*tutorAttachmentCandidate{}
	for _, c := range cands {
		byID[strings.ToLower(c.att.ID)] = c
	}
	return tutorAttachmentRefRe.ReplaceAllStringFunc(markdown, func(m string) string {
		sub := tutorAttachmentRefRe.FindStringSubmatch(m)
		c := byID[strings.ToLower(sub[3])]
		if c == nil {
			return "[adjunto no disponible]"
		}
		desc := c.label + " «" + c.name + "»"
		if alt := strings.TrimSpace(sub[2]); alt != "" {
			desc += ": " + alt
		}
		return "[" + desc + "]"
	})
}

var (
	tutorImageWords = wordSet("imagen imagenes foto fotos fotografia fotografias figura figuras grafico graficos grafica graficas diagrama diagramas esquema esquemas dibujo dibujos ilustracion ilustraciones captura capturas")
	tutorPDFWords   = wordSet("pdf pdfs documento documentos pagina paginas pag diapositiva diapositivas presentacion")
	tutorAnyWords   = wordSet("adjunto adjuntos adjunta adjuntas archivo archivos anexo anexos")
	tutorPluralWord = wordSet("imagenes fotos fotografias figuras graficos graficas diagramas esquemas dibujos ilustraciones capturas pdfs documentos adjuntos adjuntas archivos anexos todas todos ambas ambos compara comparar comparacion comparame comparalas comparalos diferencia diferencias")
	tutorAllWords   = wordSet("todas todos ambas ambos")
	tutorOrdinals   = map[string]int{"primera": 1, "primer": 1, "primero": 1, "segunda": 2, "segundo": 2, "tercera": 3, "tercer": 3, "tercero": 3, "cuarta": 4, "cuarto": 4, "quinta": 5, "quinto": 5, "sexta": 6, "sexto": 6, "ultima": -1, "ultimo": -1}
	tutorNumbers    = map[string]int{"dos": 2, "tres": 3, "cuatro": 4, "cinco": 5, "seis": 6}
	// Palabras de nombres de archivo que no identifican nada.
	tutorGenericNameWords = wordSet("imagen image img foto photo captura screenshot pantalla archivo file documento document scan escaneo untitled titulo copia copy final version adjunto attachment whatsapp")
)

func wordSet(s string) map[string]bool {
	m := map[string]bool{}
	for _, w := range strings.Fields(s) {
		m[w] = true
	}
	return m
}

func isDigits(s string) bool {
	for _, r := range s {
		if !unicode.IsDigit(r) {
			return false
		}
	}
	return s != ""
}

var tutorAccents = strings.NewReplacer("á", "a", "é", "e", "í", "i", "ó", "o", "ú", "u", "ü", "u", "ñ", "n", "º", "", "ª", "")

// tutorTokens normaliza (minúsculas, sin tildes) y separa en palabras.
func tutorTokens(s string) []string {
	s = tutorAccents.Replace(strings.ToLower(s))
	return strings.FieldsFunc(s, func(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsDigit(r) })
}

// tutorAttachmentSelection es el resultado de analizar la pregunta.
type tutorAttachmentSelection struct {
	Selected []*tutorAttachmentCandidate
	// Clarify: varios adjuntos posibles y nada permite elegir.
	Clarify bool
	Options []*tutorAttachmentCandidate
	// PageHint: página mencionada («página 3»), solo informativa.
	PageHint int
}

// selectTutorAttachments decide qué adjuntos necesita la pregunta. Sin
// referencias a adjuntos (ni por tipo ni por nombre), no selecciona ninguno:
// la pregunta sigue el flujo de solo texto.
func selectTutorAttachments(question string, cands []*tutorAttachmentCandidate) tutorAttachmentSelection {
	var sel tutorAttachmentSelection
	if len(cands) == 0 {
		return sel
	}
	toks := tutorTokens(question)
	var wantImage, wantPDF, wantAny, plural, all bool
	count := 0
	ordinals := map[int]bool{}
	qset := map[string]bool{}
	for i, t := range toks {
		qset[t] = true
		switch {
		case tutorImageWords[t]:
			wantImage = true
		case tutorPDFWords[t]:
			wantPDF = true
		case tutorAnyWords[t]:
			wantAny = true
		}
		if tutorPluralWord[t] {
			plural = true
		}
		if tutorAllWords[t] {
			all = true
		}
		if n, ok := tutorNumbers[t]; ok {
			count = n
		}
		if n, ok := tutorOrdinals[t]; ok {
			ordinals[n] = true
		}
		// «imagen 2», «figura 3», «pdf 1»; «página 3» es una página, no un adjunto.
		if isDigits(t) && i > 0 {
			n, _ := strconv.Atoi(t)
			prev := toks[i-1]
			switch {
			case prev == "pagina" || prev == "pag" || prev == "paginas":
				sel.PageHint = n
			case tutorImageWords[prev] || tutorPDFWords[prev] || tutorAnyWords[prev] || prev == "numero" || prev == "n":
				ordinals[n] = true
			}
		}
	}

	// 1. Por nombre o texto alternativo («la imagen del circuito»).
	var byName []*tutorAttachmentCandidate
	for _, c := range cands {
		for t := range c.nameToks {
			if qset[t] {
				byName = append(byName, c)
				break
			}
		}
	}

	// 2. Grupo según el tipo mencionado. «gráfico de la página 3 del PDF»
	// habla del PDF; si no hay del tipo pedido, se usa el otro (un gráfico
	// puede estar dentro de un PDF y un «documento» puede ser una foto).
	pick := func(kind string) []*tutorAttachmentCandidate {
		var out []*tutorAttachmentCandidate
		for _, c := range cands {
			if kind == "" || c.kind == kind {
				out = append(out, c)
			}
		}
		return out
	}
	var pool []*tutorAttachmentCandidate
	switch {
	case wantPDF:
		if pool = pick("pdf"); len(pool) == 0 {
			pool = pick("image")
		}
	case wantImage:
		if pool = pick("image"); len(pool) == 0 {
			pool = pick("pdf")
		}
	case wantAny:
		pool = pick("")
	}
	if len(byName) > 0 {
		narrowed := byName
		if len(pool) > 0 {
			inPool := map[*tutorAttachmentCandidate]bool{}
			for _, c := range pool {
				inPool[c] = true
			}
			var both []*tutorAttachmentCandidate
			for _, c := range byName {
				if inPool[c] {
					both = append(both, c)
				}
			}
			if len(both) > 0 {
				narrowed = both
			}
		}
		if len(narrowed) == 1 || plural {
			sel.Selected = narrowed
			return sel
		}
		sel.Clarify, sel.Options = true, narrowed
		return sel
	}
	if len(pool) == 0 {
		return sel // la pregunta no habla de adjuntos
	}

	// 3. Ordinales: «la segunda imagen», «imagen 2», «el último PDF».
	if len(ordinals) > 0 {
		var chosen []*tutorAttachmentCandidate
		for n := range ordinals {
			idx := n
			if n == -1 {
				idx = len(pool)
			}
			if idx < 1 || idx > len(pool) {
				sel.Clarify, sel.Options = true, pool
				return sel
			}
			chosen = append(chosen, pool[idx-1])
		}
		sort.SliceStable(chosen, func(i, j int) bool { return chosen[i].index < chosen[j].index })
		sel.Selected = chosen
		return sel
	}
	// 4. Varios: «compara las dos imágenes», «todos los adjuntos».
	if plural || all {
		if count > 0 && count != len(pool) && !all {
			sel.Clarify, sel.Options = true, pool
			return sel
		}
		sel.Selected = pool
		return sel
	}
	// 5. Uno solo posible.
	if len(pool) == 1 {
		sel.Selected = pool
		return sel
	}
	sel.Clarify, sel.Options = true, pool
	return sel
}

// --- Caché local de descargas (solo en memoria, en Notes) ---

// tutorAttachmentCache guarda durante unos minutos los bytes descargados de
// Drive para no repetir la descarga en preguntas seguidas. No reduce los
// tokens de Gemini (el archivo se envía igual). La clave incluye al
// solicitante: nunca se comparte contenido entre usuarios; y el acceso al
// apunte se comprueba SIEMPRE antes de consultarla.
type tutorAttachmentCache struct {
	mu       sync.Mutex
	ttl      time.Duration
	maxBytes int
	used     int
	ll       *list.List
	items    map[string]*list.Element
	now      func() time.Time
}

type tutorCacheEntry struct {
	key      string
	data     []byte
	mimeType string
	expires  time.Time
}

func newTutorAttachmentCache(ttl time.Duration, maxBytes int) *tutorAttachmentCache {
	return &tutorAttachmentCache{ttl: ttl, maxBytes: maxBytes, ll: list.New(), items: map[string]*list.Element{}, now: time.Now}
}

func tutorCacheKey(requesterID string, a *model.Attachment) string {
	size := -1
	if a.FileSizeBytes != nil {
		size = *a.FileSizeBytes
	}
	return requesterID + "|" + a.ID + "|" + a.ExternalFileID + "|" + strconv.Itoa(size)
}

func (c *tutorAttachmentCache) get(key string) ([]byte, string, bool) {
	if c == nil || c.ttl <= 0 || c.maxBytes <= 0 {
		return nil, "", false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	el, ok := c.items[key]
	if !ok {
		return nil, "", false
	}
	e := el.Value.(*tutorCacheEntry)
	if c.now().After(e.expires) {
		c.removeLocked(el)
		return nil, "", false
	}
	c.ll.MoveToFront(el)
	return e.data, e.mimeType, true
}

func (c *tutorAttachmentCache) put(key string, data []byte, mimeType string) {
	if c == nil || c.ttl <= 0 || c.maxBytes <= 0 || len(data) > c.maxBytes {
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if el, ok := c.items[key]; ok {
		c.removeLocked(el)
	}
	el := c.ll.PushFront(&tutorCacheEntry{key: key, data: data, mimeType: mimeType, expires: c.now().Add(c.ttl)})
	c.items[key] = el
	c.used += len(data)
	for c.used > c.maxBytes && c.ll.Len() > 0 {
		c.removeLocked(c.ll.Back())
	}
}

func (c *tutorAttachmentCache) removeLocked(el *list.Element) {
	e := el.Value.(*tutorCacheEntry)
	c.ll.Remove(el)
	delete(c.items, e.key)
	c.used -= len(e.data)
}

// --- Descarga y validación ---

// collectTutorAttachments descarga y valida los adjuntos elegidos, aplicando
// los límites. El llamador YA comprobó el acceso del solicitante al apunte
// (NoteService.Get) y los candidatos salen de ListAttachments del propio
// apunte (no de identificadores del cliente sin validar).
func (s *NoteTutorService) collectTutorAttachments(ctx context.Context, requesterID string, note *model.Note, chosen []*tutorAttachmentCandidate) ([]aitutor.Attachment, []TutorAttachmentUse) {
	lim := s.limits
	payloads := make([]aitutor.Attachment, 0, len(chosen))
	uses := make([]TutorAttachmentUse, 0, len(chosen))
	total := 0
	fetchCtx, cancel := context.WithTimeout(ctx, lim.AttachmentFetchTimeout)
	defer cancel()
	for i, c := range chosen {
		a := c.att
		if a.NoteID != note.ID {
			// Defensa: nunca enviar un adjunto de otro apunte.
			uses = append(uses, c.use(AttachmentStatusUnreadable, "El archivo no pertenece a este apunte"))
			continue
		}
		if i >= lim.MaxAttachments {
			uses = append(uses, c.use(AttachmentStatusLimitExceeded, fmt.Sprintf("Se pueden leer hasta %d adjuntos por pregunta", lim.MaxAttachments)))
			continue
		}
		if c.kind == "other" {
			uses = append(uses, c.use(AttachmentStatusUnsupported, "Solo se pueden leer PDF, JPEG y PNG"))
			continue
		}
		if a.FileSizeBytes != nil && *a.FileSizeBytes > lim.MaxAttachmentBytes {
			uses = append(uses, c.use(AttachmentStatusTooLarge, "Supera "+humanMB(lim.MaxAttachmentBytes)+" por archivo"))
			continue
		}
		if a.FileSizeBytes != nil && total+*a.FileSizeBytes > lim.MaxTotalAttachmentBytes {
			uses = append(uses, c.use(AttachmentStatusLimitExceeded, "Supera "+humanMB(lim.MaxTotalAttachmentBytes)+" de adjuntos por pregunta"))
			continue
		}
		data, err := s.downloadTutorAttachment(fetchCtx, requesterID, note, a)
		if err != nil {
			if errors.Is(err, errTutorAttachmentTooLarge) {
				uses = append(uses, c.use(AttachmentStatusTooLarge, "Supera "+humanMB(lim.MaxAttachmentBytes)+" por archivo"))
			} else {
				uses = append(uses, c.use(AttachmentStatusUnreadable, "No se pudo descargar el archivo desde Google Drive"))
			}
			continue
		}
		if len(data) > lim.MaxAttachmentBytes {
			uses = append(uses, c.use(AttachmentStatusTooLarge, "Supera "+humanMB(lim.MaxAttachmentBytes)+" por archivo"))
			continue
		}
		if total+len(data) > lim.MaxTotalAttachmentBytes {
			uses = append(uses, c.use(AttachmentStatusLimitExceeded, "Supera "+humanMB(lim.MaxTotalAttachmentBytes)+" de adjuntos por pregunta"))
			continue
		}
		info, err := InspectTutorMedia(data, strings.ToLower(a.FileType))
		switch {
		case errors.Is(err, ErrTutorMediaUnsupported):
			uses = append(uses, c.use(AttachmentStatusUnsupported, "Solo se pueden leer PDF, JPEG y PNG"))
			continue
		case errors.Is(err, ErrTutorMediaMismatch):
			uses = append(uses, c.use(AttachmentStatusUnreadable, "El contenido no corresponde al tipo de archivo"))
			continue
		case err != nil:
			uses = append(uses, c.use(AttachmentStatusUnreadable, "El archivo está dañado, cifrado o no se puede leer"))
			continue
		}
		if info.MimeType == TutorMimePDF && info.Pages > lim.MaxPDFPages {
			u := c.use(AttachmentStatusTooManyPages, fmt.Sprintf("Tiene %d páginas; el máximo es %d", info.Pages, lim.MaxPDFPages))
			u.Pages = info.Pages
			uses = append(uses, u)
			continue
		}
		total += len(data)
		u := c.use(AttachmentStatusRead, "")
		u.MimeType = info.MimeType
		u.Pages = info.Pages
		uses = append(uses, u)
		payloads = append(payloads, aitutor.Attachment{Label: c.label, Name: c.name, MimeType: info.MimeType, Pages: info.Pages, Data: data})
	}
	return payloads, uses
}

var errTutorAttachmentTooLarge = errors.New("adjunto demasiado grande")

func (s *NoteTutorService) downloadTutorAttachment(ctx context.Context, requesterID string, note *model.Note, a *model.Attachment) ([]byte, error) {
	key := tutorCacheKey(requesterID, a)
	if data, _, ok := s.attachmentCache.get(key); ok {
		return data, nil
	}
	if s.notes == nil || s.notes.drive == nil {
		return nil, errors.New("drive no configurado")
	}
	var data []byte
	var mimeType string
	err := retryDriveOperation(ctx, driveRetryMaxAttempts, func() error {
		var derr error
		data, mimeType, derr = s.notes.observedDriveDownloadAttachment(ctx, note.UserID, a.ExternalFileID)
		return derr
	})
	if err != nil {
		var de *drive.DriveError
		if errors.As(err, &de) && de.Code == 413 {
			return nil, errTutorAttachmentTooLarge
		}
		return nil, err
	}
	s.attachmentCache.put(key, data, mimeType)
	return data, nil
}

func humanMB(n int) string {
	mb := float64(n) / (1 << 20)
	if mb == float64(int(mb)) {
		return fmt.Sprintf("%d MB", int(mb))
	}
	return fmt.Sprintf("%.1f MB", mb)
}

func attachmentSortName(a *model.Attachment) string {
	if a.FileName == nil {
		return ""
	}
	return strings.ToLower(*a.FileName)
}
