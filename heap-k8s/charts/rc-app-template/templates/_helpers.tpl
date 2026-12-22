{{- define "app.access" -}}
{{- $access := .access | default "namespace" -}}
{{- if kindIs "string" $access }}{{ $access }}{{ else }}{{ join "," $access }}{{ end -}}
{{- end -}}

{{- define "app.mebibytes" -}}
{{- $quantity := toString . -}}
{{- if hasSuffix "Gi" $quantity -}}
{{- mul (trimSuffix "Gi" $quantity | atoi) 1024 -}}
{{- else if hasSuffix "Mi" $quantity -}}
{{- trimSuffix "Mi" $quantity | atoi -}}
{{- else -}}
{{- fail (printf "memory %q: write it in Mi or Gi" $quantity) -}}
{{- end -}}
{{- end -}}

{{- define "app.volumeType" -}}
{{- .type | default "persistent" -}}
{{- end -}}

{{- define "app.probePort" -}}
{{- .tcp | default (.port | default "http") -}}
{{- end -}}

{{- define "app.probe" -}}
{{- if .probe.tcp -}}
tcpSocket:
{{- else -}}
httpGet:
  path: {{ .probe.http | quote }}
{{- end }}
  port: {{ include "app.probePort" .probe | quote }}
{{- end -}}
