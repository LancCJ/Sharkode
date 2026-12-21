package main

import (
	"bytes"
	"encoding/json"
	"html/template"
	"net/http"
	"regexp"
	"strings"
)

var strongPart = regexp.MustCompile(`\*\*([^*\n]+)\*\*`)

// Escape every authored character before adding the small, fixed formatting vocabulary.
func mailBody(text string) template.HTML {
	var out strings.Builder
	bullet := false
	for _, line := range strings.Split(strings.ReplaceAll(text, "\r\n", "\n"), "\n") {
		line = strings.TrimSpace(line)
		li := strings.HasPrefix(line, "- ")
		if bullet && !li {
			out.WriteString("</ul>")
			bullet = false
		}
		if line == "" {
			continue
		}
		heading := strings.HasPrefix(line, "## ")
		if li {
			line = strings.TrimPrefix(line, "- ")
		} else if heading {
			line = strings.TrimPrefix(line, "## ")
		}
		safe := strongPart.ReplaceAllString(template.HTMLEscapeString(line), "<strong>$1</strong>")
		switch {
		case li:
			if !bullet {
				out.WriteString("<ul style=\"padding-left:22px;margin:12px 0\">")
				bullet = true
			}
			out.WriteString("<li>" + safe + "</li>")
		case heading:
			out.WriteString("<h2 style=\"font-size:19px;margin:22px 0 8px\">" + safe + "</h2>")
		default:
			out.WriteString("<p style=\"margin:0 0 12px\">" + safe + "</p>")
		}
	}
	if bullet {
		out.WriteString("</ul>")
	}
	return template.HTML(out.String())
}
func (m letter) render(site string) (bytes.Buffer, error) {
	var buf bytes.Buffer
	err := messageTemplate.Execute(&buf, struct {
		letter
		Site      string
		Formatted template.HTML
	}{m, site, mailBody(m.Body)})
	return buf, err
}
func previewNewsletter(w http.ResponseWriter, r *http.Request) {
	var d struct{ Title, Body string }
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 16000)).Decode(&d) != nil || strings.TrimSpace(d.Title) == "" || strings.TrimSpace(d.Body) == "" || len(d.Title) > 350 || len(d.Body) > 12000 {
		w.WriteHeader(400)
		return
	}
	site := configuredPublicURL()
	m := letter{Lang: "zh-CN", Title: d.Title, Body: d.Body, Unsubscribe: site + "/v1/newsletter/unsubscribe", Leave: "退订"}
	html, err := m.render(strings.TrimPrefix(site, "https://"))
	if err != nil {
		w.WriteHeader(500)
		return
	}
	respond(w, map[string]string{"html": html.String()})
}
