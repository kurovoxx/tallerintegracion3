package service

import (
	"context"
	"crypto/rand"
	"crypto/rsa"
	"sync"

	"github.com/kurovoxx/tallerintegracion3/back/social/internal/githubapp"
)

var (
	fakeKeyOnce sync.Once
	fakeKey     *rsa.PrivateKey
)

// fakeGitHubKey genera una sola vez una clave RSA desechable: la fake no
// firma nada contra GitHub, pero Config.Ready exige una clave.
func fakeGitHubKey() *rsa.PrivateKey {
	fakeKeyOnce.Do(func() {
		k, err := rsa.GenerateKey(rand.Reader, 2048)
		if err != nil {
			panic(err)
		}
		fakeKey = k
	})
	return fakeKey
}

// FakeGitHubAPI simula GitHub para los tests del servicio y del handler.
type FakeGitHubAPI struct {
	Cfg         githubapp.Config
	Repos       map[int64][]githubapp.Repo // por installation_id
	AllowedCode string                     // code OAuth que pasa la verificación
	UserInstall map[int64]bool             // instalaciones visibles para ese usuario
	Created     []githubapp.Issue
	Forgotten   []int64
	FailWith    error
}

func NewFakeGitHubAPI() *FakeGitHubAPI {
	return &FakeGitHubAPI{
		Cfg: githubapp.Config{
			AppID: 1, Slug: "apuntes-app", ClientID: "c", ClientSecret: "s",
			WebhookSecret: "whsec", PrivateKey: fakeGitHubKey(),
		},
		Repos:       map[int64][]githubapp.Repo{},
		AllowedCode: "code-ok",
		UserInstall: map[int64]bool{},
	}
}

func (f *FakeGitHubAPI) Config() githubapp.Config { return f.Cfg }

func (f *FakeGitHubAPI) InstallationRepos(_ context.Context, id int64) ([]githubapp.Repo, error) {
	if f.FailWith != nil {
		return nil, f.FailWith
	}
	return f.Repos[id], nil
}

func (f *FakeGitHubAPI) Commits(_ context.Context, _ int64, fullName string, _ int) ([]githubapp.Commit, error) {
	if f.FailWith != nil {
		return nil, f.FailWith
	}
	return []githubapp.Commit{{SHA: "abc", Message: "commit en " + fullName, Author: "ana"}}, nil
}

func (f *FakeGitHubAPI) Issues(_ context.Context, _ int64, _ string, state string, _ int) ([]githubapp.Issue, error) {
	return []githubapp.Issue{{Number: 1, Title: "Bug", State: state}}, nil
}

func (f *FakeGitHubAPI) PullRequests(_ context.Context, _ int64, _ string, state string, _ int) ([]githubapp.PullRequest, error) {
	return []githubapp.PullRequest{{Number: 2, Title: "Feature", State: state}}, nil
}

func (f *FakeGitHubAPI) CreateIssue(_ context.Context, _ int64, _ string, title, _ string) (githubapp.Issue, error) {
	if f.FailWith != nil {
		return githubapp.Issue{}, f.FailWith
	}
	issue := githubapp.Issue{Number: 10 + len(f.Created), Title: title, State: "open"}
	f.Created = append(f.Created, issue)
	return issue, nil
}

func (f *FakeGitHubAPI) UserCanAccessInstallation(_ context.Context, code string, id int64) (bool, error) {
	return code == f.AllowedCode && f.UserInstall[id], nil
}

func (f *FakeGitHubAPI) ForgetInstallation(id int64) { f.Forgotten = append(f.Forgotten, id) }
