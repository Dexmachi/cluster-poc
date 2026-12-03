{{/*
Expand the name of the chart.
*/}}
{{- define "app-template.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "app-template.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "app-template.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "app-template.labels" -}}
helm.sh/chart: {{ include "app-template.chart" . }}
{{ include "app-template.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "app-template.selectorLabels" -}}
app.kubernetes.io/name: {{ include "app-template.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}


{{/*
Mecanismos de autenticação configurados em ingress.auth (lista de strings).
*/}}
{{- define "app-template.authMechanisms" -}}
{{- $m := list -}}
{{- with .Values.ingress.auth -}}
{{- if and .forwardAuth .forwardAuth.address }}{{- $m = append $m "forward-auth" -}}{{- end -}}
{{- if .basicAuthSecret }}{{- $m = append $m "basic-auth" -}}{{- end -}}
{{- if .ipAllowList }}{{- $m = append $m "ip-allowlist" -}}{{- end -}}
{{- range .middlewares }}{{- $m = append $m (printf "middleware:%s" .) -}}{{- end -}}
{{- end -}}
{{- join ", " $m -}}
{{- end }}

{{/*
Nome do volume emptyDir de um diretório gravável (root FS somente leitura).
Ex.: "/var/cache/nginx" -> "tmp-var-cache-nginx"
*/}}
{{- define "app-template.tmpVolumeName" -}}
{{- printf "tmp-%s" (. | trimPrefix "/" | replace "/" "-" | replace "." "-" | lower) | trunc 63 | trimSuffix "-" -}}
{{- end }}
