//go:build !darwin || !cgo

package netdisk

func NewPlatformSecretStore(string) SecretStore {
	return nil
}
