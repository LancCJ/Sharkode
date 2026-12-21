package main

import (
	"errors"
	"net/url"
	"os"
	"strings"
)

const defaultPublicURL = "https://legacy.example.invalid"

func configuredPublicURL() string {
	value := strings.TrimSpace(os.Getenv("SHARKODE_PUBLIC_URL"))
	if value == "" {
		return defaultPublicURL
	}
	return strings.TrimRight(value, "/")
}

func validatePublicURL() error {
	value := strings.TrimSpace(os.Getenv("SHARKODE_PUBLIC_URL"))
	if value == "" {
		return nil
	}
	u, err := url.Parse(value)
	if err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.ForceQuery || u.Fragment != "" || (u.Path != "" && u.Path != "/") || u.Opaque != "" {
		return errors.New("SHARKODE_PUBLIC_URL must be an HTTPS origin without a path, query or fragment")
	}
	if _, err = url.ParseRequestURI(value); err != nil {
		return errors.New("invalid SHARKODE_PUBLIC_URL")
	}
	return nil
}

func publicURLHost() string {
	u, err := url.Parse(configuredPublicURL())
	if err != nil || u.Hostname() == "" {
		return "legacy.example.invalid"
	}
	return u.Hostname()
}

func envOr(name, fallback string) string {
	if value := strings.TrimSpace(os.Getenv(name)); value != "" {
		return value
	}
	return fallback
}
