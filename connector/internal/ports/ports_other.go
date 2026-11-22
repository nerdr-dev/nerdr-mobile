//go:build !linux && !darwin

package ports

import (
	"context"
	"errors"
)

func listeners(context.Context) ([]listener, error) {
	return nil, errors.New("finding the ports is done on Linux and macOS only")
}

func describe(context.Context, int) (string, string, string) { return "", "", "" }
