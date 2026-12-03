{{- define "incident-api.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "incident-api.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{- define "incident-api.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "incident-api.selectorLabels" -}}
app.kubernetes.io/name: {{ include "incident-api.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "incident-api.labels" -}}
helm.sh/chart: {{ include "incident-api.chart" . }}
{{ include "incident-api.selectorLabels" . }}
app.kubernetes.io/version: {{ .Values.image.tag | default .Chart.AppVersion | quote }}
app.kubernetes.io/part-of: incident-tracker
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- define "incident-api.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "incident-api.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/* Image reference: digest wins over tag. The tag "latest" is refused. */}}
{{- define "incident-api.image" -}}
{{- if .Values.image.digest }}
{{- printf "%s@%s" .Values.image.repository .Values.image.digest }}
{{- else }}
{{- $tag := .Values.image.tag | default .Chart.AppVersion }}
{{- if eq $tag "latest" }}
{{- fail "image.tag=latest is not allowed: use an immutable tag or a digest" }}
{{- end }}
{{- printf "%s:%s" .Values.image.repository $tag }}
{{- end }}
{{- end }}

{{/* Fail early on combinations that would silently split or lose data. */}}
{{- define "incident-api.validate" -}}
{{- $multi := or (gt (int .Values.replicaCount) 1) .Values.autoscaling.enabled }}
{{- if and $multi (not .Values.allowSplitData) }}
{{- fail "replicaCount>1 or autoscaling.enabled with SQLite gives every replica its own database. Set allowSplitData=true only if you accept that (see docs/adr/0001-sqlite-single-replica.md)." }}
{{- end }}
{{- if and $multi .Values.persistence.enabled (eq .Values.persistence.accessMode "ReadWriteOnce") }}
{{- fail "persistence.enabled with ReadWriteOnce cannot be shared by several replicas. Use persistence.enabled=false (emptyDir) for the scale-out demo." }}
{{- end }}
{{- if and .Values.image.requireDigest (not .Values.image.digest) }}
{{- fail "image.requireDigest is set: deploy by digest (image.digest=sha256:...), not by tag" }}
{{- end }}
{{- if not .Values.secret.existingSecret }}
{{- fail "secret.existingSecret is required: create a Secret holding SECRET_KEY (>= 32 chars) first" }}
{{- end }}
{{- end }}

