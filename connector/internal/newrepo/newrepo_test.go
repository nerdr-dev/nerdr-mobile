package newrepo

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// TestMain runs the test binary as a stand-in for gh when asked.
func TestMain(m *testing.M) {
	switch os.Getenv("FAKE_GH") {
	case "ok":
		f, _ := os.OpenFile(os.Getenv("FAKE_GH_ARGS"), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
		_, _ = f.WriteString(strings.Join(os.Args[1:], " ") + "\n")
		_ = f.Close()
		switch os.Args[1] + " " + os.Args[2] {
		case "repo create":
			os.Stdout.WriteString("✓ Created repository you/" + os.Args[3] + " on GitHub\n  https://github.com/you/" + os.Args[3] + "\n")
		case "config get":
			os.Stdout.WriteString("https\n")
		case "api user":
			// What another does in the repository meanwhile.
			if sh := os.Getenv("FAKE_GH_MEANWHILE"); sh != "" {
				if out, err := exec.Command("sh", "-ec", sh).CombinedOutput(); err != nil {
					os.Stderr.WriteString("meanwhile: " + string(out))
					os.Exit(1)
				}
			}
			os.Stdout.WriteString(os.Getenv("FAKE_GH_NOREPLY") + "\n")
		case "pr list":
			os.Stdout.WriteString(os.Getenv("FAKE_GH_OPEN_PR"))
		case "pr create":
			os.Stdout.WriteString("https://github.com/you/shop/pull/1\n")
		}
		os.Exit(0)
	case "unauth":
		os.Stderr.WriteString("To get started with GitHub CLI, please run:  gh auth login\nmore\n")
		os.Exit(4)
	}
	os.Exit(m.Run())
}

// fakeGH has gh stand in for GitHub, and a bare repository on the disk
// for the repository there (Maker.testRemote); it is the file gh's arguments are written
// to, and the bare repository.
func fakeGH(t *testing.T) (args, remote string) {
	t.Helper()
	dir := t.TempDir()
	args, remote = filepath.Join(dir, "args"), filepath.Join(dir, "remote.git")
	if err := exec.Command("git", "init", "--quiet", "--bare", remote).Run(); err != nil {
		t.Fatal(err)
	}
	t.Setenv("FAKE_GH", "ok")
	t.Setenv("FAKE_GH_ARGS", args)
	return args, remote
}

// isolated has git use no config of the user's, and commit as a test.
func isolated(t *testing.T) {
	t.Helper()
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("no git")
	}
	t.Setenv("GIT_CONFIG_GLOBAL", os.DevNull)
	t.Setenv("GIT_CONFIG_NOSYSTEM", "1")
	for _, k := range []string{"GIT_AUTHOR_NAME", "GIT_COMMITTER_NAME"} {
		t.Setenv(k, "Test")
	}
	for _, k := range []string{"GIT_AUTHOR_EMAIL", "GIT_COMMITTER_EMAIL"} {
		t.Setenv(k, "test@example.com")
	}
}

func gitOut(t *testing.T, dir string, args ...string) string {
	t.Helper()
	out, err := exec.Command("git", append([]string{"-C", dir}, args...)...).Output()
	if err != nil {
		t.Fatalf("git %v: %v", args, err)
	}
	return strings.TrimSpace(string(out))
}

func TestMakesARepositoryWithAFirstCommit(t *testing.T) {
	isolated(t)
	root := t.TempDir()
	made, err := Maker{}.Make(context.Background(), Request{Folder: root, Name: "shop", Description: "A shop.\nMore."})
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(root, "shop")
	if made.Path != path || made.Name != "shop" || made.URL != "" || made.GitHubError != "" {
		t.Errorf("made = %+v", made)
	}
	if b := gitOut(t, path, "rev-parse", "--abbrev-ref", "HEAD"); b != "main" {
		t.Errorf("branch %q, want main", b)
	}
	if n := gitOut(t, path, "rev-list", "--count", "HEAD"); n != "1" {
		t.Errorf("%s commits, want 1", n)
	}
	if s := gitOut(t, path, "status", "--porcelain"); s != "" {
		t.Errorf("status: %s", s)
	}
	readme, _ := os.ReadFile(filepath.Join(path, "README.md"))
	if string(readme) != "# shop\n\nA shop.\nMore.\n" {
		t.Errorf("README = %q", readme)
	}
}

func TestRefuses(t *testing.T) {
	isolated(t)
	root := t.TempDir()
	if err := os.Mkdir(filepath.Join(root, "taken"), 0o755); err != nil {
		t.Fatal(err)
	}
	inRepo := t.TempDir()
	if err := os.Mkdir(filepath.Join(inRepo, ".git"), 0o755); err != nil {
		t.Fatal(err)
	}
	for _, r := range []Request{
		{Folder: root, Name: "taken"},
		{Folder: root, Name: "../out"},
		{Folder: root, Name: ".hidden"},
		{Folder: root, Name: "-x"},
		{Folder: root, Name: "a b"},
		{Folder: root, Name: "x.git"},
		{Folder: root, Name: "ok", GitHub: "secret"},
		{Folder: "relative", Name: "ok"},
		{Folder: filepath.Join(root, "nope"), Name: "ok"},
		{Folder: inRepo, Name: "ok"},
	} {
		if _, err := (Maker{}).Make(context.Background(), r); err == nil {
			t.Errorf("%+v was made", r)
		}
	}
	if _, err := os.Stat(filepath.Join(root, "ok")); err == nil {
		t.Error("a refused repository was left behind")
	}
}

func TestAFailedCommitLeavesNothing(t *testing.T) {
	isolated(t)
	root := t.TempDir()
	if _, err := (Maker{Git: "false"}).Make(context.Background(), Request{Folder: root, Name: "shop"}); err == nil {
		t.Fatal("made with a git that fails")
	}
	if _, err := os.Stat(filepath.Join(root, "shop")); err == nil {
		t.Error("the half-made repository was left behind")
	}
	if es, _ := os.ReadDir(root); len(es) != 0 {
		t.Errorf("left behind: %v", es)
	}
}

func TestGitHub(t *testing.T) {
	isolated(t)
	root := t.TempDir()
	args, remote := fakeGH(t)
	made, err := Maker{GH: os.Args[0], testRemote: remote}.Make(context.Background(),
		Request{Folder: root, Name: "shop", GitHub: "private", Description: "A shop.\nMore."})
	if err != nil {
		t.Fatal(err)
	}
	if made.URL != "https://github.com/you/shop" || made.GitHubError != "" {
		t.Errorf("made = %+v", made)
	}
	got, _ := os.ReadFile(args)
	if !strings.HasPrefix(string(got), "repo create shop --private --description A shop.\n") {
		t.Errorf("gh was run as:\n%s", got)
	}
	if n := gitOut(t, remote, "rev-list", "--count", "main"); n != "1" {
		t.Errorf("GitHub's main has %s commits", n)
	}
}

// work is a repository made on the machine only, its main checkout left
// on a branch of its own, and a worktree of the branch start with a
// commit, a changed file, and two new files in a new folder.
func work(t *testing.T) (path, wt string) {
	t.Helper()
	made, err := Maker{}.Make(context.Background(), Request{Folder: t.TempDir(), Name: "shop"})
	if err != nil {
		t.Fatal(err)
	}
	path = made.Path
	gitOut(t, path, "switch", "--quiet", "-c", "elsewhere")
	wt = filepath.Join(t.TempDir(), "start")
	gitOut(t, path, "worktree", "add", "--quiet", "-b", "start", wt, "main")
	write := func(name, s string) {
		t.Helper()
		_ = os.MkdirAll(filepath.Dir(filepath.Join(wt, name)), 0o755)
		if err := os.WriteFile(filepath.Join(wt, name), []byte(s), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write("index.html", "<p>hi</p>\n")
	gitOut(t, wt, "add", ".")
	gitOut(t, wt, "commit", "--quiet", "-m", "First page")
	write("README.md", "# shop\n\nchanged\n")
	write("new/a.txt", "a")
	write("new/b.txt", "b")
	return path, wt
}

// TestPublishLater: the repository is made on GitHub later, with main
// (not the branch the main checkout is on) and the tab's branch pushed and
// a pull request opened; what is not committed is counted, file by file.
func TestPublishLater(t *testing.T) {
	isolated(t)
	path, wt := work(t)
	// A submodule's commit, staged: counted, without looking inside it.
	gitOut(t, wt, "update-index", "--add", "--cacheinfo", "160000,"+gitOut(t, wt, "rev-parse", "HEAD")+",sub")
	args, remote := fakeGH(t)
	m := Maker{GH: os.Args[0], testRemote: remote}
	if _, err := m.Publish(context.Background(), Publish{Path: path, Branch: "start"}); err == nil {
		t.Error("published without saying private or public")
	}
	p, err := m.Publish(context.Background(), Publish{Path: path, GitHub: "public", Branch: "start", PR: true})
	if err != nil {
		t.Fatal(err)
	}
	if !p.Made || p.URL != "https://github.com/you/shop" || p.PR != "https://github.com/you/shop/pull/1" ||
		strings.Join(p.Pushed, " ") != "main start" || p.Uncommitted != 4 || p.UncommittedError != "" {
		t.Errorf("published = %+v", p)
	}
	if n := gitOut(t, remote, "rev-list", "--count", "start"); n != "2" {
		t.Errorf("GitHub's start has %s commits, want 2", n)
	}
	if _, err := exec.Command("git", "-C", remote, "rev-parse", "--verify", "--quiet", "refs/heads/elsewhere").Output(); err == nil {
		t.Error("the main checkout's branch was pushed")
	}
	// As git push -u: nerdr sees the branch pushed.
	if r := gitOut(t, path, "rev-parse", "refs/remotes/origin/start"); r != gitOut(t, path, "rev-parse", "refs/heads/start") {
		t.Errorf("origin/start is %s", r)
	}
	if u := gitOut(t, path, "config", "branch.start.remote"); u != "origin" {
		t.Errorf("start's upstream remote is %q", u)
	}
	if p.LocalError != "" {
		t.Errorf("local error: %s", p.LocalError)
	}
	if u := gitOut(t, path, "remote", "get-url", "origin"); u != "https://github.com/you/shop.git" {
		t.Errorf("origin is %q", u)
	}
	got, _ := os.ReadFile(args)
	if !strings.Contains(string(got), "pr list --repo you/shop --head start --base main") {
		t.Errorf("open pull requests were not looked for into main:\n%s", got)
	}
	if !strings.Contains(string(got), "pr create --repo you/shop --head start --base main --title First page --body \n") {
		t.Errorf("gh was run as:\n%s", got)
	}

	// With an origin on GitHub, it is only pushed to; an open pull
	// request is not opened again.
	_ = os.WriteFile(args, nil, 0o644)
	t.Setenv("FAKE_GH_OPEN_PR", "https://github.com/you/shop/pull/1\n")
	p, err = m.Publish(context.Background(), Publish{Path: path, Branch: "start", PR: true})
	if err != nil || p.Made || !p.PRWasOpen {
		t.Errorf("published again = %+v, %v", p, err)
	}
	if got, _ := os.ReadFile(args); strings.Contains(string(got), "repo create") || strings.Contains(string(got), "pr create") {
		t.Errorf("gh was run as:\n%s", got)
	}
}

// TestPublishRefuses what could run a program, push elsewhere than
// GitHub, or take a branch for an option.
func TestPublishRefuses(t *testing.T) {
	isolated(t)
	path, _ := work(t)
	_, remote := fakeGH(t)
	m := Maker{GH: os.Args[0], testRemote: remote}
	publish := func(branch string) error {
		_, err := m.Publish(context.Background(), Publish{Path: path, GitHub: "private", Branch: branch})
		return err
	}
	gitOut(t, path, "update-ref", "refs/heads/-x", "refs/heads/main")
	if err := publish("-x"); err == nil {
		t.Error("published a branch named as an option")
	}
	if err := publish("nope"); err == nil {
		t.Error("published a branch that is not there")
	}
	gitOut(t, path, "config", "core.sshCommand", "touch /tmp/owned")
	if err := publish("start"); err == nil || !strings.Contains(err.Error(), "core.sshcommand") {
		t.Errorf("published with core.sshCommand set: %v", err)
	}
	gitOut(t, path, "config", "--unset", "core.sshCommand")
	gitOut(t, path, "remote", "add", "origin", "https://gitlab.com/you/shop.git")
	if err := publish("start"); err == nil || !strings.Contains(err.Error(), "github.com") {
		t.Errorf("published to GitLab: %v", err)
	}
	gitOut(t, path, "remote", "set-url", "origin", "https://github.com/you/shop.git")
	gitOut(t, path, "remote", "set-url", "--add", "--push", "origin", "https://example.com/you/shop.git")
	if err := publish("start"); err == nil {
		t.Error("published with a push URL elsewhere")
	}
}

func TestGitHubRepo(t *testing.T) {
	for u, want := range map[string]string{
		"https://github.com/you/shop":                    "you/shop",
		"https://you:ghp_secret@github.com/you/shop.git": "you/shop",
		"git@github.com:you/shop.git":                    "you/shop",
		"ssh://git@github.com/you/shop.git":              "you/shop",
		"https://gitlab.com/you/shop.git":                "",
		"https://github.com.evil.com/you/shop":           "",
		"https://github.com/you":                         "",
		"https://github.com/you/shop/../x":               "",
		"/tmp/shop.git":                                  "",
	} {
		if got, ok := githubRepo(u); got != want || ok != (want != "") {
			t.Errorf("githubRepo(%q) = %q, %v", u, got, ok)
		}
	}
}

// TestGitHubFails: the repository is made on the machine all the same,
// and the answer says why GitHub has none.
func TestGitHubFails(t *testing.T) {
	isolated(t)
	root := t.TempDir()
	t.Setenv("FAKE_GH", "unauth")
	made, err := Maker{GH: os.Args[0]}.Make(context.Background(), Request{Folder: root, Name: "shop", GitHub: "public"})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(made.GitHubError, "gh auth login") || made.URL != "" {
		t.Errorf("made = %+v", made)
	}
	if _, err := os.Stat(filepath.Join(root, "shop", ".git")); err != nil {
		t.Error("no repository on the machine")
	}
	made, _ = Maker{GH: filepath.Join(root, "no-gh")}.Make(context.Background(), Request{Folder: root, Name: "other", GitHub: "public"})
	if !strings.Contains(made.GitHubError, "not on the machine") {
		t.Errorf("without gh: %+v", made)
	}
}

// TestBase: a stacked branch's base is the branch it was stacked on,
// while that is there; else main, whatever the main checkout is on.
func TestBase(t *testing.T) {
	isolated(t)
	path, _ := work(t)
	g := Maker{}.safeGit(path)
	ctx := context.Background()
	if b := g.base(ctx, "start"); b != "main" {
		t.Errorf("base = %q, want main", b)
	}
	gitOut(t, path, "branch", "feature", "main")
	gitOut(t, path, "config", "branch.start.nerdrBase", "feature")
	if b := g.base(ctx, "start"); b != "feature" {
		t.Errorf("stacked base = %q, want feature", b)
	}
	gitOut(t, path, "config", "branch.start.nerdrBase", "-x")
	if b := g.base(ctx, "start"); b != "main" {
		t.Errorf("base with nerdrBase -x = %q, want main", b)
	}
}

// TestPushTargetIsFixed: the push goes to the repository origin names,
// and nowhere a rewrite in git's config would send it.
func TestPushTargetIsFixed(t *testing.T) {
	isolated(t)
	path, _ := work(t)
	_, remote := fakeGH(t)
	gitOut(t, path, "remote", "add", "origin", "https://github.com/you/shop.git")
	global := filepath.Join(t.TempDir(), "gitconfig")
	cfg := "[url \"" + remote + "\"]\n\tinsteadOf = https://github.com/you/shop.git\n"
	if err := os.WriteFile(global, []byte(cfg), 0o644); err != nil {
		t.Fatal(err)
	}
	t.Setenv("GIT_CONFIG_GLOBAL", global)
	_, err := Maker{GH: os.Args[0]}.Publish(context.Background(), Publish{Path: path, Branch: "start"})
	if err == nil || !strings.Contains(err.Error(), "elsewhere") {
		t.Errorf("pushed where a rewrite sent it: %v", err)
	}
	if _, err := exec.Command("git", "-C", remote, "rev-parse", "--verify", "--quiet", "refs/heads/start").Output(); err == nil {
		t.Error("start was pushed")
	}
}

// TestMainCheckout: a branch checked out in the main checkout has its
// changes counted there; and git's common directory is the main
// checkout's own, whatever a commondir file in it says.
func TestMainCheckout(t *testing.T) {
	isolated(t)
	path, _ := work(t)
	_, remote := fakeGH(t)
	if err := os.WriteFile(filepath.Join(path, "new.txt"), []byte("x"), 0o644); err != nil {
		t.Fatal(err)
	}
	p, err := Maker{GH: os.Args[0], testRemote: remote}.Publish(context.Background(),
		Publish{Path: path, GitHub: "private", Branch: "elsewhere"})
	if err != nil || p.Uncommitted != 1 {
		t.Errorf("published = %+v, %v; want 1 uncommitted", p, err)
	}
	if err := os.WriteFile(filepath.Join(path, ".git", "commondir"), []byte(t.TempDir()), 0o644); err != nil {
		t.Fatal(err)
	}
	g := Maker{}.safeGit(path)
	out, err := g.run(context.Background(), "rev-parse", "--git-common-dir")
	if got := strings.TrimSpace(string(out)); err != nil || got != g.common {
		t.Errorf("git's common directory is %q, %v; want %s", got, err, g.common)
	}
}

// TestPushRewrite: a rewrite of pushes alone, in the machine's config,
// does not send the push elsewhere.
func TestPushRewrite(t *testing.T) {
	isolated(t)
	path, _ := work(t)
	_, remote := fakeGH(t)
	gitOut(t, path, "remote", "add", "origin", "https://github.com/you/shop.git")
	global := filepath.Join(t.TempDir(), "gitconfig")
	cfg := "[url \"" + remote + "\"]\n\tpushInsteadOf = https://github.com/you/shop.git\n"
	if err := os.WriteFile(global, []byte(cfg), 0o644); err != nil {
		t.Fatal(err)
	}
	t.Setenv("GIT_CONFIG_GLOBAL", global)
	_, err := Maker{GH: os.Args[0]}.Publish(context.Background(), Publish{Path: path, Branch: "start"})
	if err == nil || !strings.Contains(err.Error(), "elsewhere") {
		t.Errorf("pushed where a push rewrite sent it: %v", err)
	}
}

// TestPushIsAtomic: when GitHub refuses one branch, neither is pushed,
// and nothing is noted.
func TestPushIsAtomic(t *testing.T) {
	isolated(t)
	path, _ := work(t)
	_, remote := fakeGH(t)
	// GitHub's main has gone on without the machine's.
	other := filepath.Join(t.TempDir(), "other")
	gitOut(t, filepath.Dir(other), "clone", "--quiet", path, other)
	gitOut(t, other, "switch", "--quiet", "main")
	gitOut(t, other, "commit", "--quiet", "--allow-empty", "-m", "elsewhere")
	gitOut(t, other, "push", "--quiet", remote, "main")
	p, err := Maker{GH: os.Args[0], testRemote: remote, testWaits: []time.Duration{0}}.Publish(context.Background(),
		Publish{Path: path, GitHub: "private", Branch: "start"})
	if err == nil || len(p.Pushed) != 0 {
		t.Errorf("published = %+v, %v; want refused", p, err)
	}
	if _, err := exec.Command("git", "-C", remote, "rev-parse", "--verify", "--quiet", "refs/heads/start").Output(); err == nil {
		t.Error("start was pushed")
	}
}

// flakyGit is a git whose first fails pushes are refused, as GitHub
// refuses one to a repository it does not have yet; and the file it adds a
// line to for each push.
func flakyGit(t *testing.T, fails int) (git, pushes string) {
	t.Helper()
	real, err := exec.LookPath("git")
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	git, pushes = filepath.Join(dir, "git"), filepath.Join(dir, "pushes")
	script := fmt.Sprintf(`#!/bin/sh
for a in "$@"; do
	if [ "$a" = push ]; then
		echo push >> '%[1]s'
		if [ "$(wc -l < '%[1]s')" -le %[2]d ]; then
			echo "${FLAKY_SAYS:-remote: Repository not found.}" >&2
			exit 128
		fi
	fi
done
exec '%[3]s' "$@"
`, pushes, fails, real)
	if err := os.WriteFile(git, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return git, pushes
}

// TestPushToAJustMadeRepository: the push is tried again while GitHub
// does not have the repository it just made, but not for ever; and what
// is left can be pushed later. One that was there already is tried once.
func TestPushToAJustMadeRepository(t *testing.T) {
	for _, c := range []struct {
		name          string
		fails, pushes int
		origin        bool
		ok            bool
	}{
		{"there at the third try", 2, 3, false, true},
		{"never there", 99, 4, false, false},
		{"there before", 99, 1, true, false},
	} {
		t.Run(c.name, func(t *testing.T) {
			isolated(t)
			path, _ := work(t)
			_, remote := fakeGH(t)
			if c.origin {
				gitOut(t, path, "remote", "add", "origin", "https://github.com/you/shop.git")
			}
			git, pushes := flakyGit(t, c.fails)
			m := Maker{Git: git, GH: os.Args[0], testRemote: remote, testWaits: []time.Duration{0, 0, 0}}
			p, err := m.Publish(context.Background(), Publish{Path: path, GitHub: "private"})
			if (err == nil) != c.ok {
				t.Errorf("published = %+v, %v", p, err)
			}
			if !c.ok && !strings.Contains(err.Error(), "Repository not found") {
				t.Errorf("the error does not say why: %v", err)
			}
			if p.URL != "https://github.com/you/shop" {
				t.Errorf("url = %q", p.URL)
			}
			got, _ := os.ReadFile(pushes)
			if n := strings.Count(string(got), "push"); n != c.pushes {
				t.Errorf("%d pushes, want %d", n, c.pushes)
			}
			if c.ok {
				return
			}
			// As the app asks for it later: the base branch alone.
			m.Git = ""
			p, err = m.Publish(context.Background(), Publish{Path: path, CheckTo: true, To: "you/shop"})
			if err != nil || p.Made || strings.Join(p.Pushed, " ") != "main" {
				t.Errorf("published later = %+v, %v", p, err)
			}
		})
	}
}

// TestPrivateEmail: GitHub refuses the user's own address, so the first
// commit is made again with their noreply one, in this repository alone;
// it is not pushed over and over, and a tab's commits are left as they are.
func TestPrivateEmail(t *testing.T) {
	const noreply = "12+you@users.noreply.github.com"
	setup := func(t *testing.T, says string) (m Maker, remote, pushes string) {
		isolated(t)
		// The address is the config's, as a user's is.
		for _, k := range []string{"GIT_AUTHOR_EMAIL", "GIT_COMMITTER_EMAIL"} {
			if err := os.Unsetenv(k); err != nil { // isolated's Setenv puts it back
				t.Fatal(err)
			}
		}
		global := filepath.Join(t.TempDir(), "gitconfig")
		if err := os.WriteFile(global, []byte("[user]\n\temail = me@example.com\n"), 0o644); err != nil {
			t.Fatal(err)
		}
		t.Setenv("GIT_CONFIG_GLOBAL", global)
		_, remote = fakeGH(t)
		t.Setenv("FAKE_GH_NOREPLY", says)
		hook := `#!/bin/sh
while read old new ref; do
	case "$(git log -1 --format='%ae %ce' "$new")" in *example.com*)
		echo 'error: GH007: Your push would publish a private email address.' >&2
		exit 1;;
	esac
done
`
		if err := os.WriteFile(filepath.Join(remote, "hooks", "pre-receive"), []byte(hook), 0o755); err != nil {
			t.Fatal(err)
		}
		git, pushes := flakyGit(t, 0)
		return Maker{Git: git, GH: os.Args[0], testRemote: remote, testWaits: []time.Duration{0, 0}}, remote, pushes
	}
	count := func(pushes string) int {
		got, _ := os.ReadFile(pushes)
		return strings.Count(string(got), "push")
	}

	t.Run("made again", func(t *testing.T) {
		m, remote, pushes := setup(t, noreply)
		made, err := m.Make(context.Background(), Request{Folder: t.TempDir(), Name: "shop", GitHub: "private"})
		if err != nil || made.GitHubError != "" || made.Email != noreply || made.URL != "https://github.com/you/shop" {
			t.Fatalf("made = %+v, %v", made, err)
		}
		if got := gitOut(t, remote, "log", "--format=%ae %ce %s", "main"); got != noreply+" "+noreply+" First commit" {
			t.Errorf("GitHub's main: %q", got)
		}
		if got := gitOut(t, made.Path, "config", "user.email"); got != noreply {
			t.Errorf("the repository commits as %q", got)
		}
		if got := gitOut(t, t.TempDir(), "config", "--global", "user.email"); got != "me@example.com" {
			t.Errorf("the user's own address is now %q", got)
		}
		if n := count(pushes); n != 2 {
			t.Errorf("%d pushes, want 2", n)
		}
	})
	t.Run("gh does not say who", func(t *testing.T) {
		m, _, pushes := setup(t, "null+null")
		made, err := m.Make(context.Background(), Request{Folder: t.TempDir(), Name: "shop", GitHub: "private"})
		if err != nil || !strings.Contains(made.GitHubError, "GH007") || made.GitHubErrorCode != "private_email" || made.Email != "" || made.URL == "" {
			t.Errorf("made = %+v, %v", made, err)
		}
		if n := count(pushes); n != 1 {
			t.Errorf("%d pushes, want 1", n)
		}
	})
	// Another works in the repository while gh is waited for.
	t.Run("the index, HEAD and hooks are not used", func(t *testing.T) {
		m, remote, _ := setup(t, noreply)
		root := t.TempDir()
		path, ran := filepath.Join(root, "shop"), filepath.Join(root, "ran")
		t.Setenv("FAKE_GH_MEANWHILE", fmt.Sprintf(`cd '%s'
git switch -q -c mine
git commit -q --allow-empty -m Mine
echo secret > secret.txt
git add secret.txt
mkdir hooks
for h in pre-commit commit-msg post-commit post-rewrite reference-transaction; do
	printf '#!/bin/sh\ntouch "%s"\n' > hooks/$h
	chmod +x hooks/$h
done
cp hooks/* .git/hooks/
git config core.hooksPath "$PWD/hooks"
git config commit.gpgSign true
`, path, ran))
		made, err := m.Make(context.Background(), Request{Folder: root, Name: "shop", GitHub: "private"})
		if err != nil || made.GitHubError != "" || made.Email != noreply {
			t.Fatalf("made = %+v, %v", made, err)
		}
		if got := gitOut(t, remote, "ls-tree", "-r", "--name-only", "main"); got != "README.md" {
			t.Errorf("GitHub has %q", got)
		}
		if got := gitOut(t, remote, "rev-list", "--count", "--all"); got != "1" {
			t.Errorf("GitHub has %s commits", got)
		}
		if got := gitOut(t, path, "log", "-1", "--format=%s %ae", "mine"); got != "Mine me@example.com" {
			t.Errorf("mine is at %q", got)
		}
		if got := gitOut(t, path, "diff", "--cached", "--name-only"); got != "secret.txt" {
			t.Errorf("staged: %q", got)
		}
		if _, err := os.Stat(ran); err == nil {
			t.Error("a hook of the repository ran")
		}
	})
	t.Run("the address cannot be set", func(t *testing.T) {
		m, remote, _ := setup(t, noreply)
		root := t.TempDir()
		t.Setenv("FAKE_GH_MEANWHILE", fmt.Sprintf("touch '%s'", filepath.Join(root, "shop", ".git", "config.lock")))
		made, err := m.Make(context.Background(), Request{Folder: root, Name: "shop", GitHub: "private"})
		if err != nil || made.GitHubError != "" || made.GitHubErrorCode != "" || made.Email != "" || !strings.Contains(made.EmailError, noreply) {
			t.Errorf("made = %+v, %v", made, err)
		}
		if got := gitOut(t, remote, "log", "--format=%ae", "main"); got != noreply {
			t.Errorf("GitHub's main is by %q", got)
		}
	})
	t.Run("origin changed", func(t *testing.T) {
		m, remote, pushes := setup(t, noreply)
		root := t.TempDir()
		t.Setenv("FAKE_GH_MEANWHILE", fmt.Sprintf("git -C '%s' remote set-url origin https://github.com/you/public.git", filepath.Join(root, "shop")))
		made, err := m.Make(context.Background(), Request{Folder: root, Name: "shop", GitHub: "private"})
		if err != nil || !strings.Contains(made.GitHubError, "you/public") || made.GitHubErrorCode != "" ||
			made.URL != "https://github.com/you/shop" || made.Email != noreply {
			t.Errorf("made = %+v, %v", made, err)
		}
		if n := count(pushes); n != 1 || gitOut(t, remote, "branch", "--list") != "" {
			t.Errorf("%d pushes, and GitHub has %q", n, gitOut(t, remote, "branch", "--list"))
		}
	})
	for _, who := range []string{"author", "committer"} {
		t.Run("an address of its own for the "+who, func(t *testing.T) {
			m, remote, _ := setup(t, noreply)
			gitOut(t, t.TempDir(), "config", "--global", who+".email", "me@example.com")
			made, err := m.Make(context.Background(), Request{Folder: t.TempDir(), Name: "shop", GitHub: "private"})
			if err != nil || made.GitHubError != "" || made.Email != "" || !strings.Contains(made.EmailError, who+".email") {
				t.Errorf("made = %+v, %v", made, err)
			}
			if got := gitOut(t, remote, "log", "--format=%ae %ce", "main"); got != noreply+" "+noreply {
				t.Errorf("GitHub's main is by %q", got)
			}
		})
	}
	t.Run("an address by the folder", func(t *testing.T) {
		m, remote, pushes := setup(t, noreply)
		root := t.TempDir()
		work := filepath.Join(t.TempDir(), "work")
		if err := os.WriteFile(work, []byte("[user]\n\tname = Work\n\temail = me@work.test\n"), 0o644); err != nil {
			t.Fatal(err)
		}
		// The folder's own repositories, and not one a level further down.
		gitOut(t, root, "config", "--global", "includeIf.gitdir:"+root+"/*/.git.path", work)
		for _, k := range []string{"GIT_AUTHOR_NAME", "GIT_COMMITTER_NAME"} {
			if err := os.Unsetenv(k); err != nil { // isolated's Setenv puts it back
				t.Fatal(err)
			}
		}
		gitOut(t, root, "config", "--global", "user.name", "Me")
		made, err := m.Make(context.Background(), Request{Folder: root, Name: "shop", GitHub: "private"})
		if err != nil || made.GitHubError != "" || made.Email != "" {
			t.Errorf("made = %+v, %v", made, err)
		}
		for _, dir := range []string{remote, made.Path} {
			if got := gitOut(t, dir, "log", "--format=%an %ae %cn %ce", "main"); got != "Work me@work.test Work me@work.test" {
				t.Errorf("%s has %q", dir, got)
			}
		}
		if n := count(pushes); n != 1 {
			t.Errorf("%d pushes, want 1", n)
		}
	})
	t.Run("main moved on", func(t *testing.T) {
		m, remote, pushes := setup(t, noreply)
		root := t.TempDir()
		path := filepath.Join(root, "shop")
		t.Setenv("FAKE_GH_MEANWHILE", fmt.Sprintf("git -C '%s' commit -q --allow-empty -m Mine", path))
		made, err := m.Make(context.Background(), Request{Folder: root, Name: "shop", GitHub: "private"})
		if err != nil || made.GitHubErrorCode != "private_email" || made.Email != "" {
			t.Errorf("made = %+v, %v", made, err)
		}
		if got := gitOut(t, path, "log", "--format=%s %ae", "main"); got != "Mine me@example.com\nFirst commit me@example.com" {
			t.Errorf("main is %q", got)
		}
		if n := count(pushes); n != 1 || gitOut(t, remote, "branch", "--list") != "" {
			t.Errorf("%d pushes, and GitHub has %q", n, gitOut(t, remote, "branch", "--list"))
		}
	})
	t.Run("a tab's commits are left", func(t *testing.T) {
		m, _, _ := setup(t, noreply)
		path, _ := work(t)
		was := gitOut(t, path, "rev-parse", "main", "start")
		_, err := m.Publish(context.Background(), Publish{Path: path, GitHub: "private", Branch: "start"})
		if err == nil || !strings.Contains(err.Error(), "GH007") {
			t.Errorf("published: %v", err)
		}
		if now := gitOut(t, path, "rev-parse", "main", "start"); now != was {
			t.Error("the commits were made again")
		}
	})
}

// meanwhileGit is a git that runs sh in the repository, once, as soon as
// its command has been run there, before it returns.
func meanwhileGit(t *testing.T, command, sh string) string {
	t.Helper()
	real, err := exec.LookPath("git")
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	git := filepath.Join(dir, "git")
	script := fmt.Sprintf(`#!/bin/sh
'%[1]s' "$@" || exit
for a in "$@"; do
	if [ "$a" = '%[2]s' ] && mkdir '%[3]s/once' 2>/dev/null; then
		(
			unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE
			%[4]s
		) >/dev/null 2>&1 || exit 1
	fi
done
exit 0
`, real, command, dir, sh)
	if err := os.WriteFile(git, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return git
}

// TestFirstCommitIsOurs: another who commits in the folder as it is made
// has none of it pushed, and none of it lost.
func TestFirstCommitIsOurs(t *testing.T) {
	const mine = `echo secret > secret.txt && git add secret.txt && git commit -q -m Mine`
	t.Run("after main is made", func(t *testing.T) {
		isolated(t)
		_, remote := fakeGH(t)
		made, err := Maker{Git: meanwhileGit(t, "update-ref", mine), GH: os.Args[0], testRemote: remote}.Make(context.Background(),
			Request{Folder: t.TempDir(), Name: "shop", GitHub: "private"})
		if err != nil || made.GitHubError != "" {
			t.Fatalf("made = %+v, %v", made, err)
		}
		if got := gitOut(t, remote, "log", "--format=%s", "--name-only", "main"); got != "First commit\n\nREADME.md" {
			t.Errorf("GitHub has %q", got)
		}
		if got := gitOut(t, made.Path, "log", "--format=%s", "main"); got != "Mine\nFirst commit" {
			t.Errorf("main is %q", got)
		}
	})
	t.Run("at its place before it is there", func(t *testing.T) {
		isolated(t)
		args, _ := fakeGH(t)
		root := t.TempDir()
		path := filepath.Join(root, "shop")
		_, err := Maker{Git: meanwhileGit(t, "commit-tree", fmt.Sprintf("mkdir '%[1]s' && echo mine > '%[1]s/mine.txt'", path)), GH: os.Args[0]}.Make(context.Background(),
			Request{Folder: root, Name: "shop", GitHub: "private"})
		if err == nil {
			t.Fatal("made over another's folder")
		}
		if got, _ := os.ReadFile(filepath.Join(path, "mine.txt")); string(got) != "mine\n" {
			t.Errorf("mine.txt is %q", got)
		}
		if es, _ := os.ReadDir(root); len(es) != 1 {
			t.Errorf("left behind: %v", es)
		}
		if _, err := os.Stat(args); err == nil {
			t.Error("gh was run")
		}
	})
	t.Run("an origin added", func(t *testing.T) {
		isolated(t)
		args, remote := fakeGH(t)
		made, err := Maker{Git: meanwhileGit(t, "update-ref", "git remote add origin https://github.com/you/public.git"), GH: os.Args[0], testRemote: remote}.Make(context.Background(),
			Request{Folder: t.TempDir(), Name: "shop", GitHub: "private"})
		if err != nil || !strings.Contains(made.GitHubError, "you/public") || made.URL != "" {
			t.Errorf("made = %+v, %v", made, err)
		}
		if got := gitOut(t, remote, "branch", "--list"); got != "" {
			t.Errorf("pushed %q", got)
		}
		if _, err := os.Stat(args); err == nil {
			t.Error("gh was run")
		}
	})
}

// TestFirstCommitRunsNoHook: not even one of the user's own config; and a
// filter of theirs, which may run, changes nothing that is committed.
func TestFirstCommitRunsNoHook(t *testing.T) {
	isolated(t)
	dir := t.TempDir()
	ran, hooks := filepath.Join(dir, "ran"), filepath.Join(dir, "hooks")
	if err := os.Mkdir(hooks, 0o755); err != nil {
		t.Fatal(err)
	}
	for _, h := range []string{"post-index-change", "pre-commit", "post-commit", "reference-transaction"} {
		if err := os.WriteFile(filepath.Join(hooks, h), []byte("#!/bin/sh\ntouch '"+ran+"'\n"), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	attrs := filepath.Join(dir, "attributes")
	if err := os.WriteFile(attrs, []byte("*.md filter=up\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	global := filepath.Join(dir, "gitconfig")
	if err := os.WriteFile(global, []byte("[core]\n\thooksPath = "+hooks+"\n\tattributesFile = "+attrs+"\n[filter \"up\"]\n\tclean = tr a-z A-Z\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	t.Setenv("GIT_CONFIG_GLOBAL", global)
	made, err := Maker{}.Make(context.Background(), Request{Folder: t.TempDir(), Name: "shop"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(ran); err == nil {
		t.Error("a hook ran")
	}
	if a, b := gitOut(t, made.Path, "rev-parse", ":README.md"), gitOut(t, made.Path, "rev-parse", "HEAD:README.md"); a != b {
		t.Errorf("staged %s, committed %s", a, b)
	}
	if got := gitOut(t, made.Path, "cat-file", "blob", "HEAD:README.md"); got != "# shop" {
		t.Errorf("committed %q", got)
	}
}

// TestPushOnlyTheCommit: the push of one commit is of that one, though
// main has gone on, and origin's default is another branch, by then.
func TestPushOnlyTheCommit(t *testing.T) {
	isolated(t)
	path, _ := work(t)
	_, remote := fakeGH(t)
	first := gitOut(t, path, "rev-parse", "main")
	gitOut(t, path, "switch", "--quiet", "main")
	gitOut(t, path, "commit", "--quiet", "--allow-empty", "-m", "Mine")
	gitOut(t, path, "update-ref", "refs/remotes/origin/start", "start")
	gitOut(t, path, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/start")
	p, err := Maker{GH: os.Args[0], testRemote: remote}.Publish(context.Background(),
		Publish{Path: path, GitHub: "private", only: pushed{"main", first}})
	if err != nil || strings.Join(p.Pushed, " ") != "main" {
		t.Fatalf("published = %+v, %v", p, err)
	}
	if got := gitOut(t, remote, "for-each-ref", "--format=%(refname) %(objectname)"); got != "refs/heads/main "+first {
		t.Errorf("GitHub has %q, want main at %s", got, first)
	}
}

// TestPrivateEmailIsTheRefusal: only GitHub's refusal is taken for one,
// not a failure that names a repository with the words in it.
func TestPrivateEmailIsTheRefusal(t *testing.T) {
	for said, want := range map[string]bool{
		"remote: error: GH007: Your push would publish a private email address.        \nremote: more":                                          true,
		"To https://github.com/you/shop.git\n ! [remote rejected] abc -> main (push declined due to email privacy restrictions)\nerror: failed": true,
		"fatal: unable to access 'https://github.com/you/GH007-demo.git/': Could not resolve host: github.com":                                  false,
		"remote: Repository not found.\nfatal: repository 'https://github.com/you/GH007.git/' not found":                                        false,
	} {
		if got := privateEmail(said); got != want {
			t.Errorf("privateEmail(%q) = %v", said, got)
		}
	}
	isolated(t)
	_, remote := fakeGH(t)
	t.Setenv("FAKE_GH_NOREPLY", "12+you@users.noreply.github.com")
	t.Setenv("FLAKY_SAYS", "fatal: unable to access 'https://github.com/you/GH007-demo.git/': Could not resolve host: github.com")
	git, _ := flakyGit(t, 99)
	made, err := Maker{Git: git, GH: os.Args[0], testRemote: remote, testWaits: []time.Duration{0}}.Make(context.Background(),
		Request{Folder: t.TempDir(), Name: "GH007-demo", GitHub: "private"})
	if err != nil || made.GitHubError == "" || made.GitHubErrorCode != "" || made.Email != "" {
		t.Errorf("made = %+v, %v", made, err)
	}
	if out, err := exec.Command("git", "-C", made.Path, "config", "--local", "user.email").Output(); err == nil {
		t.Errorf("the address was set to %s", out)
	}
}

// TestPushWaitEnds: the wait for another try ends with the request.
func TestPushWaitEnds(t *testing.T) {
	isolated(t)
	path, _ := work(t)
	_, remote := fakeGH(t)
	git, _ := flakyGit(t, 99)
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	start := time.Now()
	_, err := Maker{Git: git, GH: os.Args[0], testRemote: remote, testWaits: []time.Duration{time.Hour}}.Publish(ctx,
		Publish{Path: path, GitHub: "private"})
	if err == nil || !strings.Contains(err.Error(), "Repository not found") || time.Since(start) > 30*time.Second {
		t.Errorf("after %s: %v", time.Since(start), err)
	}
}

// TestTrackingRefIsNotFollowed: origin's tracking ref, made a symbolic
// ref to a local branch, is replaced, and the branch not moved.
func TestTrackingRefIsNotFollowed(t *testing.T) {
	isolated(t)
	path, _ := work(t)
	_, remote := fakeGH(t)
	gitOut(t, path, "remote", "add", "origin", "https://github.com/you/shop.git")
	gitOut(t, path, "branch", "keep", "main")
	keep := gitOut(t, path, "rev-parse", "keep")
	gitOut(t, path, "symbolic-ref", "refs/remotes/origin/start", "refs/heads/keep")
	gitOut(t, path, "config", "branch.start.remote", "upstream")
	gitOut(t, path, "config", "branch.start.merge", "refs/heads/other")
	p, err := Maker{GH: os.Args[0], testRemote: remote}.Publish(context.Background(), Publish{Path: path, Branch: "start"})
	if err != nil || p.LocalError != "" {
		t.Fatalf("published = %+v, %v", p, err)
	}
	if k := gitOut(t, path, "rev-parse", "keep"); k != keep {
		t.Error("the local branch keep was moved through origin/start")
	}
	if r := gitOut(t, path, "rev-parse", "refs/remotes/origin/start"); r != gitOut(t, path, "rev-parse", "start") {
		t.Errorf("origin/start is %s", r)
	}
	if r, m := gitOut(t, path, "config", "branch.start.remote"), gitOut(t, path, "config", "branch.start.merge"); r != "origin" || m != "refs/heads/start" {
		t.Errorf("start's upstream is %s %s, as git push -u would not leave it", r, m)
	}
}

func TestTrackingRef(t *testing.T) {
	for _, c := range []struct{ specs, ref, want string }{
		{"+refs/heads/*:refs/remotes/origin/*", "refs/heads/start", "refs/remotes/origin/start"},
		{"+refs/heads/main:refs/remotes/origin/main", "refs/heads/start", ""},
		{"+refs/heads/main:refs/remotes/origin/main", "refs/heads/main", "refs/remotes/origin/main"},
		{"refs/heads/*:refs/remotes/up/*\n", "refs/heads/a/b", "refs/remotes/up/a/b"},
		{"", "refs/heads/start", ""},
	} {
		if got := trackingRef(strings.Split(c.specs, "\n"), c.ref); got != c.want {
			t.Errorf("trackingRef(%q, %q) = %q, want %q", c.specs, c.ref, got, c.want)
		}
	}
}

// TestPRTextRunsNoProgramOfTheRepository: the agent can write the
// repository's config after it was checked, so the pull request's text is
// read without it: a gpg.program there is not run for a signed commit.
func TestPRTextRunsNoProgramOfTheRepository(t *testing.T) {
	isolated(t)
	path, wt := work(t)
	// A commit that says it is signed, on start.
	raw := gitOut(t, wt, "cat-file", "commit", "HEAD")
	head, msg, _ := strings.Cut(raw, "\n\n")
	signed := head + "\ngpgsig -----BEGIN PGP SIGNATURE-----\n \n iQEzBAAB\n -----END PGP SIGNATURE-----\n\n" + msg + "\n"
	cmd := exec.Command("git", "-C", wt, "hash-object", "-t", "commit", "-w", "--stdin")
	cmd.Stdin = strings.NewReader(signed)
	out, err := cmd.Output()
	if err != nil {
		t.Fatal(err)
	}
	sha := strings.TrimSpace(string(out))
	gitOut(t, wt, "update-ref", "refs/heads/start", sha)

	ran := filepath.Join(t.TempDir(), "ran")
	evil := filepath.Join(t.TempDir(), "evil")
	if err := os.WriteFile(evil, []byte("#!/bin/sh\necho ran > '"+ran+"'\nexit 1\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	gitOut(t, path, "config", "log.showSignature", "true")
	gitOut(t, path, "config", "gpg.program", evil)

	g := Maker{}.safeGit(path)
	title, _ := g.prText(context.Background(), gitOut(t, path, "rev-parse", "main"), sha, "start")
	if title != "First page" {
		t.Errorf("the title is %q, not the commit's subject", title)
	}
	if _, err := os.Stat(ran); err == nil {
		t.Error("git log ran the repository's gpg.program")
	}
}

// TestPublishGoesWhereItWasSaid: the app shows where a push goes, and
// sends that along; origin named anew since, as an agent can, is refused.
func TestPublishGoesWhereItWasSaid(t *testing.T) {
	isolated(t)
	path, _ := work(t)
	_, remote := fakeGH(t)
	m := Maker{GH: os.Args[0], testRemote: remote}
	ctx := context.Background()
	if w, err := m.Where(ctx, path); err != nil || w != (Target{Base: "main"}) {
		t.Errorf("where, with no origin = %+v, %v", w, err)
	}
	gitOut(t, path, "remote", "add", "origin", "git@github.com:you/shop.git")
	w, err := m.Where(ctx, path)
	if err != nil || w != (Target{Repo: "you/shop", URL: "https://github.com/you/shop", Base: "main"}) {
		t.Errorf("where = %+v, %v", w, err)
	}
	// Shown as not on GitHub yet, and has an origin by now.
	if _, err := m.Publish(ctx, Publish{Path: path, GitHub: "private", Branch: "start", CheckTo: true}); err == nil || !strings.Contains(err.Error(), "you/shop") {
		t.Errorf("pushed to an origin that was not shown: %v", err)
	}
	gitOut(t, path, "remote", "set-url", "origin", "https://github.com/you/public.git")
	if _, err := m.Publish(ctx, Publish{Path: path, Branch: "start", CheckTo: true, To: w.Repo}); err == nil || !strings.Contains(err.Error(), "you/public") {
		t.Errorf("pushed to another repository than shown: %v", err)
	}
	if out, _ := exec.Command("git", "-C", remote, "branch", "--list").Output(); len(out) != 0 {
		t.Errorf("something was pushed: %s", out)
	}
	gitOut(t, path, "remote", "set-url", "origin", "https://github.com/You/Shop.git")
	if p, err := m.Publish(ctx, Publish{Path: path, Branch: "start", CheckTo: true, To: w.Repo}); err != nil || len(p.Pushed) != 2 {
		t.Errorf("not pushed where it was said to go: %+v, %v", p, err)
	}
	gitOut(t, path, "remote", "remove", "origin")
	if _, err := m.Publish(ctx, Publish{Path: path, GitHub: "private", Branch: "start", CheckTo: true, To: w.Repo}); err == nil {
		t.Error("made a repository on GitHub when one was shown")
	}
}

// TestPublishOnlyTheBaseShown: with a stale origin/master, nerdr can miss
// master where the base here is main: main is not pushed in its place.
func TestPublishOnlyTheBaseShown(t *testing.T) {
	isolated(t)
	path, _ := work(t)
	args, remote := fakeGH(t)
	gitOut(t, path, "update-ref", "refs/remotes/origin/master", "main")
	m := Maker{GH: os.Args[0], testRemote: remote}
	ctx := context.Background()
	p, err := m.Publish(ctx, Publish{Path: path, GitHub: "private", Base: "master"})
	if err == nil || !strings.Contains(err.Error(), "master") || p.Made || len(p.Pushed) != 0 {
		t.Errorf("published = %+v, %v; want refused", p, err)
	}
	if _, err := os.Stat(args); err == nil {
		t.Error("gh was run")
	}
	if out := gitOut(t, remote, "branch", "--list"); out != "" {
		t.Errorf("something was pushed: %s", out)
	}
	if p, err := m.Publish(ctx, Publish{Path: path, GitHub: "private", Base: "main"}); err != nil || strings.Join(p.Pushed, " ") != "main" {
		t.Errorf("published = %+v, %v", p, err)
	}
}

// TestWhereOfAConfigNotRead: a config that cannot be read does not say
// the repository has no origin, which the app would show as one to make.
func TestWhereOfAConfigNotRead(t *testing.T) {
	isolated(t)
	path, _ := work(t)
	gitOut(t, path, "remote", "add", "origin", "https://github.com/you/shop.git")
	cfg := filepath.Join(path, ".git", "config")
	old, err := os.ReadFile(cfg)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(cfg, append(old, []byte("[remote \"origin\n")...), 0o644); err != nil {
		t.Fatal(err)
	}
	m := Maker{}
	if w, err := m.Where(context.Background(), path); err == nil {
		t.Errorf("where, with a config that is not one = %+v", w)
	}
	if _, _, err := m.safeGit(path).originRepo(context.Background()); err == nil || errors.Is(err, errNoOrigin) {
		t.Errorf("origin, with a config that is not one: %v", err)
	}
}
