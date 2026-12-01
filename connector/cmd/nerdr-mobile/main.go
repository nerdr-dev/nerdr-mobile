// nerdr-mobile is the connector of nerdr's mobile app: it runs on the
// machine nerdr runs on, and brings the app what nerdr's API gives.
//
//	nerdr-mobile serve [--nerdr PATH] [--servers FOLDER] [FOLDER...]
//	nerdr-mobile watch [--nerdr PATH] [--servers FOLDER] [--relay URL] [--delay 5s] [FOLDER...]
//	nerdr-mobile version
//
// With no FOLDER, every folder nerdr runs in is followed, as they come.
//
// With --servers, the machines in [[servers]] of nerdr's config are
// followed too, through `nerdr api --servers FOLDER`: nerdr must run in
// FOLDER here, and each server be reached over ssh without a password.
//
// serve speaks the app's protocol (docs/protocol.md) on standard input and
// output, so the app reaches it with `ssh HOST nerdr-mobile serve`.
//
// watch runs all the time, as a service, and says when an agent needs
// you, for the notifications on the phone.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/follow"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/nerdrapi"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/newrepo"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/push"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/serve"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/starter"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/upload"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/watch"
)

var version = "dev"

const usage = `usage: nerdr-mobile serve [--nerdr PATH] [--servers FOLDER] [FOLDER...]
       nerdr-mobile watch [--nerdr PATH] [--servers FOLDER] [--relay URL] [--delay 5s] [FOLDER...]
       nerdr-mobile version`

func main() {
	if len(os.Args) == 2 && (os.Args[1] == "version" || os.Args[1] == "--version") {
		fmt.Println("nerdr-mobile", version)
		return
	}
	if len(os.Args) < 2 || (os.Args[1] != "serve" && os.Args[1] != "watch") {
		fmt.Fprintln(os.Stderr, usage)
		os.Exit(2)
	}
	fs := flag.NewFlagSet(os.Args[1], flag.ExitOnError)
	nerdr := fs.String("nerdr", "nerdr", "the nerdr program, when it is not on the PATH")
	via := fs.String("servers", "", "reach the [[servers]] of nerdr's config too, through nerdr api --servers in this `FOLDER`, where nerdr runs")
	delay, relay := new(time.Duration), new(string)
	if os.Args[1] == "watch" {
		relay = fs.String("relay", "", "the relay that sends the notifications on, as in http://127.0.0.1:8787; without it they are printed")
		delay = fs.Duration("delay", 5*time.Second, "how long an agent must have needed you before it is said")
	}
	_ = fs.Parse(os.Args[2:])
	var folders []string
	for _, a := range fs.Args() {
		f, err := expand(a)
		if err != nil {
			fmt.Fprintln(os.Stderr, "nerdr-mobile:", err)
			os.Exit(1)
		}
		folders = append(folders, f)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	defer stop()
	program := findNerdr(*nerdr)
	cfg := follow.Config{
		Folders: folders,
		Dial: func(ctx context.Context, folder string) (*nerdrapi.Client, error) {
			return nerdrapi.Start(exec.CommandContext(ctx, program, "api", folder))
		},
	}
	if len(folders) == 0 {
		// With no folder named, every folder nerdr runs in is followed.
		cfg.Discover = func(ctx context.Context) ([]string, error) { return running(ctx, program) }
	}
	logf := func(format string, args ...any) {
		fmt.Fprintf(os.Stderr, "nerdr-mobile: "+format+"\n", args...)
	}
	cfg.Log = logf
	if *via != "" {
		folder, err := expand(*via)
		if err != nil {
			fmt.Fprintln(os.Stderr, "nerdr-mobile:", err)
			os.Exit(1)
		}
		if len(folders) > 0 && !slices.Contains(folders, folder) {
			// nerdr there is one of those shown too.
			cfg.Folders = append(cfg.Folders, folder)
		}
		cfg.Servers = func(ctx context.Context) (*nerdrapi.Client, error) {
			return nerdrapi.Start(exec.CommandContext(ctx, program, "api", "--servers", folder))
		}
	}
	dir, err := push.DefaultDir()
	devices := push.Devices{Dir: dir}
	var salt string
	if err == nil {
		salt, err = push.Salt(dir)
	}
	switch {
	case err != nil:
	case os.Args[1] == "serve":
		// Without a cache folder, files are not taken.
		uploads, _ := upload.Default()
		err = serve.Run(ctx, serve.Config{Version: version, Config: cfg, Push: &devices,
			Starter: starter.Nerdr{Program: program}, Repos: newrepo.Maker{}, Uploads: uploads, Salt: salt}, os.Stdin, os.Stdout)
	default:
		// Without a relay to send them to phones, the messages are
		// printed.
		out := json.NewEncoder(os.Stdout)
		notify := func(_ context.Context, m watch.Message) { _ = out.Encode(m) }
		if *relay != "" {
			var r *push.Relay
			if r, err = push.NewRelay(*relay, devices, logf); err != nil {
				break
			}
			notify = r.Send
		}
		err = watch.Run(ctx, watch.Config{Config: cfg, Delay: *delay, Notify: notify, Log: logf, Salt: salt})
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "nerdr-mobile:", err)
		os.Exit(1)
	}
}

// findNerdr is where the nerdr program is. SSH and services run without
// the login shell's PATH, so nerdr's usual place is looked in too.
func findNerdr(name string) string {
	if _, err := exec.LookPath(name); err == nil || name != "nerdr" {
		return name
	}
	if home, err := os.UserHomeDir(); err == nil {
		if path := filepath.Join(home, ".local", "bin", "nerdr"); executable(path) {
			return path
		}
	}
	return name
}

func executable(path string) bool {
	st, err := os.Stat(path)
	return err == nil && st.Mode().IsRegular() && st.Mode()&0o111 != 0
}

// running are the folders nerdr runs in now, as `nerdr list --json`
// says them.
func running(ctx context.Context, program string) ([]string, error) {
	cmd := exec.CommandContext(ctx, program, "list", "--json")
	var stderr strings.Builder
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		if msg, _, _ := strings.Cut(strings.TrimSpace(stderr.String()), "\n"); msg != "" {
			return nil, errors.New(msg)
		}
		return nil, err
	}
	var list []struct {
		Root    string `json:"root"`
		Running bool   `json:"running"`
	}
	if err := json.Unmarshal(out, &list); err != nil {
		return nil, fmt.Errorf("nerdr list --json: %w", err)
	}
	var folders []string
	for _, n := range list {
		if n.Running && n.Root != "" {
			folders = append(folders, n.Root)
		}
	}
	return folders, nil
}

// expand is path as an absolute one, with a leading ~ as the home folder.
func expand(path string) (string, error) {
	if path == "~" || strings.HasPrefix(path, "~/") {
		home, err := os.UserHomeDir()
		if err != nil {
			return "", err
		}
		path = filepath.Join(home, path[1:])
	}
	return filepath.Abs(path)
}
