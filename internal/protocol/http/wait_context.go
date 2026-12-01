package http

import "context"

// WaitContext lets a delegating protocol stop its waiter on pause without
// consuming the next run's completion or leaving a goroutine behind.
func (f *Fetcher) WaitContext(ctx context.Context) error {
	select {
	case err := <-f.doneCh:
		// A delegating protocol can capture quiescence before this child starts.
		// Join the actual writers before publishing a completed child result.
		if joinErr := f.CaptureRunQuiescence()(ctx); joinErr != nil {
			return joinErr
		}
		return err
	case <-ctx.Done():
		return ctx.Err()
	}
}
