// Package newrepo makes a new repository in a folder nerdr runs in, so a
// tab can be made in it at once: a git repository with a first commit,
// and, if asked, a repository on GitHub it is pushed to, made with gh.
//
// nerdr finds the repositories right under its folder each time it is
// asked, so one made here is among them from then on.
package newrepo

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

// Request is a repository to make.
type Request struct {
	// Folder is nerdr's folder, which the repository is made in.
	Folder string
	// Name is the repository's, and its folder's.
	Name string
	// GitHub is "private" or "public" for a repository on GitHub too, ""
	// for none.
	GitHub string
	// Description goes in the README, and on GitHub.
	Description string
}

// Made is the repository made.
type Made struct {
	Name string `json:"name"`
	Path string `json:"path"`
	// URL is the repository's on GitHub, when one was made.
	URL string `json:"url,omitempty"`
	// GitHubError says why no repository was made on GitHub, or it was
	// not pushed to, when one was asked for. The repository on the
	// machine is made all the same.
	GitHubError string `json:"github_error,omitempty"`
	// GitHubErrorCode is "private_email" when GitHub refused the commit
	// for an address the user keeps private, as it will again; else "".
	GitHubErrorCode string `json:"github_error_code,omitempty"`
	// Email is the noreply address the repository was set to commit with,
	// as GitHub refused the user's own; "" when it did not.
	Email string `json:"email,omitempty"`
	// EmailError says why the repository could not be set to commit with
	// that address, when only its first commit has it.
	EmailError string `json:"email_error,omitempty"`
}

// Maker makes repositories with git, and gh for GitHub.
type Maker struct {
	// Git and GH are the programs; "" looks for them.
	Git, GH string
	// testRemote is where the tests' pushes go, a folder, in the place of
	// GitHub; and transports allow it.
	testRemote string
	// testWaits are the tests' waits between tries of a push.
	testWaits []time.Duration
}

var nameOK = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$`)

// Make makes the repository r asks for.
func (m Maker) Make(ctx context.Context, r Request) (Made, error) {
	switch {
	case !nameOK.MatchString(r.Name) || strings.HasSuffix(r.Name, ".git"):
		return Made{}, errors.New("a repository's name is letters, digits, '.', '-' and '_', and does not start with '.' or '-'")
	case r.GitHub != "" && r.GitHub != "private" && r.GitHub != "public":
		return Made{}, errors.New(`github is "private", "public" or left out`)
	case !filepath.IsAbs(r.Folder):
		return Made{}, errors.New("say which folder to make the repository in")
	}
	if st, err := os.Stat(r.Folder); err != nil || !st.IsDir() {
		return Made{}, fmt.Errorf("there is no folder %s", r.Folder)
	}
	if _, err := os.Stat(filepath.Join(r.Folder, ".git")); err == nil {
		// nerdr started in a repository: one made in it would be inside.
		return Made{}, fmt.Errorf("%s is a repository itself: nerdr finds new ones only in a folder of repositories", r.Folder)
	}
	path := filepath.Join(r.Folder, r.Name)
	if _, err := os.Lstat(path); err == nil {
		return Made{}, fmt.Errorf("%s is there already", path)
	}
	c, err := m.build(ctx, path, r)
	if err != nil {
		return Made{}, err
	}
	made := Made{Name: r.Name, Path: path}
	if c, err = m.safeGit(path).asHere(ctx, c); err != nil {
		// Its commit may have an address not meant for it: not pushed.
		err = fmt.Errorf("whose address its first commit is to have could not be made sure of: %w", err)
		if r.GitHub == "" {
			return Made{}, fmt.Errorf("%s is made, but %w", path, err)
		}
		made.GitHubError = err.Error()
		return made, nil
	}
	if r.GitHub != "" {
		m.github(ctx, &made, r, c)
	}
	return made, nil
}

const firstMessage = "First commit"

// build makes the repository in a folder of its own beside path, and
// moves it to path once it is whole. Nobody else knows of it until then: a
// failure takes away only what was made here, and what another has put at
// path by then is left alone. It is the repository's first commit.
func (m Maker) build(ctx context.Context, path string, r Request) (firstCommit, error) {
	// Hidden, and with no .git right in it: nerdr does not list it.
	tmp, err := os.MkdirTemp(r.Folder, ".nerdr-mobile-new-")
	if err != nil {
		return firstCommit{}, err
	}
	defer os.RemoveAll(tmp)
	repo := filepath.Join(tmp, r.Name)
	if err := os.Mkdir(repo, 0o755); err != nil {
		return firstCommit{}, err
	}
	c, err := m.first(ctx, repo, r)
	if err != nil {
		return firstCommit{}, err
	}
	// Refused when there is a folder or a file by now.
	if err := os.Rename(repo, path); err != nil {
		return firstCommit{}, fmt.Errorf("putting the repository in place: %w", err)
	}
	return c, nil
}

// asHere is the first commit c with the identity git has for the
// repository where it is now: the user's config can give one by the
// folder (includeIf), and c was made in another. It is made again when
// that is not the one c has, and main moved to it only from c.
func (g safeGit) asHere(ctx context.Context, c firstCommit) (firstCommit, error) {
	who := func(sha string) (string, error) {
		out, err := g.run(ctx, "log", "-1", "--no-show-signature", "--format=%an%n%ae%n%cn%n%ce", sha)
		return string(out), err
	}
	out, err := g.run(ctx, "commit-tree", "-m", firstMessage, c.tree)
	if err != nil {
		return c, fmt.Errorf("git commit-tree: %w", err)
	}
	sha := strings.TrimSpace(string(out))
	had, err := who(c.sha)
	if err != nil {
		return c, fmt.Errorf("git log: %w", err)
	}
	has, err := who(sha)
	if err != nil {
		return c, fmt.Errorf("git log: %w", err)
	}
	if had == has {
		return c, nil
	}
	if _, err := g.run(ctx, "update-ref", "--no-deref", "-m", "commit (initial): "+firstMessage, "refs/heads/main", sha, c.sha); err != nil {
		return c, fmt.Errorf("main has moved on: %w", err)
	}
	name, _, _ := strings.Cut(has, "\n")
	return firstCommit{sha: sha, tree: c.tree, name: name}, nil
}

// first makes path a repository on main, with a README as its first
// commit: a tab's branch is made from a commit. It is that commit. The
// index has the very README committed, whatever the user's filters would
// make of it, though one can run as the index is refreshed; no hook runs.
func (m Maker) first(ctx context.Context, path string, r Request) (firstCommit, error) {
	var c firstCommit
	readme := "# " + r.Name + "\n"
	if d := strings.TrimSpace(r.Description); d != "" {
		readme += "\n" + d + "\n"
	}
	if err := os.WriteFile(filepath.Join(path, "README.md"), []byte(readme), 0o644); err != nil {
		return c, err
	}
	g := m.safeGit(path)
	if _, err := g.runEnv(ctx, nil, path, "init", "--quiet"); err != nil {
		return c, fmt.Errorf("git init: %w", err)
	}
	git := func(stdin string, args ...string) (string, error) {
		out, err := g.runIn(ctx, stdin, g.env(), path, args...)
		if err != nil {
			return "", fmt.Errorf("git %s: %w", args[0], err)
		}
		return strings.TrimSpace(string(out)), nil
	}
	// As init -b main, which git before 2.28 does not know.
	if _, err := git("", "symbolic-ref", "HEAD", "refs/heads/main"); err != nil {
		return c, err
	}
	blob, err := git(readme, "hash-object", "-w", "--stdin")
	if err != nil {
		return c, err
	}
	if _, err = git("", "update-index", "--add", "--cacheinfo", "100644,"+blob+",README.md"); err != nil {
		return c, err
	}
	// The file's size and times too, or it counts as changed until git
	// status is run. It fails when a filter of the user's would have
	// changed the file, which then is changed.
	_, _ = git("", "update-index", "-q", "--refresh")
	if c.tree, err = git("100644 blob "+blob+"\tREADME.md\n", "mktree"); err != nil {
		return c, err
	}
	if c.sha, err = git("", "commit-tree", "-m", firstMessage, c.tree); err != nil {
		return c, err
	}
	if c.name, err = git("", "log", "-1", "--no-show-signature", "--format=%an", c.sha); err != nil {
		return c, err
	}
	// The old value "" is for a ref that is not there.
	_, err = git("", "update-ref", "--no-deref", "-m", "commit (initial): "+firstMessage, "refs/heads/main", c.sha, "")
	return c, err
}

// github makes the repository on GitHub with gh, as origin, and pushes
// c, its first commit and nothing else, to main there. It notes in made
// the repository's URL, or why it is not there. Refused for the user's
// private email address, c is made again with their noreply one.
func (m Maker) github(ctx context.Context, made *Made, r Request, c firstCommit) {
	// CheckTo with no To: to a repository made now, and none an origin
	// another added names.
	pub := Publish{Path: made.Path, Name: r.Name, GitHub: r.GitHub, Description: r.Description,
		CheckTo: true, only: pushed{"main", c.sha}}
	p, err := m.Publish(ctx, pub)
	made.URL = p.URL
	if errors.Is(err, errPrivateEmail) {
		if again, nerr := m.noreply(ctx, made.Path, c); nerr != nil {
			err = fmt.Errorf("%w; it could not be done here: %w", err, nerr)
		} else {
			if again.notSet == nil {
				made.Email = again.email
			} else {
				made.EmailError = fmt.Sprintf("The first commit has your noreply address on GitHub, %s, but the repository could not be set to commit with it: %v. "+
					"Have git commit with it there, or GitHub refuses the next commits.", again.email, again.notSet)
			}
			// That commit, to the repository just made, and no other.
			pub.only.sha = again.sha
			pub.To = strings.TrimPrefix(p.URL, "https://github.com/")
			_, err = m.Publish(ctx, pub)
		}
	}
	if err != nil {
		made.GitHubError = err.Error()
		if errors.Is(err, errPrivateEmail) {
			made.GitHubErrorCode = "private_email"
		}
	}
}

func firstLine(s string) string {
	l, _, _ := strings.Cut(s, "\n")
	return strings.TrimSpace(l)
}

// run runs program in dir, and is its output, or an error with the first
// line it wrote on stderr.
func run(ctx context.Context, dir, program string, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, program, args...)
	cmd.Dir = dir
	// No program may wait for a password or an editor nobody sees.
	cmd.Env = append(os.Environ(), "GIT_TERMINAL_PROMPT=0", "GH_PROMPT_DISABLED=1", "GIT_EDITOR=true")
	var stderr strings.Builder
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		if msg := strings.TrimSpace(stderr.String()); msg != "" {
			l, _, _ := strings.Cut(msg, "\n")
			return out, errors.New(l)
		}
		return out, err
	}
	return out, nil
}

// find is where program is: SSH runs commands without the login shell's
// PATH, so the usual places are looked in too.
func find(program string) string {
	if _, err := exec.LookPath(program); err == nil {
		return program
	}
	dirs := []string{"/usr/local/bin", "/opt/homebrew/bin", "/home/linuxbrew/.linuxbrew/bin"}
	if home, err := os.UserHomeDir(); err == nil {
		dirs = append([]string{filepath.Join(home, ".local", "bin"), filepath.Join(home, "bin")}, dirs...)
	}
	for _, d := range dirs {
		p := filepath.Join(d, program)
		if st, err := os.Stat(p); err == nil && st.Mode().IsRegular() && st.Mode()&0o111 != 0 {
			return p
		}
	}
	return program
}
