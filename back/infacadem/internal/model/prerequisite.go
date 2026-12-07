package model

import "time"

// Prerequisite representa academic.subject_prerequisites: la materia
// SubjectID requiere tener aprobada la materia RequiredSubjectID.
// Los campos Required* se completan con un JOIN para que el cliente no
// necesite pedir cada materia por separado.
type Prerequisite struct {
	ID                   string    `json:"id" db:"id"`
	SubjectID            string    `json:"subject_id" db:"subject_id"`
	RequiredSubjectID    string    `json:"required_subject_id" db:"required_subject_id"`
	RequiredSubjectName  string    `json:"required_subject_name" db:"-"`
	RequiredSubjectCode  *string   `json:"required_subject_code" db:"-"`
	RequiredSubjectState string    `json:"required_subject_status" db:"-"`
	CreatedAt            time.Time `json:"created_at" db:"created_at"`
}
