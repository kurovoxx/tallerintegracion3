package model

import "time"

// GitHubInstallState es el state anti-CSRF de un solo uso del flujo de
// instalación de la GitHub App: liga el redirect de GitHub al grupo y al
// admin que lo inició.
type GitHubInstallState struct {
	State     string
	GroupID   string
	UserID    string
	ExpiresAt time.Time
}

// GitHubLink es la conexión de un grupo con una instalación de la GitHub App
// y, una vez elegido, con un repositorio. RepoID 0 = repositorio sin elegir.
type GitHubLink struct {
	GroupID        string    `json:"group_id"`
	InstallationID int64     `json:"installation_id"`
	RepoID         int64     `json:"repo_id,omitempty"`
	RepoFullName   string    `json:"repo_full_name,omitempty"`
	RepoHTMLURL    string    `json:"repo_html_url,omitempty"`
	DefaultBranch  string    `json:"default_branch,omitempty"`
	ConnectedBy    string    `json:"connected_by"`
	UpdatedAt      time.Time `json:"updated_at"`
}

// GitHubEvent es un evento de webhook ya resumido para el feed del grupo.
type GitHubEvent struct {
	ID         string    `json:"id"`
	GroupID    string    `json:"-"`
	DeliveryID string    `json:"-"`
	EventType  string    `json:"event_type"`
	Action     string    `json:"action,omitempty"`
	Title      string    `json:"title"`
	Actor      string    `json:"actor,omitempty"`
	URL        string    `json:"url,omitempty"`
	CreatedAt  time.Time `json:"created_at"`
}
