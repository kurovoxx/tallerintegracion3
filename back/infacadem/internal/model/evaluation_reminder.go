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

// Motivos (columna reason) de los estados finales distintos de sent.
const (
	ReminderReasonDisabled      = "disabled"
	ReminderReasonUnverified    = "email_unverified"
	ReminderReasonNoEmail       = "no_email"
	ReminderReasonUserNotFound  = "user_not_found"
	ReminderReasonNoEvaluations = "no_evaluations"
	ReminderReasonExpired       = "expired"
	ReminderReasonMaxAttempts   = "max_attempts"
	ReminderReasonRejected      = "smtp_rejected"
	ReminderReasonRetry         = "retry"
)

// ReminderDelivery es un resumen tomado por el worker (status processing).
// Attempts es el número con que se tomó: el fencing token para cerrarlo.
type ReminderDelivery struct {
	ID             string
	UserID         string
	EvaluationDate string // yyyy-MM-dd
	Attempts       int
}

// ReminderItem es una evaluación todavía vigente dentro de un resumen.
type ReminderItem struct {
	GradeID     string
	Name        string
	SubjectName string
	ParentName  *string // evaluación compuesta a la que pertenece (subnota)
	IsFinalExam bool
	Weight      float64 // 0..1 dentro de su nivel
}

// ReminderOutcome cierra una delivery tomada. NextAttemptAt solo aplica al
// volver a pending (reintento).
type ReminderOutcome struct {
	Status        string
	Reason        string
	Err           string
	NextAttemptAt *time.Time
}
