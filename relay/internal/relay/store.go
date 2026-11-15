package relay

import (
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"sync"
)

// FileStore is a Store in one JSON file, written whole at each change.
// It does for a relay with a few connectors; one with sign-in wants a
// database behind the same interface.
type FileStore struct {
	path string

	mu sync.Mutex
	// devices are each connector's, by ID.
	devices map[string]map[string]Device
}

// maxConnectors is how many connectors a FileStore holds devices for.
const maxConnectors = 10000

// OpenFileStore reads the store in the file at path, or starts an empty
// one if there is none.
func OpenFileStore(path string) (*FileStore, error) {
	s := &FileStore{path: path, devices: map[string]map[string]Device{}}
	data, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return s, nil
	}
	if err != nil {
		return nil, err
	}
	return s, json.Unmarshal(data, &s.devices)
}

func (s *FileStore) save() error {
	data, err := json.Marshal(s.devices)
	if err != nil {
		return err
	}
	tmp := s.path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, s.path)
}

func (s *FileStore) Put(connector string, d Device) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	of := s.devices[connector]
	if of[d.ID] == d {
		return nil
	}
	if _, has := of[d.ID]; !has && (len(of) >= maxDevices || of == nil && len(s.devices) >= maxConnectors) {
		return ErrFull
	}
	if of == nil {
		of = map[string]Device{}
		s.devices[connector] = of
	}
	of[d.ID] = d
	return s.save()
}

func (s *FileStore) Delete(connector, id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	of := s.devices[connector]
	if _, has := of[id]; !has {
		return nil
	}
	delete(of, id)
	if len(of) == 0 {
		delete(s.devices, connector)
	}
	return s.save()
}

func (s *FileStore) Get(connector string, ids []string) (map[string]Device, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := map[string]Device{}
	for _, id := range ids {
		if d, ok := s.devices[connector][id]; ok {
			out[id] = d
		}
	}
	return out, nil
}
