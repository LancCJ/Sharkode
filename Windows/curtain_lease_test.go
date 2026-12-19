package main

import (
	"encoding/json"
	"testing"
	"testing/synctest"
	"time"
)

func TestPrivacyLeaseWindowAndBackground(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := newHost(&testDesktop{})
		lease := uuid()
		stop := make(chan struct{})
		h.privacy.allowed = true
		h.privacy.stop = stop
		h.privacy.lease = lease
		renew := func() bool {
			raw, _ := json.Marshal(object{"_0": h.instance, "_1": lease, "_2": "renew"})
			return h.handle(map[string]json.RawMessage{"privacyScreen": raw})["state"] != nil
		}
		if !renew() {
			t.Fatal("initial lease")
		}
		// A missed three-second tick while changing windows must not lose the lease.
		for i := 0; i < 5; i++ {
			time.Sleep(6 * time.Second)
			if !renew() {
				t.Fatal("live lease expired", i)
			}
		}
		time.Sleep(9*time.Second - time.Millisecond)
		synctest.Wait()
		if !h.privacySettings().Active {
			t.Fatal("expired before deadline")
		}
		time.Sleep(time.Millisecond)
		synctest.Wait()
		if h.privacySettings().Active || renew() {
			t.Fatal("late renewal reopened expired curtain")
		}
		select {
		case <-stop:
		default:
			t.Fatal("local curtain not released")
		}
	})
}
