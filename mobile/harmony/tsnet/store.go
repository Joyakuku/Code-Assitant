package main

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"tailscale.com/ipn"
)

// The application key is stored by OHOS Asset Store. Never persist plaintext node keys.
type vault struct {
	mu   sync.Mutex
	path string
	box  cipher.AEAD
	data map[ipn.StateKey][]byte
}

func openVault(path string, key []byte) (*vault, error) {
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	box, err := cipher.NewGCMWithRandomNonce(block)
	if err != nil {
		return nil, err
	}
	v := &vault{path: path, box: box, data: make(map[ipn.StateKey][]byte)}
	raw, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return v, nil
	}
	if err != nil {
		return nil, err
	}
	plain, err := box.Open(nil, nil, raw, nil)
	if err != nil {
		return nil, err
	}
	if json.Unmarshal(plain, &v.data) != nil || v.data == nil {
		return nil, errors.New("invalid vault")
	}
	return v, nil
}
func (v *vault) ReadState(k ipn.StateKey) ([]byte, error) {
	v.mu.Lock()
	defer v.mu.Unlock()
	b, ok := v.data[k]
	if !ok {
		return nil, ipn.ErrStateNotExist
	}
	return bytes.Clone(b), nil
}
func (v *vault) WriteState(k ipn.StateKey, b []byte) error {
	v.mu.Lock()
	defer v.mu.Unlock()
	next := make(map[ipn.StateKey][]byte, len(v.data)+1)
	for name, val := range v.data {
		next[name] = val
	}
	if b == nil {
		delete(next, k)
	} else {
		next[k] = bytes.Clone(b)
	}
	raw, err := json.Marshal(next)
	if err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(v.path), ".node-*")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = f.Write(v.box.Seal(nil, nil, raw, nil))
	if err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if err = os.Rename(f.Name(), v.path); err != nil {
		return err
	}
	v.data = next
	return nil
}
