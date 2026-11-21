{{- define "platform-observability.labels" -}}
app.kubernetes.io/name: platform-observability
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end -}}

{{- define "platform-observability.runbook" -}}
{{ .root.Values.runbookBaseUrl }}/{{ .name }}.md
{{- end -}}
