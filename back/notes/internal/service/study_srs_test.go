package service

import (
	"testing"
	"time"

	"github.com/kurovoxx/tallerintegracion3/back/notes/internal/model"
)

func TestNextReviewNewCard(t *testing.T) {
	now := time.Date(2026, 12, 18, 12, 0, 0, 0, time.UTC)
	base := model.StudyCard{State: "new", EaseFactor: 2.5, DueAt: now}

	got, err := NextReview(base, "good", now)
	if err != nil {
		t.Fatal(err)
	}
	if got.State != "review" || got.IntervalDays != 1 || got.Repetitions != 1 {
		t.Fatalf("good new = %+v", got)
	}
	if !got.DueAt.Equal(now.Add(24 * time.Hour)) {
		t.Fatalf("due = %v", got.DueAt)
	}

	got, err = NextReview(base, "easy", now)
	if err != nil {
		t.Fatal(err)
	}
	if got.State != "review" || got.IntervalDays != 4 || got.Repetitions != 1 {
		t.Fatalf("easy new = %+v", got)
	}

	got, err = NextReview(base, "again", now)
	if err != nil {
		t.Fatal(err)
	}
	if got.State != "learning" || got.IntervalDays != 0 || !got.DueAt.Equal(now.Add(time.Minute)) {
		t.Fatalf("again new = %+v", got)
	}

	got, err = NextReview(base, "hard", now)
	if err != nil {
		t.Fatal(err)
	}
	if got.State != "learning" || got.IntervalDays != 0 || !got.DueAt.Equal(now.Add(6*time.Minute)) {
		t.Fatalf("hard new = %+v", got)
	}
}

func TestNextReviewReviewCard(t *testing.T) {
	now := time.Date(2026, 12, 18, 12, 0, 0, 0, time.UTC)
	base := model.StudyCard{
		State: "review", EaseFactor: 2.5, IntervalDays: 10,
		Repetitions: 3, Lapses: 1, DueAt: now,
	}

	got, err := NextReview(base, "good", now)
	if err != nil {
		t.Fatal(err)
	}
	if got.IntervalDays != 25 || got.Repetitions != 4 || got.EaseFactor != 2.5 {
		t.Fatalf("good review = %+v", got)
	}

	got, err = NextReview(base, "easy", now)
	if err != nil {
		t.Fatal(err)
	}
	if got.IntervalDays != 32.5 || got.EaseFactor != 2.65 || got.State != "review" {
		t.Fatalf("easy review = %+v", got)
	}

	got, err = NextReview(base, "hard", now)
	if err != nil {
		t.Fatal(err)
	}
	if got.IntervalDays != 12 || got.EaseFactor != 2.35 || got.State != "review" {
		t.Fatalf("hard review = %+v", got)
	}

	got, err = NextReview(base, "again", now)
	if err != nil {
		t.Fatal(err)
	}
	if got.State != "relearning" || got.Lapses != 2 || got.EaseFactor != 2.3 || got.Repetitions != 0 {
		t.Fatalf("again review = %+v", got)
	}
}

func TestNextReviewInvalidRating(t *testing.T) {
	now := time.Now().UTC()
	if _, err := NextReview(model.StudyCard{State: "new"}, "impossible", now); err == nil {
		t.Fatal("expected error for invalid rating")
	}
}
