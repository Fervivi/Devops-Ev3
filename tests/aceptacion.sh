#!/usr/bin/env bash
# ============================================================
# PRUEBAS DE ACEPTACIÓN - MiniBiblioteca
# Prueban la aplicación completa (frontend Nginx -> backend Spring)
# desde afuera, como lo haría un usuario. Cada caso es un criterio
# de aceptación: si alguno falla, el pipeline NO despliega.
#
# Uso: bash tests/aceptacion.sh http://127.0.0.1:18080
# ============================================================
set -uo pipefail

BASE_URL="${1:-http://127.0.0.1:18080}"
APROBADAS=0
FALLIDAS=0
RESULTADOS=""

# Ejecuta un criterio. $1 = descripción, resto = comando que debe terminar en 0.
criterio() {
  local descripcion="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    echo "✅ $descripcion"
    APROBADAS=$((APROBADAS + 1))
    RESULTADOS+="| ✅ | $descripcion |"$'\n'
  else
    echo "❌ $descripcion"
    FALLIDAS=$((FALLIDAS + 1))
    RESULTADOS+="| ❌ | $descripcion |"$'\n'
  fi
}

echo "Pruebas de aceptación contra $BASE_URL"
echo

# CA1: el usuario puede abrir la página principal.
criterio "CA1 - La página principal carga y muestra 'MiniBiblioteca'" \
  bash -c "curl -fsS '$BASE_URL/' | grep -q 'MiniBiblioteca'"

# CA2: el servicio informa que está disponible.
criterio "CA2 - /api/health responde status UP" \
  bash -c "curl -fsS '$BASE_URL/api/health' | jq -e '.status == \"UP\"'"

# CA3: el catálogo muestra libros con todos sus datos.
criterio "CA3 - /api/libros lista libros con id, título, autor y disponibilidad" \
  bash -c "curl -fsS '$BASE_URL/api/libros' | jq -e 'length > 0 and all(.[]; has(\"id\") and has(\"titulo\") and has(\"autor\") and has(\"disponible\"))'"

# CA4: el usuario puede ver el detalle de un libro.
criterio "CA4 - /api/libros/1 devuelve el libro con id 1" \
  bash -c "curl -fsS '$BASE_URL/api/libros/1' | jq -e '.id == 1 and (.titulo | length > 0)'"

# CA5: un libro que no existe entrega un error claro, no una caída.
criterio "CA5 - Un libro inexistente responde 404 con mensaje de error" \
  bash -c "[ \"\$(curl -s -o /tmp/ca5.json -w '%{http_code}' '$BASE_URL/api/libros/99999')\" = 404 ] && jq -e 'has(\"error\")' /tmp/ca5.json"

# CA6: el resumen es coherente con el catálogo.
criterio "CA6 - /api/resumen coincide con el catálogo (total y disponibles)" \
  bash -c "
    libros=\$(curl -fsS '$BASE_URL/api/libros') &&
    resumen=\$(curl -fsS '$BASE_URL/api/resumen') &&
    [ \"\$(echo \"\$libros\" | jq 'length')\" = \"\$(echo \"\$resumen\" | jq '.total')\" ] &&
    [ \"\$(echo \"\$libros\" | jq '[.[] | select(.disponible)] | length')\" = \"\$(echo \"\$resumen\" | jq '.disponibles')\" ]"

# CA7: las métricas internas de Spring no quedan expuestas al público.
# (Nginx responde la portada para rutas desconocidas, por eso se revisa el contenido.)
criterio "CA7 - Las métricas internas (/actuator/prometheus) no se exponen por el frontend" \
  bash -c "! curl -s '$BASE_URL/actuator/prometheus' | grep -q 'jvm_memory'"

echo
echo "Resultado: $APROBADAS aprobadas, $FALLIDAS fallidas"

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### Pruebas de aceptación"
    echo
    echo "| Estado | Criterio |"
    echo "|---|---|"
    printf '%s' "$RESULTADOS"
    echo
    echo "**$APROBADAS aprobadas, $FALLIDAS fallidas**"
  } >> "$GITHUB_STEP_SUMMARY"
fi

[ "$FALLIDAS" -eq 0 ]
