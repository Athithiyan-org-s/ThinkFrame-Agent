package main

import (
	"errors"
	"net/url"
	"strings"
	"unicode"
	"unicode/utf8"
)

// Keep routing policy narrow; Python still validates all domain values and
// membership. Reject ambiguous, repeated or oversized query parameters.
func boundedReadQuery(path, raw string) (string, error) {
	allowed := map[string]int{}
	switch {
	case path == "/v1/models":
		allowed = map[string]int{"provider": 20, "search": 160, "input_modality": 20, "output_modality": 20, "candidates_only": 5, "offset": 6, "limit": 3}
	case path == "/v1/models/detail":
		allowed = map[string]int{"provider": 20, "model_id": 200}
	case path == "/v1/offline/threads":
		allowed = map[string]int{"workspace_id": 36, "limit": 3}
	case path == "/v1/offline/runs":
		allowed = map[string]int{"workspace_id": 36, "thread_id": 36, "limit": 3}
	case (runRoute.MatchString(path) && !strings.HasSuffix(path, "/cancel")) || geminiEventsRoute.MatchString(path) || localEventsRoute.MatchString(path):
		allowed = map[string]int{"workspace_id": 36}
	case path == "/v1/local/status":
		allowed = map[string]int{"workspace_id": 36, "fresh": 5}
	case path == "/v1/dashboard/summary":
		allowed = map[string]int{"workspace_id": 36}
	case organizationRoute.MatchString(path):
		allowed = map[string]int{"from_created_at": 40, "to_created_at": 40, "limit": 3, "workspace_id": 36, "category": 32, "before_created_at": 40, "before_id": 36}
	case workspaceRoute.MatchString(path) && strings.HasSuffix(path, "/activity"):
		allowed = map[string]int{"limit": 3, "before_created_at": 40, "before_id": 36}
	case workspaceRoute.MatchString(path) && strings.HasSuffix(path, "/usage"):
		allowed = map[string]int{"from_reserved_at": 40, "to_reserved_at": 40, "organization_id": 36, "limit": 3, "before_reserved_at": 40, "before_id": 36}
	}
	if raw == "" {
		return "", nil
	}
	values, err := url.ParseQuery(raw)
	if err != nil || len(values) == 0 {
		return "", errors.New("invalid query")
	}
	for key, items := range values {
		limit, exists := allowed[key]
		if !exists || len(items) != 1 || len(items[0]) == 0 || len(items[0]) > limit || !utf8.ValidString(items[0]) || strings.IndexFunc(items[0], unicode.IsControl) >= 0 {
			return "", errors.New("invalid query")
		}
	}
	return values.Encode(), nil
}
