//go:build !darwin

package qbtrial

import "context"

func enginePath() (string, error)                             { return "", errEngine }
func directoryIdentity(string) (string, error)                { return "", errEngine }
func singleLink(string) bool                                  { return false }
func (*Reservation) launch(context.Context) (*session, error) { return nil, errEngine }
