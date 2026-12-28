package model

import "time"

// StudyTimer es un temporizador de estudio predefinido o personalizado.
type StudyTimer struct {
	ID           string    `json:"id"`
	Name         string    `json:"name"`
	FocusMinutes int       `json:"focus_minutes"`
	BreakMinutes int       `json:"break_minutes"`
	CreatedAt    time.Time `json:"created_at"`
	UpdatedAt    time.Time `json:"updated_at"`
}

const (
	StudyCardTypeStandard = "standard"
	StudyCardTypeDiagram  = "diagram"
)

// DiagramHotspot es una zona interactiva de una tarjeta tipo diagrama.
// X/Y (anclaje sobre la imagen) y DX/DY (desplazamiento del bloque de texto
// respecto al anclaje) están normalizados de 0 a 1 sobre la imagen mostrada.
// Text admite Markdown/LaTeX y es la respuesta que se revela al tocar.
type DiagramHotspot struct {
	ID   string  `json:"id"`
	X    float64 `json:"x"`
	Y    float64 `json:"y"`
	DX   float64 `json:"dx"`
	DY   float64 `json:"dy"`
	Text string  `json:"text"`
}

// StudyCardInput es la representación de una tarjeta dentro de la edición
// completa de un set. ID nil crea una tarjeta nueva; si viene informado se
// actualiza conservando su estado SRS. CardType vacío equivale a "standard".
type StudyCardInput struct {
	ID               *string          `json:"id"`
	FrontContent     string           `json:"front_content"`
	BackContent      string           `json:"back_content"`
	FrontImageFileID *string          `json:"front_image_file_id"`
	FrontImageURL    *string          `json:"front_image_url"`
	BackImageFileID  *string          `json:"back_image_file_id"`
	BackImageURL     *string          `json:"back_image_url"`
	CardType         string           `json:"card_type"`
	Hotspots         []DiagramHotspot `json:"hotspots"`
}

// StudyCard es una flashcard con su estado de repetición espaciada.
type StudyCard struct {
	ID               string           `json:"id"`
	SetID            string           `json:"set_id"`
	FrontContent     string           `json:"front_content"`
	BackContent      string           `json:"back_content"`
	FrontImageFileID *string          `json:"front_image_file_id"`
	FrontImageURL    *string          `json:"front_image_url"`
	BackImageFileID  *string          `json:"back_image_file_id"`
	BackImageURL     *string          `json:"back_image_url"`
	CardType         string           `json:"card_type"`
	Hotspots         []DiagramHotspot `json:"hotspots"`
	Position         int              `json:"position"`
	State            string           `json:"state"`
	DueAt            time.Time        `json:"due_at"`
	IntervalDays     float64          `json:"interval_days"`
	EaseFactor       float64          `json:"ease_factor"`
	Repetitions      int              `json:"repetitions"`
	Lapses           int              `json:"lapses"`
	LastReviewedAt   *time.Time       `json:"last_reviewed_at"`
	CreatedAt        time.Time        `json:"created_at"`
	UpdatedAt        time.Time        `json:"updated_at"`
}

// StudySet es un set privado de flashcards. Cards solo se incluye en el
// detalle; en los listados se envían los contadores.
type StudySet struct {
	ID            string      `json:"id"`
	Name          string      `json:"name"`
	SubjectID     *string     `json:"subject_id"`
	LastStudiedAt *time.Time  `json:"last_studied_at"`
	CreatedAt     time.Time   `json:"created_at"`
	UpdatedAt     time.Time   `json:"updated_at"`
	CardCount     int         `json:"card_count"`
	DueCount      int         `json:"due_count"`
	Cards         []StudyCard `json:"cards,omitempty"`
}

// StudySession registra una sesión de foco terminada o abandonada.
type StudySession struct {
	ID                    string     `json:"id"`
	SubjectID             *string    `json:"subject_id"`
	TimerName             string     `json:"timer_name"`
	FocusMinutes          int        `json:"focus_minutes"`
	BreakMinutes          int        `json:"break_minutes"`
	StartedAt             time.Time  `json:"started_at"`
	EndedAt               *time.Time `json:"ended_at"`
	CompletedFocusSeconds int        `json:"completed_focus_seconds"`
	CompletedBreaks       int        `json:"completed_breaks"`
	Status                string     `json:"status"`
	CreatedAt             time.Time  `json:"created_at"`
}

// PublicFlashcardCard es una tarjeta congelada dentro de un enlace público de
// flashcards. Las imágenes se embeben como data URLs para que el visor web no
// dependa de Google Drive ni de la sesión del autor.
type PublicFlashcardCard struct {
	FrontContent      string           `json:"front_content"`
	BackContent       string           `json:"back_content"`
	FrontImageDataURL string           `json:"front_image_data_url,omitempty"`
	BackImageDataURL  string           `json:"back_image_data_url,omitempty"`
	CardType          string           `json:"card_type,omitempty"`
	Hotspots          []DiagramHotspot `json:"hotspots,omitempty"`
}

// PublicFlashcardSnapshot es la copia inmutable que sirve un enlace público de
// un set de flashcards. Los cambios posteriores del set no afectan a enlaces
// ya creados.
type PublicFlashcardSnapshot struct {
	Token     string                `json:"-"`
	SetID     string                `json:"-"`
	AuthorID  string                `json:"-"`
	Title     string                `json:"title"`
	Cards     []PublicFlashcardCard `json:"cards"`
	CreatedAt time.Time             `json:"created_at"`
}

// StudyPublicShareLink es la respuesta de crear un enlace público de
// flashcards.
type StudyPublicShareLink struct {
	Token     string    `json:"token"`
	URL       string    `json:"url,omitempty"`
	CreatedAt time.Time `json:"created_at"`
}
