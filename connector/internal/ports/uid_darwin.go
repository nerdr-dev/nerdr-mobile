package ports

import "os"

func uidNow() int { return os.Getuid() }
