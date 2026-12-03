{{/*
Reloader-only annotations YAML. Input: map of annotations (template context `.`).
*/}}
{{- define "paragon.annotations.reloaderOnlyYaml" -}}
{{- $result := dict -}}
{{- range $k, $v := . -}}
{{- if or (hasPrefix "reloader.stakater.com/" $k) (hasPrefix "secret.reloader.stakater.com/" $k) (hasPrefix "configmap.reloader.stakater.com/" $k) -}}
{{- $result = merge $result (dict $k $v) -}}
{{- end -}}
{{- end -}}
{{- if gt (len $result) 0 -}}
{{- toYaml $result -}}
{{- end -}}
{{- end -}}

{{/*
Non-Reloader pod template annotations YAML. Input: map of annotations (template context `.`).
*/}}
{{- define "paragon.annotations.podTemplateOnlyYaml" -}}
{{- $result := dict -}}
{{- range $k, $v := . -}}
{{- if not (or (hasPrefix "reloader.stakater.com/" $k) (hasPrefix "secret.reloader.stakater.com/" $k) (hasPrefix "configmap.reloader.stakater.com/" $k)) -}}
{{- $result = merge $result (dict $k $v) -}}
{{- end -}}
{{- end -}}
{{- if gt (len $result) 0 -}}
{{- toYaml $result -}}
{{- end -}}
{{- end -}}

{{/*
Returns non-empty when a path segment looks like a registry host
(e.g. artifactory.example.com, localhost:5000, registry:5000).
Input: path segment string.
*/}}
{{- define "paragon.isRegistryHost" -}}
{{- $segment := . -}}
{{- if or (contains "." $segment) (contains ":" $segment) (eq $segment "localhost") -}}
true
{{- end -}}
{{- end -}}

{{/*
Resolve repository path with optional useparagon/ prefix rewrite.
Input: (dict "root" $ "repository" "useparagon/account")
Skips rewrite when repository already includes a registry host.
*/}}
{{- define "paragon.resolveRepository" -}}
{{- $root := .root -}}
{{- $repository := required "repository" .repository -}}
{{- $parts := splitList "/" $repository -}}
{{- $first := index $parts 0 | default $repository -}}
{{- if include "paragon.isRegistryHost" $first -}}
{{- $repository -}}
{{- else if and $root.Values.global (hasKey $root.Values.global "imageRepositoryPrefix") -}}
{{- if hasPrefix "useparagon/" $repository -}}
{{- $repository = trimPrefix "useparagon/" $repository -}}
{{- end -}}
{{- with $root.Values.global.imageRepositoryPrefix -}}
{{- $repository = printf "%s/%s" . $repository -}}
{{- end -}}
{{- $repository -}}
{{- else -}}
{{- $repository -}}
{{- end -}}
{{- end -}}

{{/*
Global registry override (trailing slash trimmed), or empty.
Input: (dict "root" $)
*/}}
{{- define "paragon.globalRegistry" -}}
{{- $root := .root -}}
{{- $registry := "" -}}
{{- if $root.Values.global -}}
{{- $registry = $root.Values.global.imageRegistry | default "" -}}
{{- end -}}
{{- trimSuffix "/" $registry -}}
{{- end -}}

{{/*
Build a full container image reference (repository:tag or repository:tag@sha).
Input: (dict "root" $ "repository" "useparagon/account" "tag" "1.0.0" "registry" "" "defaultRegistry" "" "sha" "")

Registry precedence for repositories without a registry host:
  1. registry         — explicit per-chart override (image.registry)
  2. global registry  — global.imageRegistry
  3. defaultRegistry  — chart default upstream host (image.defaultRegistry, e.g. docker.flipt.io)
A repository that already includes a registry host is an explicit pin and is used as-is.
Optional sha appends @digest when set.
*/}}
{{- define "paragon.image" -}}
{{- $root := .root -}}
{{- $repository := include "paragon.resolveRepository" . -}}
{{- $tag := required "tag" .tag -}}
{{- $sha := .sha | default "" -}}
{{- $parts := splitList "/" $repository -}}
{{- $first := index $parts 0 | default $repository -}}
{{- $registry := "" -}}
{{- if not (include "paragon.isRegistryHost" $first) -}}
{{- $registry = .registry | default "" -}}
{{- if not $registry -}}
{{- $registry = include "paragon.globalRegistry" (dict "root" $root) -}}
{{- end -}}
{{- if not $registry -}}
{{- $registry = .defaultRegistry | default "" -}}
{{- end -}}
{{- $registry = trimSuffix "/" $registry -}}
{{- end -}}
{{- $ref := "" -}}
{{- if $registry -}}
{{- $ref = printf "%s/%s:%s" $registry $repository $tag -}}
{{- else -}}
{{- $ref = printf "%s:%s" $repository $tag -}}
{{- end -}}
{{- if $sha -}}
{{- printf "%s@%s" $ref $sha -}}
{{- else -}}
{{- $ref -}}
{{- end -}}
{{- end -}}

{{/*
Image reference for a chart's main workload container.
Input: (dict "root" $) — tag from global.paragon_version / global.env.VERSION.
For statefulsets pass tagFallback from image.tag via the tag param.
*/}}
{{- define "paragon.containerImage" -}}
{{- $root := .root -}}
{{- $tag := .tag | default ($root.Values.global.paragon_version | default $root.Values.global.env.VERSION) -}}
{{- include "paragon.image" (dict "root" $root "repository" $root.Values.image.repository "tag" $tag "registry" ($root.Values.image.registry | default "") "defaultRegistry" ($root.Values.image.defaultRegistry | default "") "sha" ($root.Values.image.sha | default "")) -}}
{{- end -}}

{{/*
Merge global and chart-level imagePullSecrets.
Input: (dict "root" $) or (dict "root" $ "imagePullSecrets" .Values.imagePullSecrets)
*/}}
{{- define "paragon.imagePullSecrets" -}}
{{- $root := .root -}}
{{- $local := .imagePullSecrets | default $root.Values.imagePullSecrets | default list -}}
{{- $global := list -}}
{{- if and $root.Values.global $root.Values.global.imagePullSecrets -}}
{{- $global = $root.Values.global.imagePullSecrets -}}
{{- end -}}
{{- range (concat $global $local) }}
{{- if eq (typeOf .) "map[string]interface {}" }}
- {{ toYaml . | trim }}
{{- else }}
- name: {{ . }}
{{- end }}
{{- end }}
{{- end -}}

{{/*
imagePullPolicy: chart value, then global.pullPolicy, then IfNotPresent.
Input: (dict "root" $)
*/}}
{{- define "paragon.imagePullPolicy" -}}
{{- $root := .root -}}
{{- $root.Values.image.pullPolicy | default $root.Values.global.pullPolicy | default "IfNotPresent" -}}
{{- end -}}

{{/*
Helm test hook image (busybox by default).
Input: (dict "root" $) or (dict "root" $ "tag" "1.36")
*/}}
{{- define "paragon.testImage" -}}
{{- $root := .root -}}
{{- $repo := "busybox" -}}
{{- $defaultTag := "latest" -}}
{{- if and $root.Values.global $root.Values.global.testImage -}}
{{- $repo = $root.Values.global.testImage.repository | default $repo -}}
{{- $defaultTag = $root.Values.global.testImage.tag | default $defaultTag -}}
{{- end -}}
{{- $tag := .tag | default $defaultTag -}}
{{- include "paragon.image" (dict "root" $root "repository" $repo "tag" $tag) -}}
{{- end -}}

{{/*
Restart cron kubectl image.
Input: (dict "root" $)
*/}}
{{- define "paragon.kubectlImage" -}}
{{- $root := .root -}}
{{- $repo := "alpine/kubectl" -}}
{{- $tag := "1.36.2" -}}
{{- if and $root.Values.global $root.Values.global.kubectlImage -}}
{{- $repo = $root.Values.global.kubectlImage.repository | default $repo -}}
{{- $tag = $root.Values.global.kubectlImage.tag | default $tag -}}
{{- end -}}
{{- include "paragon.image" (dict "root" $root "repository" $repo "tag" $tag) -}}
{{- end -}}
