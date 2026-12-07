package service

import (
	"context"
	"errors"
	"testing"

	"github.com/google/uuid"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/model"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/repository"
	"github.com/kurovoxx/tallerintegracion3/back/infacadem/internal/utils"
)

// fakePrereqs implementa PrerequisiteStore con semántica de propiedad.
type fakePrereqs struct {
	subjects map[string][2]string // subjectID -> {userID, curriculumID}
	items    []model.Prerequisite
}

func newFakePrereqs() *fakePrereqs {
	return &fakePrereqs{subjects: map[string][2]string{}}
}

func (f *fakePrereqs) addSubject(user, curriculum string) string {
	id := uuid.NewString()
	f.subjects[id] = [2]string{user, curriculum}
	return id
}

func (f *fakePrereqs) SubjectCurriculum(_ context.Context, subjectID, userID string) (string, bool, error) {
	s, ok := f.subjects[subjectID]
	if !ok || s[0] != userID {
		return "", false, nil
	}
	return s[1], true, nil
}

func (f *fakePrereqs) Create(_ context.Context, subjectID, requiredID string) (*model.Prerequisite, error) {
	for _, p := range f.items {
		if p.SubjectID == subjectID && p.RequiredSubjectID == requiredID {
			return nil, repository.ErrPrerequisiteExists
		}
	}
	p := model.Prerequisite{ID: uuid.NewString(), SubjectID: subjectID, RequiredSubjectID: requiredID}
	f.items = append(f.items, p)
	return &p, nil
}

func (f *fakePrereqs) ListBySubject(_ context.Context, subjectID, userID string) ([]model.Prerequisite, bool, error) {
	if _, ok, _ := f.SubjectCurriculum(context.Background(), subjectID, userID); !ok {
		return nil, false, nil
	}
	var out []model.Prerequisite
	for _, p := range f.items {
		if p.SubjectID == subjectID {
			out = append(out, p)
		}
	}
	return out, true, nil
}

func (f *fakePrereqs) ListByCurriculum(_ context.Context, curriculumID, userID string) ([]model.Prerequisite, bool, error) {
	owned := false
	for _, s := range f.subjects {
		if s[0] == userID && s[1] == curriculumID {
			owned = true
		}
	}
	if !owned {
		return nil, false, nil
	}
	var out []model.Prerequisite
	for _, p := range f.items {
		if f.subjects[p.SubjectID][1] == curriculumID {
			out = append(out, p)
		}
	}
	return out, true, nil
}

func (f *fakePrereqs) Delete(_ context.Context, id, userID string) (bool, error) {
	for i, p := range f.items {
		if p.ID == id && f.subjects[p.SubjectID][0] == userID {
			f.items = append(f.items[:i], f.items[i+1:]...)
			return true, nil
		}
	}
	return false, nil
}

func wantCode(t *testing.T, err error, code string) {
	t.Helper()
	var se *ServiceError
	if !errors.As(err, &se) || se.Code != code {
		t.Fatalf("esperaba %s, obtuve %v", code, err)
	}
}

func TestPrerequisiteCreate(t *testing.T) {
	ctx := context.Background()
	const user, other = "user-1", "user-2"
	cur1, cur2 := uuid.NewString(), uuid.NewString()

	f := newFakePrereqs()
	svc := NewPrerequisiteService(f)
	a := f.addSubject(user, cur1)
	b := f.addSubject(user, cur1)
	c := f.addSubject(user, cur1)
	otherCur := f.addSubject(user, cur2)
	foreign := f.addSubject(other, uuid.NewString())

	if _, err := svc.Create(ctx, user, b, a); err != nil {
		t.Fatalf("B requiere A debería funcionar: %v", err)
	}
	if _, err := svc.Create(ctx, user, c, b); err != nil {
		t.Fatalf("C requiere B debería funcionar: %v", err)
	}

	t.Run("ramo consigo mismo", func(t *testing.T) {
		_, err := svc.Create(ctx, user, a, a)
		wantCode(t, err, utils.ErrInvalidPrerequisite)
	})
	t.Run("ciclo directo", func(t *testing.T) {
		_, err := svc.Create(ctx, user, a, b)
		wantCode(t, err, utils.ErrInvalidPrerequisite)
	})
	t.Run("ciclo indirecto", func(t *testing.T) {
		_, err := svc.Create(ctx, user, a, c)
		wantCode(t, err, utils.ErrInvalidPrerequisite)
	})
	t.Run("duplicado", func(t *testing.T) {
		_, err := svc.Create(ctx, user, b, a)
		wantCode(t, err, utils.ErrConflict)
	})
	t.Run("requerido de otra malla", func(t *testing.T) {
		_, err := svc.Create(ctx, user, a, otherCur)
		wantCode(t, err, utils.ErrInvalidPrerequisite)
	})
	t.Run("requerido ajeno", func(t *testing.T) {
		_, err := svc.Create(ctx, user, a, foreign)
		wantCode(t, err, utils.ErrInvalidPrerequisite)
	})
	t.Run("materia ajena es 404", func(t *testing.T) {
		_, err := svc.Create(ctx, user, foreign, a)
		wantCode(t, err, utils.ErrNotFound)
	})
	t.Run("uuid inválido", func(t *testing.T) {
		_, err := svc.Create(ctx, user, "nope", a)
		wantCode(t, err, utils.ErrInvalidUUID)
		_, err = svc.Create(ctx, user, a, "nope")
		wantCode(t, err, utils.ErrInvalidUUID)
	})
	t.Run("sin usuario", func(t *testing.T) {
		if _, err := svc.Create(ctx, "", a, b); err == nil {
			t.Fatal("esperaba error sin usuario")
		}
	})
	t.Run("diamante no es ciclo", func(t *testing.T) {
		d := f.addSubject(user, cur1)
		if _, err := svc.Create(ctx, user, d, b); err != nil {
			t.Fatalf("D requiere B: %v", err)
		}
		if _, err := svc.Create(ctx, user, d, c); err != nil {
			t.Fatalf("D requiere C (diamante) debería funcionar: %v", err)
		}
	})
}

func TestPrerequisiteListAndDelete(t *testing.T) {
	ctx := context.Background()
	f := newFakePrereqs()
	svc := NewPrerequisiteService(f)
	cur := uuid.NewString()
	a := f.addSubject("u", cur)
	b := f.addSubject("u", cur)
	p, err := svc.Create(ctx, "u", b, a)
	if err != nil {
		t.Fatal(err)
	}

	got, err := svc.ListBySubject(ctx, "u", b)
	if err != nil || len(got) != 1 {
		t.Fatalf("list by subject: %v %v", got, err)
	}
	empty, err := svc.ListBySubject(ctx, "u", a)
	if err != nil || empty == nil || len(empty) != 0 {
		t.Fatalf("sin requisitos debe ser lista vacía no nula: %v %v", empty, err)
	}
	if _, err := svc.ListBySubject(ctx, "intruso", b); err == nil {
		t.Fatal("materia ajena debe fallar")
	}
	all, err := svc.ListByCurriculum(ctx, "u", cur)
	if err != nil || len(all) != 1 {
		t.Fatalf("list by curriculum: %v %v", all, err)
	}
	if _, err := svc.ListByCurriculum(ctx, "intruso", cur); err == nil {
		t.Fatal("malla ajena debe fallar")
	}

	wantCode(t, svc.Delete(ctx, "intruso", p.ID), utils.ErrNotFound)
	if err := svc.Delete(ctx, "u", p.ID); err != nil {
		t.Fatal(err)
	}
	wantCode(t, svc.Delete(ctx, "u", p.ID), utils.ErrNotFound)
}
