package model

import "time"

// Estados de academic.evaluation_reminder_deliveries (5_4_4).
const (
	ReminderPending    = "pending"
	ReminderProcessing = "processing"
	ReminderSent       = "sent"
	ReminderFailed     = "failed"
	ReminderSkipped    = "skipped"
)

// Corridas diarias (slot): el resumen principal desde las 09:00 y, como
// máximo, uno adicional desde las 20:00 (hora de Chile).
const (
	ReminderSlotMain  = "main"
	ReminderSlotExtra = "extra"
)

// Tipo de cada evaluación dentro de un resumen, relativo al día de envío.
const (
	ReminderKindToday    = "today"
	ReminderKindTomorrow = "tomorrow"
	ReminderKindDayAfter = "day_after" // pasado mañana (migración 009)
)

// Motivos (columna reason) de los estados finales distintos de sent.
const (
	ReminderReasonDisabled      = "disabled"
	ReminderReasonUnverified    = "email_unverified"
	ReminderReasonNoEmail       = "no_email"
	ReminderReasonUserNotFound  = "user_not_found"
	ReminderReasonNoEvaluations = "no_evaluations"
	ReminderReasonWindowClosed  = "window_closed" // fuera de [09:00, 22:00) o de otro día
	ReminderReasonMaxAttempts   = "max_attempts"
	ReminderReasonRejected      = "smtp_rejected"
	ReminderReasonRetry         = "retry"
)

// ReminderDelivery es un resumen tomado por el worker (status processing).
// Attempts es el número con que se tomó: el fencing token para cerrarlo.
type ReminderDelivery struct {
	ID       string
	UserID   string
	SendDate string // yyyy-MM-dd, día (hora de Chile) en que debe enviarse
	Slot     string // main | extra
	Attempts int
}

// ReminderItem es una evaluación todavía vigente dentro de un resumen.
type ReminderItem struct {
	GradeID       string
	Name          string
	SubjectName   string
	ParentName    *string // evaluación compuesta a la que pertenece (subnota)
	IsFinalExam   bool
	Weight        float64 // 0..1 dentro de su nivel
	ScheduledDate string  // yyyy-MM-dd
	Kind          string  // today | tomorrow
}

// ReminderOutcome cierra una delivery tomada. NextAttemptAt solo aplica al
// volver a pending (reintento). NotifiedGradeIDs, solo con sent: las
// evaluaciones que iban en el correo; el resto de sus ítems se libera.
type ReminderOutcome struct {
	Status           string
	Reason           string
	Err              string
	NextAttemptAt    *time.Time
	NotifiedGradeIDs []string
}

// ReminderPlan resume una corrida de planificación.
type ReminderPlan struct {
	Created bool  // false = la corrida ya se había ejecutado antes
	Planned int64 // evaluaciones incluidas en entregas nuevas
}
