//go:build !darwin || !cgo || ios || iossimulator

package base

func readPlatformSOCKSSettings() systemSOCKSSettings { return systemSOCKSSettings{} }
