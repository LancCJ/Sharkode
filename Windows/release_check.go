package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync/atomic"
	"time"
)

func localReleaseLabel() string {
	if releaseVersion == "" || releaseBuild == "" {
		return "dev"
	}
	return releaseVersion + " (" + releaseBuild + ")"
}

type desktopRelease struct {
	Available bool   `json:"available"`
	Version   string `json:"version"`
	Build     int    `json:"build"`
	URL       string `json:"url"`
	Packaged  bool   `json:"packaged"`
}

func publishedRelease(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	result, status := checkRelease(r.Context())
	if status != 200 {
		w.WriteHeader(status)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(result)
}
func checkRelease(parent context.Context) (desktopRelease, int) {
	ctx, cancel := context.WithTimeout(parent, 8*time.Second)
	defer cancel()
	site := configuredCloudEndpoint()
	req, _ := http.NewRequestWithContext(ctx, "GET", site+"/release.js", nil)
	res, e := http.DefaultClient.Do(req)
	if e != nil {
		return desktopRelease{}, 502
	}
	defer res.Body.Close()
	b, e := io.ReadAll(io.LimitReader(res.Body, 65537))
	if e != nil || res.StatusCode != 200 || len(b) > 65536 {
		return desktopRelease{}, 502
	}
	arch := winArch()
	m := regexp.MustCompile(`"(/downloads/([0-9]+(?:\.[0-9]+)+)-([0-9]+)/Sharkode-Windows-` + arch + `\.zip)"`).FindStringSubmatch(string(b))
	local, e := strconv.Atoi(releaseBuild)
	if len(m) != 4 || e != nil {
		return desktopRelease{}, 503
	}
	latest, e := strconv.Atoi(m[3])
	if e != nil {
		return desktopRelease{}, 502
	}
	return desktopRelease{latest > local, m[2], latest, site + m[1], packagedForUpdates()}, 200
}

var updating atomic.Bool
var updateExit = make(chan struct{}, 1)

func installRelease(w http.ResponseWriter, r *http.Request, addr string, stop func()) {
	if r.Host != addr || r.Header.Get("Origin") != "http://"+addr {
		w.WriteHeader(403)
		return
	}
	r.Body = http.MaxBytesReader(w, r.Body, 256)
	requested, e := strconv.Atoi(r.PostFormValue("build"))
	if e != nil || !updating.CompareAndSwap(false, true) {
		w.WriteHeader(409)
		return
	}
	handedOff := false
	defer func() {
		if !handedOff {
			updating.Store(false)
		}
	}()
	release, status := checkRelease(r.Context())
	if status != 200 || !release.Available || release.Packaged || release.Build != requested {
		w.WriteHeader(409)
		return
	}
	self, e := os.Executable()
	if e != nil || !strings.EqualFold(filepath.Base(self), executableName()) {
		w.WriteHeader(422)
		return
	}
	dir := filepath.Dir(self)
	stage, e := os.MkdirTemp(dir, stagingPrefix)
	if e != nil {
		w.WriteHeader(422)
		return
	}
	defer func() {
		if !handedOff {
			os.RemoveAll(stage)
		}
	}()
	w.Header().Set("Content-Type", "text/plain")
	w.Header().Set("Cache-Control", "no-store")
	emit := func(value string) {
		fmt.Fprintln(w, value)
		if fl, ok := w.(http.Flusher); ok {
			fl.Flush()
		}
	}
	emit("0")
	ctx, cancel := context.WithTimeout(r.Context(), 5*time.Minute)
	defer cancel()
	version := release.Version + "-" + strconv.Itoa(requested)
	index, e := prepareUpdate(ctx, dir, stage, release.URL, version, updateKey(), func(n int) { emit(strconv.Itoa(n)) })
	if e != nil || ctx.Err() != nil || startUpdate(stage, index, version) != nil {
		emit("error")
		return
	}
	handedOff = true
	emit("restart")
	stop()
	updateExit <- struct{}{}
}
