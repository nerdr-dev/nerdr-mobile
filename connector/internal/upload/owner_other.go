//go:build !unix

package upload

import "os"

func ownedByMe(os.FileInfo) bool { return true }
