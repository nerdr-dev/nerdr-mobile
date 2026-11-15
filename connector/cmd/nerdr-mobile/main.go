// nerdr-mobile is the connector of nerdr's mobile app: it runs on the
// machine nerdr runs on, and brings the app what nerdr's API gives.
//
//	nerdr-mobile serve [--nerdr PATH] [FOLDER...]
//
// serve speaks the app's protocol (docs/protocol.md) on standard input and
// output, so the app reaches it with `ssh HOST nerdr-mobile serve`.
package main

import (
	"context"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"

	"github.com/nerdr-dev/nerdr-mobile/connector/internal/nerdrapi"
	"github.com/nerdr-dev/nerdr-mobile/connector/internal/serve"
)

var version = "dev"

func main() {
	if len(os.Args) < 2 || os.Args[1] != "serve" {
		fmt.Fprintln(os.Stderr, "usage: nerdr-mobile serve [--nerdr PATH] [FOLDER...]")
		os.Exit(2)
	}
	fs := flag.NewFlagSet("serve", flag.ExitOnError)
	nerdr := fs.String("nerdr", "nerdr", "the nerdr program, when it is not on the PATH")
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
	err := serve.Run(ctx, serve.Config{
		Version: version,
		Folders: folders,
		Dial: func(ctx context.Context, folder string) (*nerdrapi.Client, error) {
			return nerdrapi.Start(exec.CommandContext(ctx, *nerdr, "api", folder))
		},
	}, os.Stdin, os.Stdout)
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
