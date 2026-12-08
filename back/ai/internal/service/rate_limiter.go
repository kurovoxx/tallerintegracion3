package service

import "time"

// RateLimiter gestiona el límite de conversiones por usuario.
// Usa el rateTracker compartido definido en gemini_ai_service.go.
type RateLimiter struct {
	tracker *rateTracker
	limit   int
	// lastCharge: último instante registrado por AllowN. Cada cobro usa un
	// instante único y creciente (el reloj de Windows tiene poca resolución):
	// así RefundN devuelve exactamente las unidades de SU petición.
	lastCharge time.Time
}

func NewRateLimiter(limit int) *RateLimiter {
	return &RateLimiter{
		tracker: newRateTracker(),
		limit:   limit,
	}
}

// Allow verifica si el usuario puede hacer una conversión.
func (rl *RateLimiter) Allow(userID string) bool {
	return rl.tracker.Allow(userID, rl.limit)
}

// Remaining devuelve cuántas conversiones le quedan al usuario en la hora actual.
func (rl *RateLimiter) Remaining(userID string) int {
	return rl.tracker.Remaining(userID, rl.limit)
}

// RetryAfter devuelve cuánto falta para que el usuario recupere un cupo
// (0 si ya tiene cupo disponible).
func (rl *RateLimiter) RetryAfter(userID string) time.Duration {
	rl.tracker.mu.Lock()
	defer rl.tracker.mu.Unlock()
	cutoff := time.Now().Add(-1 * time.Hour)
	var valid []time.Time
	for _, t := range rl.tracker.store[userID] {
		if t.After(cutoff) {
			valid = append(valid, t)
		}
	}
	if len(valid) < rl.limit || len(valid) == 0 {
		return 0
	}
	oldest := valid[0]
	for _, t := range valid[1:] {
		if t.Before(oldest) {
			oldest = t
		}
	}
	return time.Until(oldest.Add(time.Hour))
}

// Limit devuelve el límite máximo de conversiones por hora.
func (rl *RateLimiter) Limit() int {
	return rl.limit
}

// QuotaStatus: estado de la cuota de un usuario, sin consumir cupo.
type QuotaStatus struct {
	Limit     int
	Remaining int
	// RetryAfter: cuánto falta para poder volver a preguntar (0 si hay cupo).
	RetryAfter time.Duration
	// NextSlot: cuánto falta para que se libere el próximo cupo usado (0 si
	// no hay ninguno usado en la última hora).
	NextSlot time.Duration
}

// Status devuelve la cuota del usuario en la ventana deslizante de 1 hora.
// Solo lectura: no registra ninguna petición.
func (rl *RateLimiter) Status(userID string) QuotaStatus {
	rl.tracker.mu.Lock()
	defer rl.tracker.mu.Unlock()
	now := time.Now()
	cutoff := now.Add(-1 * time.Hour)
	var oldest time.Time
	used := 0
	for _, t := range rl.tracker.store[userID] {
		if t.After(cutoff) {
			used++
			if oldest.IsZero() || t.Before(oldest) {
				oldest = t
			}
		}
	}
	st := QuotaStatus{Limit: rl.limit, Remaining: rl.limit - used}
	if st.Remaining < 0 {
		st.Remaining = 0
	}
	if used > 0 {
		st.NextSlot = oldest.Add(time.Hour).Sub(now)
		if st.NextSlot < 0 {
			st.NextSlot = 0
		}
	}
	if st.Remaining == 0 {
		st.RetryAfter = st.NextSlot
	}
	return st
}

// AllowN registra n unidades a la vez si caben en la ventana de 1 hora
// (todo o nada). Devuelve el instante registrado para poder devolverlas con
// RefundN si la petición no llega a producir una respuesta.
func (rl *RateLimiter) AllowN(userID string, n int) (time.Time, bool) {
	if n < 1 {
		n = 1
	}
	rl.tracker.mu.Lock()
	defer rl.tracker.mu.Unlock()
	now := time.Now()
	if !now.After(rl.lastCharge) {
		now = rl.lastCharge.Add(time.Nanosecond)
	}
	cutoff := now.Add(-1 * time.Hour)
	var valid []time.Time
	for _, t := range rl.tracker.store[userID] {
		if t.After(cutoff) {
			valid = append(valid, t)
		}
	}
	if len(valid)+n > rl.limit {
		rl.tracker.store[userID] = valid
		return time.Time{}, false
	}
	for i := 0; i < n; i++ {
		valid = append(valid, now)
	}
	rl.tracker.store[userID] = valid
	rl.lastCharge = now
	return now, true
}

// RefundN devuelve n unidades registradas en el instante at (las de una
// petición que falló antes de dar respuesta). Nunca devuelve unidades de
// otras peticiones.
func (rl *RateLimiter) RefundN(userID string, at time.Time, n int) {
	rl.tracker.mu.Lock()
	defer rl.tracker.mu.Unlock()
	kept := rl.tracker.store[userID][:0]
	for _, t := range rl.tracker.store[userID] {
		if n > 0 && t.Equal(at) {
			n--
			continue
		}
		kept = append(kept, t)
	}
	rl.tracker.store[userID] = kept
}
