// Package push is the connector's part of the notifications: the devices
// that asked for them, and the sending of each message to the relay,
// which holds the keys to Google's and Apple's push services.
//
// `serve` writes the devices, as the app asks over the protocol; `watch`
// reads them and talks to the relay. They share one folder of files.
package push

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"unicode/utf8"
)

// Device is a phone that asked for notifications.
type Device struct {
	ID       string `json:"device"`
	Name     string `json:"name,omitempty"`
	Platform string `json:"platform"` // "android" or "ios"
	// Token is its push token. The app is never told it back.
	Token string `json:"token,omitempty"`
	// On says whether it is notified.
	On bool `json:"on"`
}

// Devices are the devices, kept in a file in Dir.
//
// The file is read, changed and written whole, with no lock: two apps
// registering at the same moment can lose one of the two changes, and
// the app that lost registers again when it next connects.
type Devices struct {
	Dir string
}

// DefaultDir is the folder the connector keeps its files in.
func DefaultDir() (string, error) {
	dir, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, "nerdr-mobile"), nil
}

func (ds Devices) path() string { return filepath.Join(ds.Dir, "devices.json") }

// List is every device, in the order they were registered.
func (ds Devices) List() ([]Device, error) {
	data, err := os.ReadFile(ds.path())
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var list []Device
	return list, json.Unmarshal(data, &list)
}

func (ds Devices) save(list []Device) error {
	data, err := json.MarshalIndent(list, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(ds.Dir, 0o700); err != nil {
		return err
	}
	tmp := fmt.Sprintf("%s.%d.tmp", ds.path(), os.Getpid())
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, ds.path())
}

var idRE = regexp.MustCompile(`^[0-9a-zA-Z_-]{1,64}$`)

// maxDevices is how many devices there can be; the relay has the same
// limit.
const maxDevices = 20

// Register adds d, or with the ID of a device already there, gives that
// one d's token, platform and name. A new device is on, and gets an ID
// if d has none. The device as registered is returned.
func (ds Devices) Register(d Device) (Device, error) {
	switch {
	case d.Platform != "android" && d.Platform != "ios":
		return d, errors.New("a device's platform is android or ios")
	case d.Token == "" || len(d.Token) > 4096:
		return d, errors.New("a device has a push token")
	case len(d.Name) > 100 || !utf8.ValidString(d.Name):
		return d, errors.New("a device's name is at most 100 bytes")
	case d.ID != "" && !idRE.MatchString(d.ID):
		return d, errors.New("a device's ID is 1 to 64 letters, digits, - and _")
	}
	list, err := ds.List()
	if err != nil {
		return d, err
	}
	d.On = true
	for i, old := range list {
		if old.ID == d.ID {
			d.On = old.On
			list[i] = d
			return d, ds.save(list)
		}
	}
	if len(list) >= maxDevices {
		return d, fmt.Errorf("there are %d devices already; unregister one first", len(list))
	}
	if d.ID == "" {
		b := make([]byte, 16)
		_, _ = rand.Read(b)
		d.ID = hex.EncodeToString(b)
	}
	return d, ds.save(append(list, d))
}

// change applies f to the device id and saves; f saying false removes it.
func (ds Devices) change(id string, f func(d *Device) bool) error {
	list, err := ds.List()
	if err != nil {
		return err
	}
	for i := range list {
		if list[i].ID == id {
			if !f(&list[i]) {
				list = append(list[:i], list[i+1:]...)
			}
			return ds.save(list)
		}
	}
	return fmt.Errorf("there is no device %q", id)
}

// Set turns the notifications of a device on or off.
func (ds Devices) Set(id string, on bool) error {
	return ds.change(id, func(d *Device) bool { d.On = on; return true })
}

// Unregister forgets a device.
func (ds Devices) Unregister(id string) error {
	return ds.change(id, func(*Device) bool { return false })
}
