package main

import (
	"errors"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

func cloudEndpointFile() (string, error) {
	dir, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(dir, "PulseLink", "cloud-gateway"), nil
}

func normalizeCloudEndpoint(value string) (string, error) {
	raw := strings.TrimSpace(value)
	if raw == "" {
		return "", errors.New("请输入 HTTPS 网关地址。")
	}
	if !strings.Contains(raw, "://") {
		raw = "https://" + raw
	}
	u, err := url.Parse(raw)
	if err != nil || !strings.EqualFold(u.Scheme, "https") || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.ForceQuery || strings.Contains(raw, "#") || u.Fragment != "" || u.Path != "" && u.Path != "/" || u.Opaque != "" {
		return "", errors.New("请输入 HTTPS 域名，可包含端口；不要填写路径。")
	}
	port := 443
	if u.Port() != "" {
		port, err = strconv.Atoi(u.Port())
		if err != nil || port < 1 || port > 65535 {
			return "", errors.New("端口范围应为 1–65535。")
		}
	}
	host := strings.ToLower(u.Hostname())
	if strings.Contains(host, ":") {
		host = "[" + host + "]"
	}
	if port != 443 {
		host = net.JoinHostPort(u.Hostname(), strconv.Itoa(port))
	}
	return "https://" + host, nil
}

func configuredCloudEndpoint() string {
	path, err := cloudEndpointFile()
	if err != nil {
		return productionServer
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return productionServer
	}
	endpoint, err := normalizeCloudEndpoint(string(data))
	if err != nil {
		return productionServer
	}
	return endpoint
}

func saveCloudEndpoint(value string) error {
	endpoint, err := normalizeCloudEndpoint(value)
	if err != nil {
		return err
	}
	path, err := cloudEndpointFile()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	return os.WriteFile(path, []byte(endpoint), 0600)
}
