#!/usr/bin/env bash
# Auditoría de cumplimiento de los manifiestos de Kubernetes.
# Termina con código 1 (y detiene el pipeline) si algún Deployment no cumple las políticas.
#
# Uso: bash deploy/audit-k8s.sh [carpeta]   (por defecto: k8s)
set -uo pipefail

DIR="${1:-k8s}"

# En GitHub Actions yq viene instalado; en un equipo local se usa su imagen Docker.
if command -v yq >/dev/null 2>&1; then
  yq_eval() { yq e "$1" "$2"; }
else
  yq_eval() { docker run --rm -i mikefarah/yq:4 e "$1" - < "$2"; }
fi

FALLAS=0
CONTENEDORES=0
REPORTE=""

registrar() {
  # registrar <OK|FALLA> <recurso> <política>
  REPORTE+="| $1 | $2 | $3 |"$'\n'
  if [ "$1" = "FALLA" ]; then
    FALLAS=$((FALLAS + 1))
    echo "FALLA  $2: $3"
  else
    echo "OK     $2: $3"
  fi
}

# Política 1: el namespace de la aplicación tiene la inyección de Istio activada.
ISTIO=$(yq_eval 'select(.kind == "Namespace") | .metadata.labels."istio-injection" // ""' "$DIR/namespace.yaml")
[ "$ISTIO" = "enabled" ] && R=OK || R=FALLA
registrar "$R" "namespace" "inyección de Istio activada"

# Políticas por contenedor de cada Deployment.
# Una línea por contenedor, separada por "|"; los valores ausentes salen como "-".
CONSULTA='select(.kind == "Deployment") | .metadata.name as $d | .spec.template.spec as $p | $p.containers[] |
  [$d + "/" + .name,
   .image,
   ((.resources.limits.cpu // "-") | tostring),
   ((.resources.limits.memory // "-") | tostring),
   (has("readinessProbe") | tostring),
   (has("livenessProbe") | tostring),
   (.securityContext.allowPrivilegeEscalation | tostring),
   (($p.securityContext.runAsNonRoot // .securityContext.runAsNonRoot // false) | tostring)] | join("|")'

for archivo in "$DIR"/*.yaml; do
  # Capturar primero la salida permite detectar errores del parser.
  # Una sustitución de proceso no propaga su código de salida al while.
  if ! FILAS=$(yq_eval "$CONSULTA" "$archivo"); then
    echo "ERROR: no se pudo analizar $archivo" >&2
    exit 1
  fi
  while IFS='|' read -r nombre imagen cpu memoria readiness liveness escalada noroot; do
    [ -z "$nombre" ] && continue
    CONTENEDORES=$((CONTENEDORES + 1))

    [ "$noroot" = "true" ] && R=OK || R=FALLA
    registrar "$R" "$nombre" "corre sin root (runAsNonRoot)"

    [ "$escalada" = "false" ] && R=OK || R=FALLA
    registrar "$R" "$nombre" "sin escalada de privilegios"

    [ "$cpu" != "-" ] && [ "$memoria" != "-" ] && R=OK || R=FALLA
    registrar "$R" "$nombre" "límites de CPU y memoria"

    [ "$readiness" = "true" ] && [ "$liveness" = "true" ] && R=OK || R=FALLA
    registrar "$R" "$nombre" "probes de readiness y liveness"

    # La imagen debe tener versión fija: ni "latest" ni sin etiqueta.
    # Las variables ${...} las reemplaza el pipeline por la imagen con el SHA del commit.
    if [[ "$imagen" == *':latest' ]] || { [[ "$imagen" != *:* ]] && [[ "$imagen" != '${'*'}' ]]; }; then
      R=FALLA
    else
      R=OK
    fi
    registrar "$R" "$nombre" "imagen con versión fija ($imagen)"
  done <<< "$FILAS"
done

if [ "$CONTENEDORES" -eq 0 ]; then
  registrar FALLA "manifiestos" "debe existir al menos un contenedor de Deployment"
fi

# Resumen visible en la página del job de GitHub Actions.
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "## Auditoría de cumplimiento de Kubernetes"
    echo ""
    echo "| Resultado | Recurso | Política |"
    echo "|---|---|---|"
    printf '%s' "$REPORTE"
    echo ""
    echo "**Fallas:** $FALLAS"
  } >> "$GITHUB_STEP_SUMMARY"
fi

echo ""
if [ "$FALLAS" -gt 0 ]; then
  echo "AUDITORÍA RECHAZADA: $FALLAS política(s) incumplida(s)."
  exit 1
fi
echo "AUDITORÍA APROBADA: todos los manifiestos cumplen las políticas."
