package service

import "time"

// RateLimiter gestiona el límite de conversiones por usuario.
// Usa el rateTracker compartido definido en gemini_ai_service.go.
type RateLimiter struct {
	tracker *rateTracker
	limit   int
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
