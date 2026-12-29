package newrepo

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
)

// Publish is a repository on the machine to have on GitHub, with its
// base branch and a tab's branch pushed there.
type Publish struct {
	// Path is the repository's main checkout.
	Path string
	// Name is the repository's on GitHub; "" is its folder's.
	Name string
	// GitHub is "private" or "public", for a repository not yet on
	// GitHub; one whose origin is on GitHub is pushed to as it is.
	GitHub      string
	Description string
	// Branch is the tab's, pushed after its base branch; "" for none.
	Branch string
	// PR opens a pull request of Branch into its base, unless one is open.
	PR bool
	// CheckTo says To is where the push was said to go, as Where said
	// it: origin's repository on GitHub, or "" for one yet to be made.
	// The push is refused when origin names another by now.
	CheckTo bool
	To      string
	// Base is the base branch the app showed, "" for none said: nothing
	// is pushed when it is another.
	Base string
	// only, when set, is the one commit pushed, to its branch, whatever
	// the repository's branches are at by now.
	only pushed
}

// Target is where a repository's pushes go.
type Target struct {
	// Repo is the owner/name on GitHub origin names, and URL its page;
	// both "" for a repository with no origin, which is first made.
	Repo string `json:"repo,omitempty"`
	URL  string `json:"url,omitempty"`
	// Base is the branch Publish pushes when it is given none; "" when
	// there is none.
	Base string `json:"base,omitempty"`
}

// Where says where Publish would push the repository at path, for the
// app to show before it is asked to. The repository's config, which says
// it, is the agent's to write: so it is shown, and Publish given what
// was shown.
func (m Maker) Where(ctx context.Context, path string) (Target, error) {
	g := m.safeGit(path)
	if err := g.checkMain(); err != nil {
		return Target{}, err
	}
	repo, _, err := g.originRepo(ctx)
	switch {
	case errors.Is(err, errNoOrigin):
		return Target{Base: g.base(ctx, "")}, nil
	case err != nil:
		return Target{}, err
	}
	return Target{Repo: repo, URL: "https://github.com/" + repo, Base: g.base(ctx, "")}, nil
}

// moved is the refusal of a push that would not go where it was said to.
func moved(said, now string) error {
	name := func(r string) string {
		if r == "" {
			return "no repository on GitHub yet"
		}
		return r
	}
	return fmt.Errorf("the push was to go to %s, but origin now names %s: look again, and push if that is right", name(said), name(now))
}

// Published is what Publish did.
type Published struct {
	// URL is the repository's on GitHub, without any credentials.
	URL string `json:"url,omitempty"`
	// Made says the repository was made on GitHub now.
	Made bool `json:"made"`
	// Pushed are the branches pushed.
	Pushed []string `json:"pushed"`
	// PR is the pull request's URL; PRWasOpen says it was open already.
	PR        string `json:"pr,omitempty"`
	PRWasOpen bool   `json:"pr_was_open,omitempty"`
	// Uncommitted is how many files in Branch's worktree have changes
	// not committed, and so not pushed; UncommittedError why they could
	// not be counted.
	Uncommitted      int    `json:"uncommitted,omitempty"`
	UncommittedError string `json:"uncommitted_error,omitempty"`
	// LocalError says what of the push could not be noted in the
	// repository: origin's tracking refs, the branches' upstream.
	LocalError string `json:"local_error,omitempty"`
}

// Publish makes the repository at p.Path on GitHub if it has no origin,
// and pushes p.Branch's base and p.Branch there, with a pull request if
// asked. What was done before a step failed is in Published.
//
// The repository may have been worked on by a sandboxed agent, and the
// connector runs as the user, outside any sandbox. So git is run as
// nerdr's gitsafe runs it, in what it needs here: its directories pinned
// from the main checkout's side, never read from a worktree's .git file;
// no hooks, no fsmonitor; and a repository whose own config names
// programs to run is refused. The push itself reads none of the
// repository's config: the commits are named once, and pushed to the
// GitHub repository origin names, by its URL, from a bare repository of
// the connector's own that borrows the objects (pushFrom). gh runs outside
// the repository, told which one with --repo.
func (m Maker) Publish(ctx context.Context, p Publish) (Published, error) {
	var out Published
	if p.Name == "" {
		p.Name = filepath.Base(p.Path)
	}
	g := m.safeGit(p.Path)
	if err := g.checkMain(); err != nil {
		return out, err
	}
	if err := g.checkConfig(ctx, g.env()); err != nil {
		return out, err
	}
	if p.Branch != "" && !g.branch(ctx, p.Branch) {
		return out, fmt.Errorf("%s has no branch %q", p.Name, p.Branch)
	}
	base := p.only.branch
	if base == "" {
		base = g.base(ctx, p.Branch)
	}
	if base == "" {
		return out, fmt.Errorf("%s has no base branch to push: neither main nor master", p.Name)
	}
	if p.Base != "" && p.Base != base {
		return out, fmt.Errorf("the push was to be of %s, but the base branch of %s on the machine is %s: push it from the machine", p.Base, p.Name, base)
	}
	// What is pushed is named once, as commits: the branches can move on
	// while it is pushed, but not what is pushed.
	var push []pushed
	for _, b := range []string{base, p.Branch} {
		if b == "" || slices.ContainsFunc(push, func(x pushed) bool { return x.branch == b }) {
			continue
		}
		if b == p.only.branch {
			push = append(push, p.only)
			continue
		}
		sha, err := g.run(ctx, "rev-parse", "--verify", "--quiet", "--end-of-options", "refs/heads/"+b+"^{commit}")
		if err != nil {
			return out, fmt.Errorf("%s has no branch %q", p.Name, b)
		}
		push = append(push, pushed{b, strings.TrimSpace(string(sha))})
	}
	if p.Branch != "" {
		if wt, ok := g.worktree(p.Branch); ok {
			n, err := g.uncommitted(ctx, wt)
			if err != nil {
				out.UncommittedError = err.Error()
			}
			out.Uncommitted = n
		}
	}

	gh := m.GH
	if gh == "" {
		gh = find("gh")
	}
	repo, ssh, err := g.originRepo(ctx)
	switch {
	case errors.Is(err, errNoOrigin):
		if p.CheckTo && p.To != "" {
			return out, moved(p.To, "")
		}
		if p.GitHub != "private" && p.GitHub != "public" {
			return out, fmt.Errorf("%s has no origin: say whether GitHub's is private or public", p.Name)
		}
		if _, err := exec.LookPath(gh); err != nil {
			return out, errors.New("gh, GitHub's command, is not on the machine: install it and run gh auth login there")
		}
		if repo, err = m.create(ctx, gh, p); err != nil {
			return out, err
		}
		out.Made, out.URL = true, "https://github.com/"+repo
		proto, _ := ghRun(ctx, gh, "config", "get", "git_protocol", "-h", "github.com")
		ssh = strings.TrimSpace(string(proto)) == "ssh"
		if _, err := g.run(ctx, "remote", "add", "origin", githubURL(repo, ssh)); err != nil {
			return out, fmt.Errorf("made https://github.com/%s, but git remote add: %w", repo, err)
		}
	case err != nil:
		return out, err
	case p.CheckTo && !strings.EqualFold(repo, p.To):
		return out, moved(p.To, repo)
	}
	out.URL = "https://github.com/" + repo

	// Pushed to that one repository, by its URL, not through origin's
	// config, from a repository of the connector's own that only borrows
	// the objects: no setting of the agent's repository is read.
	target := githubURL(repo, ssh)
	if m.testRemote != "" {
		target = m.testRemote
	}
	err = g.pushFrom(ctx, target, repo, push)
	if out.Made {
		// GitHub can refuse a push for some seconds to a repository it
		// just made. Any failure is tried again, but one that stays: how
		// it says so varies, and to push the same commits twice does no
		// harm.
		for _, wait := range m.waits() {
			if err == nil || errors.Is(err, errPrivateEmail) {
				break
			}
			select {
			case <-ctx.Done():
				return out, err
			case <-time.After(wait):
			}
			err = g.pushFrom(ctx, target, repo, push)
		}
	}
	if err != nil {
		return out, err
	}
	for _, x := range push {
		out.Pushed = append(out.Pushed, x.branch)
	}
	// As git push -u origin would, in the repository: nerdr sees the
	// branches pushed, and compares them with origin's.
	if err := g.track(ctx, push); err != nil {
		out.LocalError = err.Error()
	}

	if p.PR && p.Branch != "" && p.Branch != base {
		if _, err := exec.LookPath(gh); err != nil {
			return out, errors.New("pushed, but gh is not on the machine to open the pull request")
		}
		open, err := ghRun(ctx, gh, "pr", "list", "--repo", repo, "--head", p.Branch, "--base", base, "--state", "open", "--json", "url", "--jq", ".[0].url // empty")
		if err != nil {
			return out, fmt.Errorf("gh pr list: %w", err)
		}
		if u := strings.TrimSpace(string(open)); u != "" {
			out.PR, out.PRWasOpen = u, true
			return out, nil
		}
		title, body := g.prText(ctx, push[0].sha, push[len(push)-1].sha, p.Branch)
		said, err := ghRun(ctx, gh, "pr", "create", "--repo", repo, "--head", p.Branch, "--base", base, "--title", title, "--body", body)
		if err != nil {
			return out, fmt.Errorf("gh pr create: %w", err)
		}
		out.PR = lastURL(said)
	}
	return out, nil
}

// errPrivateEmail is GitHub's refusal of commits with an email address the
// user keeps private there. Pushed again, they are refused again.
var errPrivateEmail = errors.New("GitHub refused the commits, as they have an email address you keep private there (GH007). " +
	"On the machine, set git's user.email to your noreply address, which github.com/settings/emails shows, and make the commits again with it")

var noreplyOK = regexp.MustCompile(`^[0-9]+\+[A-Za-z0-9-]+@users\.noreply\.github\.com$`)

// privateEmail says whether what git push wrote on stderr is GitHub's
// refusal for a private email address: its own line of it, or git's of the
// branch refused, and not the words anywhere, as in a repository's name.
func privateEmail(stderr string) bool {
	for _, l := range strings.Split(stderr, "\n") {
		l = strings.TrimSpace(l)
		if strings.HasPrefix(l, "remote: error: GH007:") ||
			strings.HasPrefix(l, "! [remote rejected] ") && strings.HasSuffix(l, "(push declined due to email privacy restrictions)") {
			return true
		}
	}
	return false
}

// firstCommit is the commit Make made, as it was before anything else
// could write in the repository.
type firstCommit struct{ sha, tree, name string }

// madeAgain is the first commit made again with the address email; notSet
// is why the repository was not set to commit with it, nil when it was.
type madeAgain struct {
	email, sha string
	notSet     error
}

// noreply makes the first commit c of the repository at path again with
// the user's noreply address on GitHub, and has the repository commit with
// it from then on.
//
// Others can have worked in the repository since: so the commit is made
// from c's own tree, not from the index or HEAD, main is moved to it only
// from c, and git runs with no hooks.
func (m Maker) noreply(ctx context.Context, path string, c firstCommit) (madeAgain, error) {
	gh := m.GH
	if gh == "" {
		gh = find("gh")
	}
	out, err := ghRun(ctx, gh, "api", "user", "--jq", `"\(.id)+\(.login)@users.noreply.github.com"`)
	if err != nil {
		return madeAgain{}, fmt.Errorf("gh api user: %w", err)
	}
	email := strings.TrimSpace(string(out))
	if !noreplyOK.MatchString(email) {
		return madeAgain{}, fmt.Errorf("gh api user did not say who you are: %q", email)
	}
	g := m.safeGit(path)
	if err := g.checkMain(); err != nil {
		return madeAgain{}, err
	}
	if err := g.checkConfig(ctx, g.env()); err != nil {
		return madeAgain{}, err
	}
	env := append(g.env(), "GIT_AUTHOR_NAME="+c.name, "GIT_COMMITTER_NAME="+c.name,
		"GIT_AUTHOR_EMAIL="+email, "GIT_COMMITTER_EMAIL="+email)
	// commit-tree signs nothing, whatever commit.gpgSign says: no program runs.
	if out, err = g.runEnv(ctx, env, path, "commit-tree", "-m", firstMessage, c.tree); err != nil {
		return madeAgain{}, fmt.Errorf("git commit-tree: %w", err)
	}
	sha := strings.TrimSpace(string(out))
	if _, err := g.runEnv(ctx, env, path, "update-ref", "--no-deref", "-m", "noreply address", "refs/heads/main", sha, c.sha); err != nil {
		return madeAgain{}, fmt.Errorf("main has moved on: %w", err)
	}
	// The commit is made and can be pushed, whether or not this can be set.
	again := madeAgain{email: email, sha: sha}
	if _, err := g.run(ctx, "config", "--local", "user.email", email); err != nil {
		again.notSet = err
	} else {
		again.notSet = g.commitsAs(ctx, email)
	}
	return again, nil
}

// commitsAs says why a commit in the repository would not have the
// address email, as author and committer: author.email and committer.email,
// and the environment, go before user.email.
func (g safeGit) commitsAs(ctx context.Context, email string) error {
	for _, who := range []string{"author", "committer"} {
		out, err := g.run(ctx, "var", "GIT_"+strings.ToUpper(who)+"_IDENT")
		if err != nil {
			return fmt.Errorf("git var: %w", err)
		}
		// Name <address> seconds zone
		_, rest, _ := strings.Cut(string(out), "<")
		if got, _, _ := strings.Cut(rest, ">"); got != email {
			return fmt.Errorf("git's %s.email, or its environment, says %s, and goes before user.email", who, got)
		}
	}
	return nil
}

// waits is how long to wait before each new try of the push to a
// repository just made on GitHub.
func (m Maker) waits() []time.Duration {
	if m.testWaits != nil {
		return m.testWaits
	}
	return []time.Duration{time.Second, 2 * time.Second, 4 * time.Second, 8 * time.Second}
}

// track sets each branch's upstream to origin's branch of its name, and
// origin's tracking ref, as origin's fetch refspecs name it, to the commit
// pushed; it says what it could not.
func (g safeGit) track(ctx context.Context, push []pushed) error {
	specs, _ := g.run(ctx, "config", "--get-all", "remote.origin.fetch")
	var failed []string
	for _, x := range push {
		if ref := trackingRef(strings.Split(string(specs), "\n"), "refs/heads/"+x.branch); ref != "" {
			// Never through a symbolic ref, which could move a local branch.
			if _, err := g.run(ctx, "update-ref", "--no-deref", "-m", "push from nerdr-mobile", ref, x.sha); err != nil {
				failed = append(failed, ref+": "+err.Error())
			}
		}
		for k, v := range map[string]string{"remote": "origin", "merge": "refs/heads/" + x.branch} {
			if _, err := g.run(ctx, "config", "branch."+x.branch+"."+k, v); err != nil {
				failed = append(failed, "branch."+x.branch+"."+k+": "+err.Error())
			}
		}
	}
	if len(failed) > 0 {
		return fmt.Errorf("pushed, but not noted in the repository: %s", strings.Join(failed, "; "))
	}
	return nil
}

// trackingRef is the ref a fetch with specs puts origin's ref in, or ""
// when none does.
func trackingRef(specs []string, ref string) string {
	for _, spec := range specs {
		src, dst, ok := strings.Cut(strings.TrimPrefix(strings.TrimSpace(spec), "+"), ":")
		if !ok || dst == "" || strings.HasPrefix(src, "^") {
			continue
		}
		if !strings.Contains(src, "*") {
			if src == ref && strings.HasPrefix(dst, "refs/") {
				return dst
			}
			continue
		}
		sp, ss, _ := strings.Cut(src, "*")
		dp, ds, ok := strings.Cut(dst, "*")
		if !ok || !strings.HasPrefix(ref, sp) || !strings.HasSuffix(ref, ss) || len(ref) < len(sp)+len(ss) || !strings.HasPrefix(dp, "refs/") {
			continue
		}
		return dp + ref[len(sp):len(ref)-len(ss)] + ds
	}
	return ""
}

// pushed is a branch, and the commit of it pushed.
type pushed struct{ branch, sha string }

// githubURL is the repository's on github.com, to push to over ssh or
// https.
func githubURL(repo string, ssh bool) string {
	if ssh {
		return "git@github.com:" + repo + ".git"
	}
	return "https://github.com/" + repo + ".git"
}

// pushFrom pushes each commit to its branch at target, from an empty bare
// repository of the connector's own whose objects are borrowed from the
// main checkout's. Its config is its own and the machine's, never what
// the agent can write; target, as that config rewrites it, must still be
// repo on GitHub.
func (g safeGit) pushFrom(ctx context.Context, target, repo string, push []pushed) error {
	tmp, env, err := g.borrow(ctx)
	if err != nil {
		return err
	}
	defer os.RemoveAll(tmp)
	// A remote of its own, so that where its pushes go, as the machine's
	// config rewrites them (pushInsteadOf too), is what is looked at.
	if _, err := g.runEnv(ctx, env, tmp, "remote", "add", "github", target); err != nil {
		return fmt.Errorf("git remote add: %w", err)
	}
	urls, err := g.runEnv(ctx, env, tmp, "remote", "get-url", "--push", "--all", "github")
	if err != nil {
		return fmt.Errorf("where to push: %w", err)
	}
	for _, e := range strings.Split(strings.TrimSpace(string(urls)), "\n") {
		if e = strings.TrimSpace(e); e == target {
			continue
		}
		if r, ok := githubRepo(e); !ok || !strings.EqualFold(r, repo) {
			return fmt.Errorf("git's config sends a push to %s elsewhere: push it from the machine", target)
		}
	}
	// Every branch or none: GitHub is then as Published says.
	args := []string{"push", "--quiet", "--atomic", "github"}
	for _, x := range push {
		args = append(args, x.sha+":refs/heads/"+x.branch)
	}
	if _, err := g.runEnv(ctx, env, tmp, args...); err != nil {
		var said *gitError
		if errors.As(err, &said) && privateEmail(said.stderr) {
			err = errPrivateEmail
		}
		return fmt.Errorf("git push: %w", err)
	}
	return nil
}

// borrow makes an empty bare repository of the connector's own whose
// objects are borrowed from the main checkout's, and is its folder, for
// the caller to remove, and the environment that pins git to it. git run
// there reads the commits, and none of the config the agent can write.
func (g safeGit) borrow(ctx context.Context) (tmp string, env []string, err error) {
	if tmp, err = os.MkdirTemp("", "nerdr-mobile-push-"); err != nil {
		return "", nil, err
	}
	env = []string{"GIT_DIR=" + tmp}
	if _, err = g.runEnv(ctx, env, tmp, "init", "--quiet", "--bare", tmp); err != nil {
		err = fmt.Errorf("git init: %w", err)
	}
	var objects string
	if err == nil {
		objects, err = filepath.Abs(filepath.Join(g.common, "objects"))
	}
	if err == nil {
		err = os.WriteFile(filepath.Join(tmp, "objects", "info", "alternates"), []byte(objects+"\n"), 0o644)
	}
	if err != nil {
		_ = os.RemoveAll(tmp)
		return "", nil, err
	}
	return tmp, env, nil
}

// create makes the repository on GitHub, empty, and is its owner/name.
func (m Maker) create(ctx context.Context, gh string, p Publish) (string, error) {
	if strings.HasPrefix(p.Name, "-") {
		// gh would take it as an option.
		return "", fmt.Errorf("a repository's name does not start with '-': %q", p.Name)
	}
	args := []string{"repo", "create", p.Name, "--" + p.GitHub}
	if d := firstLine(p.Description); d != "" {
		args = append(args, "--description", d)
	}
	said, err := ghRun(ctx, gh, args...)
	if err != nil {
		return "", fmt.Errorf("gh repo create: %w", err)
	}
	repo, ok := githubRepo(lastURL(said))
	if !ok {
		return "", fmt.Errorf("gh repo create did not say the repository's URL: %q", strings.TrimSpace(string(said)))
	}
	return repo, nil
}

// ghRun runs gh away from any repository, so that it reads none's config.
func ghRun(ctx context.Context, gh string, args ...string) ([]byte, error) {
	return run(ctx, os.TempDir(), gh, args...)
}

func lastURL(out []byte) string {
	u := ""
	for _, l := range strings.Split(string(out), "\n") {
		if l = strings.TrimSpace(l); strings.HasPrefix(l, "https://") {
			u = l
		}
	}
	return u
}

var (
	errNoOrigin = errors.New("no origin")
	ownerName   = regexp.MustCompile(`^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$`)
	scpGitHub   = regexp.MustCompile(`^[A-Za-z0-9._-]+@github\.com:(.+)$`)
)

// githubRepo is the owner/name of a repository on github.com that u
// names, as https, ssh or scp-like; ok false for any other place.
// Credentials in u are left out.
func githubRepo(u string) (repo string, ok bool) {
	var p string
	if m := scpGitHub.FindStringSubmatch(u); m != nil {
		p = m[1]
	} else {
		pu, err := url.Parse(u)
		if err != nil || (pu.Scheme != "https" && pu.Scheme != "ssh") || !strings.EqualFold(pu.Hostname(), "github.com") ||
			pu.Port() != "" || pu.RawQuery != "" || pu.Fragment != "" {
			return "", false
		}
		p = strings.TrimPrefix(pu.Path, "/")
	}
	p = strings.TrimSuffix(strings.TrimSuffix(p, "/"), ".git")
	if !ownerName.MatchString(p) {
		return "", false
	}
	return p, true
}

// safeGit runs git in one repository's main checkout, and its worktrees,
// as Publish says.
type safeGit struct {
	git, path, common string
	testRemote        bool
}

func (m Maker) safeGit(path string) safeGit {
	git := m.Git
	if git == "" {
		git = find("git")
	}
	return safeGit{git: git, path: path, common: filepath.Join(path, ".git"), testRemote: m.testRemote != ""}
}

// checkMain says whether path is a main checkout: .git a folder of its
// own, not a file or link that could point anywhere.
func (g safeGit) checkMain() error {
	st, err := os.Lstat(g.common)
	if err != nil || !st.IsDir() {
		return fmt.Errorf("%s is not a repository's main checkout", g.path)
	}
	return nil
}

// env is the main checkout's.
func (g safeGit) env() []string {
	return []string{"GIT_DIR=" + g.common, "GIT_COMMON_DIR=" + g.common, "GIT_WORK_TREE=" + g.path}
}

func (g safeGit) run(ctx context.Context, args ...string) ([]byte, error) {
	return g.runEnv(ctx, g.env(), g.path, args...)
}

// runEnv runs git with the directories env pins, hooks and fsmonitor off,
// and no transport but ssh and https.
func (g safeGit) runEnv(ctx context.Context, env []string, dir string, args ...string) ([]byte, error) {
	return g.runIn(ctx, "", env, dir, args...)
}

// runIn is runEnv with stdin for git to read.
func (g safeGit) runIn(ctx context.Context, stdin string, env []string, dir string, args ...string) ([]byte, error) {
	cfg := []string{
		"-c", "core.hooksPath=" + os.DevNull,
		"-c", "core.fsmonitor=false",
		"-c", "core.askPass=" + os.DevNull,
		"-c", "protocol.allow=never",
		"-c", "protocol.https.allow=always",
		"-c", "protocol.ssh.allow=always",
	}
	if g.testRemote {
		cfg = append(cfg, "-c", "protocol.file.allow=always")
	}
	cmd := exec.CommandContext(ctx, g.git, append(cfg, args...)...)
	cmd.Stdin = strings.NewReader(stdin)
	cmd.Dir = dir
	cmd.Env = append(append(cleanEnv(), env...), "GIT_TERMINAL_PROMPT=0", "GIT_PROTOCOL_FROM_USER=0", "GIT_EDITOR=true",
		// No object is fetched from a promisor remote the repository's
		// config names.
		"GIT_NO_LAZY_FETCH=1")
	var stderr strings.Builder
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		if msg := strings.TrimSpace(stderr.String()); msg != "" {
			l, _, _ := strings.Cut(msg, "\n")
			return out, &gitError{l, msg}
		}
		return out, err
	}
	return out, nil
}

// gitError is a git that failed: the first line it wrote on stderr, and
// all of it.
type gitError struct{ line, stderr string }

func (e *gitError) Error() string { return e.line }

// cleanEnv is the connector's environment without git's own directory
// variables, which the calls set.
func cleanEnv() []string {
	var env []string
	for _, kv := range os.Environ() {
		k, _, _ := strings.Cut(kv, "=")
		switch k {
		case "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
			"GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE", "GIT_CEILING_DIRECTORIES":
			continue
		}
		env = append(env, kv)
	}
	return env
}

// dangerous says whether a setting in the repository's own config (local
// or worktree), which an agent can write, names a program git or its
// helpers would run, or sends it elsewhere.
func dangerous(key string) bool {
	k := strings.ToLower(key)
	for _, pre := range []string{"credential.", "url.", "include.", "includeif.", "filter.", "gpg.", "uploadpack.", "protocol."} {
		if strings.HasPrefix(k, pre) {
			return true
		}
	}
	switch k {
	case "core.sshcommand", "core.askpass", "core.gitproxy", "core.alternaterefscommand", "core.worktree", "ssh.variant":
		return true
	}
	parts := strings.Split(k, ".")
	if len(parts) >= 3 {
		sec, last := parts[0], parts[len(parts)-1]
		switch {
		case sec == "remote" && (last == "receivepack" || last == "uploadpack" || last == "vcs" || last == "proxy"):
			return true
		case sec == "diff" && (last == "command" || last == "textconv"):
			return true
		case sec == "merge" && last == "driver":
			return true
		}
	}
	return false
}

// checkConfig refuses a repository whose own config, as env pins it, has
// a dangerous setting.
func (g safeGit) checkConfig(ctx context.Context, env []string) error {
	out, err := g.runEnv(ctx, env, g.path, "config", "--list", "--name-only", "--show-scope")
	if err != nil {
		return fmt.Errorf("reading %s's git config: %w", g.path, err)
	}
	for _, l := range strings.Split(string(out), "\n") {
		scope, key, ok := strings.Cut(l, "\t")
		if ok && (scope == "local" || scope == "worktree") && dangerous(key) {
			return fmt.Errorf("the repository's own config sets %s, which could run a program; "+
				"the phone does not push such a repository: push it from the machine", key)
		}
	}
	return nil
}

// safeName says whether name can be a branch given to git: one git
// takes as a branch's name, not starting with a dash that would make it
// an option.
func (g safeGit) safeName(ctx context.Context, name string) bool {
	if name == "" || strings.HasPrefix(name, "-") {
		return false
	}
	_, err := g.run(ctx, "check-ref-format", "--branch", name)
	return err == nil
}

// branch says whether the repository has the local branch name.
func (g safeGit) branch(ctx context.Context, name string) bool {
	if !g.safeName(ctx, name) {
		return false
	}
	_, err := g.run(ctx, "rev-parse", "--verify", "--quiet", "--end-of-options", "refs/heads/"+name)
	return err == nil
}

// base is the branch branch is pushed after and its pull request goes
// into, as nerdr's DetectBase finds it: the branch it was stacked on,
// else origin's default, else main or master. Never the main checkout's
// HEAD, which can be any branch.
func (g safeGit) base(ctx context.Context, branch string) string {
	if branch != "" {
		if out, err := g.run(ctx, "config", "--get", "branch."+branch+".nerdrBase"); err == nil {
			if b := strings.TrimSpace(string(out)); b != branch && g.branch(ctx, b) {
				return b
			}
		}
	}
	var refs []string
	if out, err := g.run(ctx, "symbolic-ref", "--short", "-q", "refs/remotes/origin/HEAD"); err == nil {
		if d, ok := strings.CutPrefix(strings.TrimSpace(string(out)), "origin/"); ok {
			refs = append(refs, d)
		}
	}
	for _, b := range append(refs, "main", "master") {
		if b != branch && g.branch(ctx, b) {
			return b
		}
	}
	return ""
}

// originRepo is the owner/name of origin on GitHub, and whether it is
// reached over ssh: every URL it is fetched from and pushed to must be
// that one repository on github.com. errNoOrigin when there is no origin.
// It only says which repository: the push goes to its URL, not origin's.
func (g safeGit) originRepo(ctx context.Context) (repo string, ssh bool, err error) {
	var urls []string
	for _, key := range []string{"remote.origin.url", "remote.origin.pushurl"} {
		out, err := g.run(ctx, "config", "--get-all", key)
		if err != nil {
			// git config ends with 1, and says nothing, for a key that is
			// not set. Anything else is a config that could not be read,
			// which does not say there is no origin.
			var ee *exec.ExitError
			if errors.As(err, &ee) && ee.ExitCode() == 1 {
				continue
			}
			return "", false, fmt.Errorf("reading origin from %s's git config: %w", g.path, err)
		}
		for _, u := range strings.Split(strings.TrimSpace(string(out)), "\n") {
			if u = strings.TrimSpace(u); u != "" {
				urls = append(urls, u)
			}
		}
	}
	if len(urls) == 0 {
		return "", false, errNoOrigin
	}
	for _, u := range urls {
		r, ok := githubRepo(u)
		if !ok {
			return "", false, errors.New("origin is not on github.com, or pushes elsewhere too: push it from the machine")
		}
		if repo != "" && !strings.EqualFold(r, repo) {
			return "", false, fmt.Errorf("origin names two repositories on GitHub, %s and %s: push it from the machine", repo, r)
		}
		repo = r
	}
	ssh = !strings.HasPrefix(urls[0], "https://")
	return repo, ssh, nil
}

// worktree is the work tree and git directory of the worktree that has
// branch checked out, as the main checkout's .git/worktrees says it, not
// as the worktree's own .git file does.
func (g safeGit) worktree(branch string) (wt worktreeDirs, ok bool) {
	if head, err := os.ReadFile(filepath.Join(g.common, "HEAD")); err == nil &&
		strings.TrimSpace(string(head)) == "ref: refs/heads/"+branch {
		return worktreeDirs{admin: g.common, work: g.path}, true
	}
	entries, err := os.ReadDir(filepath.Join(g.common, "worktrees"))
	if err != nil {
		return wt, false
	}
	for _, e := range entries {
		admin := filepath.Join(g.common, "worktrees", e.Name())
		head, err := os.ReadFile(filepath.Join(admin, "HEAD"))
		if err != nil || strings.TrimSpace(string(head)) != "ref: refs/heads/"+branch {
			continue
		}
		gitdir, err := os.ReadFile(filepath.Join(admin, "gitdir"))
		if err != nil {
			continue
		}
		work := filepath.Dir(strings.TrimSpace(string(gitdir)))
		if !filepath.IsAbs(work) {
			continue
		}
		return worktreeDirs{admin: admin, work: work}, true
	}
	return wt, false
}

type worktreeDirs struct{ admin, work string }

// uncommitted counts the files in wt with changes not committed: staged,
// changed in the work tree, or new and not ignored. It does not run git
// status, which refreshes the index through any filter the config has:
// only what compares the index with stat data and trees, and lists files.
// A file only touched may be counted.
func (g safeGit) uncommitted(ctx context.Context, wt worktreeDirs) (int, error) {
	env := []string{"GIT_DIR=" + wt.admin, "GIT_COMMON_DIR=" + g.common, "GIT_WORK_TREE=" + wt.work}
	if err := g.checkConfig(ctx, env); err != nil {
		return 0, err
	}
	files := map[string]bool{}
	for _, args := range [][]string{
		{"diff-index", "--cached", "--name-only", "-z", "-M", "--ignore-submodules=dirty", "HEAD", "--"},
		{"diff-files", "--name-only", "-z", "--ignore-submodules=dirty", "--"},
		{"ls-files", "--others", "--exclude-standard", "-z", "--"},
	} {
		out, err := g.runEnv(ctx, env, wt.work, args...)
		if err != nil {
			return 0, fmt.Errorf("could not tell what is not committed in %s: %w", wt.work, err)
		}
		for _, f := range strings.Split(string(out), "\x00") {
			if f != "" {
				files[f] = true
			}
		}
	}
	return len(files), nil
}

// prText is a pull request's title and body: of the one commit head
// has over base, or the branch's name and a line for each.
//
// It runs long after checkConfig, and the agent can have written the
// repository's config since: log.showSignature with gpg.program would
// have git log run a program. So the commits are read from a repository
// of the connector's own that borrows the objects, as they are pushed.
func (g safeGit) prText(ctx context.Context, base, head, branch string) (title, body string) {
	var out []byte
	tmp, env, err := g.borrow(ctx)
	if err == nil {
		defer os.RemoveAll(tmp)
		out, err = g.runEnv(ctx, env, tmp, "log", "--no-show-signature", "--reverse", "--format=%s%x00%b%x01", "--end-of-options", base+".."+head)
	}
	var subjects, bodies []string
	if err == nil {
		for _, c := range strings.Split(string(out), "\x01") {
			s, b, ok := strings.Cut(strings.TrimSpace(c), "\x00")
			if ok && strings.TrimSpace(s) != "" {
				subjects, bodies = append(subjects, strings.TrimSpace(s)), append(bodies, strings.TrimSpace(b))
			}
		}
	}
	switch len(subjects) {
	case 0:
		return branch, ""
	case 1:
		return subjects[0], bodies[0]
	}
	for _, s := range subjects {
		body += "- " + s + "\n"
	}
	return branch, body
}
