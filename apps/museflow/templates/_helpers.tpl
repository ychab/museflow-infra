{{/* What all the pods share. The rest is written out in the template of each process. */}}

{{- define "museflow.image" -}}
{{ .Values.image.repository }}:{{ required "image.tag is required" .Values.image.tag }}
{{- end }}

{{/* 1000 is the user of the image, which names it: Kubernetes needs the number to check it is not root */}}
{{- define "museflow.podSettings" -}}
automountServiceAccountToken: false
# No variable per Service: MUSEFLOW_* and the like are the settings of the app
enableServiceLinks: false
securityContext:
  runAsNonRoot: true
  runAsUser: 1000
  runAsGroup: 1000
  seccompProfile: {type: RuntimeDefault}
{{- end }}

{{- define "museflow.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities: {drop: [ALL]}
{{- end }}

{{/* Every process gets every secret, beat included: loading the app loads all its settings */}}
{{- define "museflow.envFrom" -}}
- configMapRef: {name: settings}
- secretRef: {name: {{ .Values.secretName }}}
{{- end }}

{{/* A change of the ConfigMap restarts no pod by itself: its checksum in the pod template does */}}
{{- define "museflow.settingsChecksum" -}}
checksum/settings: {{ toJson .Values.settings | sha256sum }}
{{- end }}
