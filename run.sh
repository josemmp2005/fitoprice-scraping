#!/bin/sh
# Ejecuta un workflow de n8n una vez (lo usa el Dockerfile). WORKFLOW elige cuál.
set -u
n8n import:workflow --separate --input=/workflows > /dev/null || exit 1

echo "Ejecutando $WORKFLOW contra $FITOPRICE_API_URL"
if n8n execute --id="$WORKFLOW" > /tmp/run.log 2>&1; then
  echo "$WORKFLOW terminado correctamente"
  # Avisos que no hacen fallar la ejecución (p. ej. una tienda que bloquea la descarga):
  # GitHub Actions los enseña en amarillo en el resumen
  grep -o '"aviso": "[^"]*"' /tmp/run.log | sort -u | sed 's/^"aviso": "\(.*\)"$/\1/' | while IFS= read -r msg; do
    echo "::warning title=$WORKFLOW::$msg"
  done
else
  echo "$WORKFLOW ha fallado. Final de la salida de n8n:"
  tail -c 4000 /tmp/run.log
  # GitHub Actions enseña esta línea en el resumen de la ejecución, sin tener que abrir el log
  reason=$(grep -m1 -E '^[A-Za-z]*Error: ' /tmp/run.log | cut -c1-400)
  echo "::error title=$WORKFLOW::${reason:-Ha fallado: mira el log del paso}"
  exit 1
fi
