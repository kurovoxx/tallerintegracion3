package model

// NotificationSettings son las preferencias de notificación académicas de un
// usuario (5_4_4). Sin fila en academic.notification_settings rigen los
// valores por defecto (DefaultNotificationSettings).
type NotificationSettings struct {
	EvaluationEmailReminders bool `json:"evaluation_email_reminders"`
}

// DefaultNotificationSettings: los recordatorios por correo parten activados.
func DefaultNotificationSettings() NotificationSettings {
	return NotificationSettings{EvaluationEmailReminders: true}
}
