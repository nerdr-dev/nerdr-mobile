// nerdr-mobile is the connector of nerdr's mobile app: it runs on the
// machine nerdr runs on, and brings the app what nerdr's API gives.
//
//	nerdr-mobile serve [--nerdr PATH] [FOLDER...]
//	nerdr-mobile watch [--nerdr PATH] [--relay URL] [--delay 5s] [FOLDER...]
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
	"flag"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/follow"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/nerdrapi"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/push"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/serve"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/watch"
)

var version = "dev"

const usage = `usage: nerdr-mobile serve [--nerdr PATH] [FOLDER...]
       nerdr-mobile watch [--nerdr PATH] [--relay URL] [--delay 5s] [FOLDER...]`

func main() {
	if len(os.Args) < 2 || (os.Args[1] != "serve" && os.Args[1] != "watch") {
		fmt.Fprintln(os.Stderr, usage)
		os.Exit(2)
	}
	fs := flag.NewFlagSet(os.Args[1], flag.ExitOnError)
	nerdr := fs.String("nerdr", "nerdr", "the nerdr program, when it is not on the PATH")
	delay, relay := new(time.Duration), new(string)
	if os.Args[1] == "watch" {
		relay = fs.String("relay", "", "the relay that sends the notifications on, as in http://127.0.0.1:8787; without it they are printed")
		delay = fs.Duration("delay", 5*time.Second, "how long an agent must have needed you before it is said")
	}
	_ = fs.Parse(os.Args[2:])
	args := fs.Args()
	if len(args) == 0 {
		args = []string{"~"}
	}
	var folders []string
	for _, a := range args {
		f, err := expand(a)
		if err != nil {
			fmt.Fprintln(os.Stderr, "nerdr-mobile:", err)
			os.Exit(1)
		}
		folders = append(folders, f)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	defer stop()
	cfg := follow.Config{
		Folders: folders,
		Dial: func(ctx context.Context, folder string) (*nerdrapi.Client, error) {
			return nerdrapi.Start(exec.CommandContext(ctx, *nerdr, "api", folder))
		},
	}
	logf := func(format string, args ...any) {
		fmt.Fprintf(os.Stderr, "nerdr-mobile: "+format+"\n", args...)
	}
	dir, err := push.DefaultDir()
	devices := push.Devices{Dir: dir}
	switch {
	case err != nil:
	case os.Args[1] == "serve":
		err = serve.Run(ctx, serve.Config{Version: version, Config: cfg, Push: &devices}, os.Stdin, os.Stdout)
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
		err = watch.Run(ctx, watch.Config{Config: cfg, Delay: *delay, Notify: notify, Log: logf})
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "nerdr-mobile:", err)
		os.Exit(1)
	}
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
