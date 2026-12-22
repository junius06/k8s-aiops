{{- define "boutique.workload" -}}
{{- $name := .Chart.Name -}}
{{- $spec := .Values -}}
{{- $image := $spec.image -}}
{{- if not (and $image.repository $image.tag) }}
{{- fail (printf "missing image.repository or image.tag for %s" $name) }}
{{- end }}
{{- with $spec.serviceAccountName }}
apiVersion: v1
kind: ServiceAccount
metadata:
  name: {{ . | quote }}
automountServiceAccountToken: false
---
{{- end }}
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ $name }}
spec:
  replicas: {{ $spec.replicas }}
  selector:
    matchLabels: {app: {{ $name }}}
  template:
    metadata:
      labels: {app: {{ $name }}}
    spec:
      {{- with $spec.serviceAccountName }}
      serviceAccountName: {{ . | quote }}
      {{- end }}
      automountServiceAccountToken: false
      enableServiceLinks: false
      nodeSelector: {{ mergeOverwrite (dict) (default dict $spec.nodeSelector) (dict "kubernetes.io/arch" $spec.common.architecture) | toJson }}
      {{- with $spec.tolerations }}
      tolerations: {{ . | toJson }}
      {{- end }}
      {{- with $spec.affinity }}
      affinity: {{ . | toJson }}
      {{- end }}
      {{- with $spec.topologySpreadConstraints }}
      topologySpreadConstraints: {{ . | toJson }}
      {{- end }}
      containers:
        - name: {{ $name }}
          image: {{ printf "%s:%s%s" $image.repository $image.tag (ternary (printf "@%s" $image.digest) "" (not (empty $image.digest))) | quote }}
          resources: {{ $spec.resources | toJson }}
          securityContext:
            allowPrivilegeEscalation: false
            {{- if $spec.runAsUser }}
            runAsUser: {{ $spec.runAsUser }}
            {{- end }}
            capabilities: {drop: ["ALL"]}
          {{- if $spec.port }}
          ports:
            - {name: app, containerPort: {{ $spec.port }}}
          readinessProbe:
            tcpSocket: {port: app}
            periodSeconds: 5
          {{- end }}
          env:
            {{- if $spec.port }}
            - {name: PORT, value: {{ $spec.port | quote }}}
            {{- end }}
            {{- range $key, $value := mergeOverwrite (deepCopy $spec.common.commonEnv) (default dict $spec.env) }}
            - {name: {{ $key }}, value: {{ $value | quote }}}
            {{- end }}
{{- if $spec.port }}
---
apiVersion: v1
kind: Service
metadata:
  name: {{ $name }}
spec:
  type: {{ default "ClusterIP" $spec.type }}
  selector: {app: {{ $name }}}
  ports:
    - {port: {{ default $spec.port $spec.servicePort }}, targetPort: app}
{{- end }}
{{- end }}
