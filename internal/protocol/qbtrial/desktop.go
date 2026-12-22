//go:build !qbtrial

package qbtrial

// A desktop task can only use a fresh session owned by its controller.
func openSession() (*session, error) { return nil, errScope }
