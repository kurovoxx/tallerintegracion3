package service

import (
	"fmt"
	"time"
)

// isoDate es el formato de fecha civil (sin hora ni zona) que usa academic
// (`date` de Postgres) y el worker de recordatorios.
const isoDate = "2006-01-02"

// civilDateIn devuelve la fecha de calendario (yyyy-MM-dd) de t en loc.
//
// Nunca se construye la medianoche local con time.Date(..., 0, 0, 0, 0, loc):
// en America/Santiago el reloj salta de 00:00 a 01:00 al iniciar el horario
// de verano (primer domingo de septiembre) y Go normaliza esa medianoche
// inexistente al día anterior (23:00), corriendo la fecha un día.
func civilDateIn(t time.Time, loc *time.Location) string {
	return t.In(loc).Format(isoDate)
}

// addCivilDays suma n días a una fecha civil. Opera en UTC, donde no hay
// cambios de horario, así que cada día dura exactamente 24 h y los cambios
// de mes y de año los resuelve el calendario.
func addCivilDays(date string, n int) (string, error) {
	d, err := time.Parse(isoDate, date)
	if err != nil {
		return "", fmt.Errorf("fecha civil inválida %q: %w", date, err)
	}
	return d.AddDate(0, 0, n).Format(isoDate), nil
}
