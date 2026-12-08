package service

import (
	"context"
	"errors"
	"log"
	"sort"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/aitutor"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/utils"
)

// AttachmentStatusNotNeeded: adjunto del apunte que la pregunta no necesitaba
// (solo aparece en el manifiesto que recibe la IA).
const AttachmentStatusNotNeeded = "not_needed"

// noteAttachmentCandidates lista los adjuntos del apunte desde la base. Si la
// base falla, el tutor sigue con el texto (sin fingir que hay adjuntos).
func (s *NoteTutorService) noteAttachmentCandidates(ctx context.Context, note *model.Note, markdown string) ([]*tutorAttachmentCandidate, error) {
	atts, err := s.notes.ListAttachments(ctx, note.ID)
	if err != nil {
		log.Printf("notes: tutor IA note=%s no se pudieron listar los adjuntos: %v", note.ID, err)
		return nil, ErrInternalDatabase
	}
	own := atts[:0:0]
	for _, a := range atts {
		if a != nil && a.NoteID == note.ID {
			own = append(own, a)
		}
	}
	return buildTutorAttachmentCandidates(own, markdown), nil
}

type tutorAttachmentPlan struct {
	// toFetch: adjuntos a descargar y enviar (consentimiento vigente).
	toFetch []*tutorAttachmentCandidate
	// uses: adjuntos necesarios que NO se enviarán (rechazado, función
	// desactivada), ya resueltos.
	uses []TutorAttachmentUse
}

// planTutorAttachments decide qué adjuntos necesita la pregunta y si pueden
// enviarse. Devuelve 409 para pedir aclaración o consentimiento ANTES de
// llamar a la IA (sin consumir cuota).
func (s *NoteTutorService) planTutorAttachments(ctx context.Context, requesterID, question string, cands []*tutorAttachmentCandidate, ids []string, textOnly bool, sc tutorSelectionContext) (tutorAttachmentPlan, error) {
	var plan tutorAttachmentPlan
	var selected []*tutorAttachmentCandidate
	if len(ids) > 0 {
		var err error
		if selected, err = explicitTutorAttachments(cands, ids); err != nil {
			return plan, err
		}
	} else {
		sel, reason := selectTutorAttachmentsInContext(question, cands, sc)
		switch {
		case sel.Clarify && textOnly:
			if reason != selectionMaybeInFile {
				selected = sel.Options // se informan como no enviados
			}
		case sel.Clarify:
			msg := "¿A qué archivo del apunte te refieres? Elige uno o varios"
			if reason == selectionMaybeInFile {
				msg = "Ese dato no aparece en el texto del apunte. ¿Reviso algún archivo?"
			}
			return plan, &TutorError{Status: 409, Code: utils.ErrAttachmentClarification,
				Message: msg,
				Details: map[string]any{"options": tutorOptions(sel.Options), "page_hint": sel.PageHint, "reason": reason}}
		default:
			selected = sel.Selected
		}
	}
	if len(selected) == 0 {
		return plan, nil
	}
	switch {
	case textOnly:
		for _, c := range selected {
			plan.uses = append(plan.uses, c.use(AttachmentStatusDeclined, "Elegiste responder solo con el texto del apunte"))
		}
		return plan, nil
	case s.consent == nil:
		for _, c := range selected {
			plan.uses = append(plan.uses, c.use(AttachmentStatusUnavailable, "La lectura de adjuntos no está disponible"))
		}
		return plan, nil
	}
	consent, err := s.consent.Get(ctx, requesterID)
	if err != nil {
		log.Printf("notes: tutor IA no se pudo leer el consentimiento de adjuntos: %v", err)
		return plan, ErrInternalDatabase
	}
	if !consent.ActiveFor(TutorAttachmentConsentVersion) {
		return plan, &TutorError{Status: 409, Code: utils.ErrAttachmentConsentRequired,
			Message: "Para leer los PDF e imágenes del apunte necesitas autorizar su envío a Google Gemini",
			Details: map[string]any{"consent_version": TutorAttachmentConsentVersion, "attachments": tutorOptions(selected)}}
	}
	plan.toFetch = selected
	return plan, nil
}

// explicitTutorAttachments valida la elección del usuario: cada id debe ser
// un adjunto de ESTE apunte (los ids del cliente nunca se usan sin validar).
func explicitTutorAttachments(cands []*tutorAttachmentCandidate, ids []string) ([]*tutorAttachmentCandidate, error) {
	byID := map[string]*tutorAttachmentCandidate{}
	for _, c := range cands {
		byID[strings.ToLower(c.att.ID)] = c
	}
	seen := map[string]bool{}
	var out []*tutorAttachmentCandidate
	for _, raw := range ids {
		id := strings.ToLower(strings.TrimSpace(raw))
		c := byID[id]
		if !utils.ValidateUUID(id) || c == nil {
			return nil, &TutorError{Status: 400, Code: utils.ErrInvalidAttachment, Message: "Uno de los archivos elegidos no pertenece a este apunte"}
		}
		if !seen[id] {
			seen[id] = true
			out = append(out, c)
		}
	}
	sort.SliceStable(out, func(i, j int) bool { return candidateOrder(cands, out[i]) < candidateOrder(cands, out[j]) })
	return out, nil
}

func candidateOrder(cands []*tutorAttachmentCandidate, c *tutorAttachmentCandidate) int {
	for i, x := range cands {
		if x == c {
			return i
		}
	}
	return len(cands)
}

func tutorOptions(cs []*tutorAttachmentCandidate) []TutorAttachmentOption {
	out := make([]TutorAttachmentOption, 0, len(cs))
	for _, c := range cs {
		out = append(out, c.option())
	}
	return out
}

// orderAttachmentUses deja los estados en el orden del apunte.
func orderAttachmentUses(uses []TutorAttachmentUse, cands []*tutorAttachmentCandidate) []TutorAttachmentUse {
	pos := map[string]int{}
	for i, c := range cands {
		pos[c.att.ID] = i
	}
	sort.SliceStable(uses, func(i, j int) bool { return pos[uses[i].ID] < pos[uses[j].ID] })
	return uses
}

// tutorAttachmentManifest: adjuntos del apunte que NO viajan a la IA, con su
// estado (los leídos viajan como datos). Así el tutor sabe qué existe y qué
// no pudo leer, y no afirma haber examinado un archivo que no recibió.
func tutorAttachmentManifest(cands []*tutorAttachmentCandidate, uses []TutorAttachmentUse) []aitutor.AttachmentManifestEntry {
	byID := map[string]TutorAttachmentUse{}
	for _, u := range uses {
		byID[u.ID] = u
	}
	var out []aitutor.AttachmentManifestEntry
	for _, c := range cands {
		status := AttachmentStatusNotNeeded
		if u, ok := byID[c.att.ID]; ok {
			if u.Status == AttachmentStatusRead {
				continue
			}
			status = u.Status
		}
		out = append(out, aitutor.AttachmentManifestEntry{Label: c.label, Name: c.name, MimeType: c.att.FileType, Status: status})
	}
	return out
}

// TutorAttachmentPreview: qué adjuntos usaría una pregunta, sin descargarlos
// ni llamar a la IA (para mostrar el consentimiento, pedir aclaración o
// avisar del coste antes de enviar). La decisión final la vuelve a tomar Ask.
type TutorAttachmentPreview struct {
	Available int `json:"available"`
	// Reason: explicit | follow_up | maybe_in_files (vacío = sin archivos).
	Reason             string                  `json:"reason,omitempty"`
	Selected           []TutorAttachmentOption `json:"selected"`
	NeedsClarification bool                    `json:"needs_clarification"`
	Options            []TutorAttachmentOption `json:"options,omitempty"`
	PageHint           int                     `json:"page_hint,omitempty"`
	FeatureAvailable   bool                    `json:"feature_available"`
	ConsentGranted     bool                    `json:"consent_granted"`
	ConsentVersion     string                  `json:"consent_version"`
	QuotaCost          int                     `json:"quota_cost"`
}

func (s *NoteTutorService) PreviewAttachments(ctx context.Context, requesterID, noteID, question, conversationID string) (*TutorAttachmentPreview, error) {
	question = strings.TrimSpace(question)
	if question == "" {
		return nil, &TutorError{Status: 400, Code: utils.ErrQuestionRequired, Message: "Escribe una pregunta"}
	}
	if utf8.RuneCountInString(question) > s.limits.MaxQuestionChars {
		return nil, &TutorError{Status: 400, Code: utils.ErrQuestionTooLong, Message: "La pregunta es demasiado larga"}
	}
	if err := s.notes.CheckReadable(ctx, requesterID, noteID); err != nil {
		return nil, err
	}
	out := &TutorAttachmentPreview{Selected: []TutorAttachmentOption{}, ConsentVersion: TutorAttachmentConsentVersion, QuotaCost: 1, FeatureAvailable: s.consent != nil}
	atts, err := s.notes.ListAttachments(ctx, noteID)
	if err != nil {
		return nil, ErrInternalDatabase
	}
	if len(atts) == 0 {
		return out, nil
	}
	// El orden y las etiquetas dependen del Markdown (adjuntos insertados).
	note, err := s.notes.Get(ctx, requesterID, noteID)
	if err != nil {
		return nil, err
	}
	content := ""
	if note.Content != nil {
		content = *note.Content
	}
	cands, err := s.noteAttachmentCandidates(ctx, note, content)
	if err != nil {
		return nil, err
	}
	out.Available = len(cands)
	sc := tutorSelectionContext{NoteText: content}
	if conversationID = strings.ToLower(strings.TrimSpace(conversationID)); conversationID != "" && s.store != nil {
		conv, err := s.ownedConversation(ctx, s.store, requesterID, noteID, conversationID)
		if err != nil {
			return nil, err
		}
		if sc.Recent, err = s.store.RecentMessages(ctx, conv.ID, followUpWindow*2); err != nil {
			return nil, ErrInternalDatabase
		}
	}
	sel, reason := selectTutorAttachmentsInContext(question, cands, sc)
	out.Reason = reason
	out.PageHint = sel.PageHint
	if sel.Clarify {
		out.NeedsClarification = true
		out.Options = tutorOptions(sel.Options)
	} else {
		out.Selected = tutorOptions(sel.Selected)
	}
	if s.consent != nil {
		c, err := s.consent.Get(ctx, requesterID)
		if err != nil {
			return nil, ErrInternalDatabase
		}
		out.ConsentGranted = c.ActiveFor(TutorAttachmentConsentVersion)
	}
	if len(out.Selected) > 0 && out.FeatureAvailable {
		out.QuotaCost = 2
	}
	return out, nil
}

// TutorConsentView: estado del consentimiento de adjuntos del usuario.
type TutorConsentView struct {
	Available       bool       `json:"available"`
	Granted         bool       `json:"granted"`
	Version         string     `json:"version"`
	AcceptedVersion string     `json:"accepted_version,omitempty"`
	GrantedAt       *time.Time `json:"granted_at,omitempty"`
	RevokedAt       *time.Time `json:"revoked_at,omitempty"`
}

func errAttachmentsUnavailable() error {
	return &TutorError{Status: 503, Code: utils.ErrAttachmentsUnavailable, Message: "La lectura de PDF e imágenes no está disponible en este momento"}
}

func (s *NoteTutorService) ConsentStatus(ctx context.Context, requesterID string) (*TutorConsentView, error) {
	v := &TutorConsentView{Version: TutorAttachmentConsentVersion, Available: s.consent != nil}
	if s.consent == nil {
		return v, nil
	}
	c, err := s.consent.Get(ctx, requesterID)
	if err != nil {
		return nil, ErrInternalDatabase
	}
	if c != nil {
		v.AcceptedVersion = c.Version
		v.RevokedAt = c.RevokedAt
		granted := c.GrantedAt
		v.GrantedAt = &granted
		v.Granted = c.ActiveFor(TutorAttachmentConsentVersion)
	}
	return v, nil
}

// GrantConsent registra la aceptación del aviso. version debe ser la del
// aviso que el cliente mostró: si cambió, hay que volver a mostrarlo.
func (s *NoteTutorService) GrantConsent(ctx context.Context, requesterID, version string) (*TutorConsentView, error) {
	if s.consent == nil {
		return nil, errAttachmentsUnavailable()
	}
	if strings.TrimSpace(version) != TutorAttachmentConsentVersion {
		return nil, &TutorError{Status: 409, Code: utils.ErrConsentVersionOutdated, Message: "El aviso de privacidad cambió; vuelve a leerlo antes de aceptar",
			Details: map[string]any{"consent_version": TutorAttachmentConsentVersion}}
	}
	if _, err := s.consent.Grant(ctx, requesterID, TutorAttachmentConsentVersion); err != nil {
		if errors.Is(err, repository.ErrTutorConversationGone) {
			return nil, &TutorError{Status: 409, Code: utils.ErrConflict, Message: "La cuenta se está eliminando"}
		}
		return nil, ErrInternalDatabase
	}
	return s.ConsentStatus(ctx, requesterID)
}

// RevokeConsent: desde ahora no se envía ningún adjunto a Gemini.
func (s *NoteTutorService) RevokeConsent(ctx context.Context, requesterID string) (*TutorConsentView, error) {
	if s.consent == nil {
		return nil, errAttachmentsUnavailable()
	}
	if err := s.consent.Revoke(ctx, requesterID); err != nil {
		return nil, ErrInternalDatabase
	}
	return s.ConsentStatus(ctx, requesterID)
}

// storedAttachmentRecords: lo que se guarda en la respuesta del historial.
// Los adjuntos que la pregunta no necesitaba quedan como «not_needed» para
// conservar el recuento al reabrir la conversación.
func storedAttachmentRecords(cands []*tutorAttachmentCandidate, uses []TutorAttachmentUse) []model.TutorAttachmentRecord {
	if len(cands) == 0 {
		return nil
	}
	byID := map[string]TutorAttachmentUse{}
	for _, u := range uses {
		byID[u.ID] = u
	}
	out := make([]model.TutorAttachmentRecord, 0, len(cands))
	for _, c := range cands {
		if u, ok := byID[c.att.ID]; ok {
			out = append(out, u)
			continue
		}
		out = append(out, c.use(AttachmentStatusNotNeeded, ""))
	}
	return out
}

// TutorAttachmentStatus: lo que el Tutor IA necesita al abrirse para decidir
// si pide el consentimiento (adjuntos del apunte y estado del usuario). Sin
// Drive ni IA: solo la base.
type TutorAttachmentStatus struct {
	Available        int    `json:"available"`
	FeatureAvailable bool   `json:"feature_available"`
	ConsentGranted   bool   `json:"consent_granted"`
	ConsentVersion   string `json:"consent_version"`
}

func (s *NoteTutorService) AttachmentStatus(ctx context.Context, requesterID, noteID string) (*TutorAttachmentStatus, error) {
	if err := s.notes.CheckReadable(ctx, requesterID, noteID); err != nil {
		return nil, err
	}
	atts, err := s.notes.ListAttachments(ctx, noteID)
	if err != nil {
		return nil, ErrInternalDatabase
	}
	out := &TutorAttachmentStatus{Available: len(atts), FeatureAvailable: s.consent != nil, ConsentVersion: TutorAttachmentConsentVersion}
	if s.consent != nil {
		c, err := s.consent.Get(ctx, requesterID)
		if err != nil {
			return nil, ErrInternalDatabase
		}
		out.ConsentGranted = c.ActiveFor(TutorAttachmentConsentVersion)
	}
	return out, nil
}
