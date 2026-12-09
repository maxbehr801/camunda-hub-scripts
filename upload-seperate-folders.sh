#!/usr/bin/env bash
# Lädt einen Ordner inkl. Unterordnern in ein bestehendes Projekt im Camunda Hub (SaaS oder Self-Managed) hoch.
# Jeder Lauf landet in einem neuen Ordner mit Zeitstempel (yyyy-MM-ddTHH:mm:ss) als Namen.
# Nutzung: ./upload-seperate-folders.sh <ordner>
# Benötigt: curl, jq (>= 1.6 wegen --rawfile)
# Env:     CAMUNDA_CONSOLE_CLIENT_ID, CAMUNDA_CONSOLE_CLIENT_SECRET, CAMUNDA_HUB_PROJECT_KEY
#          optional: CAMUNDA_HUB_FOLDER_KEY (Elternordner des Zeitstempel-Ordners, sonst Projekt-Root)
set -euo pipefail

ENV_FILE="$(dirname "$0")/.env-seperate-folders"
# set -a exportiert alle Variablen aus der .env-seperate-folders, auch ohne "export" davor
[ -f "$ENV_FILE" ] && { set -a; . "$ENV_FILE"; set +a; }

DIR="${1:?Nutzung: $0 <ordner>}"
[ -d "$DIR" ] || { echo "Ordner nicht gefunden: $DIR" >&2; exit 1; }
: "${CAMUNDA_CONSOLE_CLIENT_ID:?fehlt}" "${CAMUNDA_CONSOLE_CLIENT_SECRET:?fehlt}" "${CAMUNDA_HUB_PROJECT_KEY:?fehlt}"

OAUTH_URL="${CAMUNDA_OAUTH_URL:-https://login.cloud.camunda.io/oauth/token}"
HUB_URL="${CAMUNDA_HUB_URL:-https://hub.camunda.io/api/v2}"
# Self-Managed: keine Audience nötig (Identity setzt web-modeler-public-api selbst); SaaS-Default nur ohne eigene Token-URL
AUDIENCE="${CAMUNDA_CONSOLE_OAUTH_AUDIENCE:-}"
[ -z "${CAMUNDA_OAUTH_URL:-}" ] && AUDIENCE="${AUDIENCE:-api.cloud.camunda.io}"

TOKEN=$(curl -sSf -X POST "$OAUTH_URL" \
  --data-urlencode grant_type=client_credentials \
  ${AUDIENCE:+--data-urlencode "audience=$AUDIENCE"} \
  --data-urlencode "client_id=$CAMUNDA_CONSOLE_CLIENT_ID" \
  --data-urlencode "client_secret=$CAMUNDA_CONSOLE_CLIENT_SECRET" \
  | jq -er .access_token)

RESP=$(mktemp)
trap 'rm -f "$RESP"' EXIT
failed=0

# POST <pfad>, JSON-Body von stdin; Antwort landet in $RESP, Rückgabe: HTTP-Status auf stdout
post() {
  curl -sS -o "$RESP" -w '%{http_code}' -X POST "$HUB_URL/$1" \
    -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' --data-binary @-
}

# create_folder <name> <parentFolderKey|""> -> gibt folderKey aus
create_folder() {
  local status
  status=$(jq -n --arg name "$1" --arg projectKey "$CAMUNDA_HUB_PROJECT_KEY" --arg parent "$2" \
      '{name: $name, projectKey: $projectKey, parentFolderKey: ($parent | if . == "" then null else . end)}' \
    | post folders)
  if [ "$status" = 200 ]; then
    jq -er .folderKey "$RESP"
  else
    echo "FAIL  Ordner $1 (HTTP $status): $(cat "$RESP")" >&2; return 1
  fi
}

# upload_file <datei> <folderKey>
upload_file() {
  local f=$1 type name status
  case "${f##*.}" in
    bpmn) type=bpmn ;;
    dmn)  type=dmn ;;
    form) type=form ;;
    json) type=element-template ;;
    md)   type=markdown ;;
    rpa)  type=rpa ;;
    *) echo "SKIP  $f (unbekannter Typ)"; return 0 ;;
  esac
  name="$(basename "${f%.*}")"
  status=$(jq -n --arg name "$name" --arg projectKey "$CAMUNDA_HUB_PROJECT_KEY" \
      --arg folderKey "$2" --arg type "$type" --rawfile content "$f" \
      '{name: $name, projectKey: $projectKey, folderKey: $folderKey, type: $type, content: $content}' \
    | post files)
  if [ "$status" = 200 ]; then
    echo "OK    $f"
  else
    echo "FAIL  $f (HTTP $status): $(cat "$RESP")" >&2; failed=1
  fi
}

# upload_dir <lokaler ordner> <folderKey>: spiegelt die lokale Struktur rekursiv
upload_dir() {
  local entry key
  for entry in "$1"/*; do
    if [ -d "$entry" ]; then
      if key=$(create_folder "$(basename "$entry")" "$2"); then
        echo "DIR   $entry"
        upload_dir "$entry" "$key"
      else
        failed=1  # Unterordner samt Inhalt übersprungen
      fi
    elif [ -f "$entry" ]; then
      upload_file "$entry" "$2"
    fi
  done
}

TS=$(date +%Y-%m-%dT%H:%M:%S)
ROOT_KEY=$(create_folder "$TS" "${CAMUNDA_HUB_FOLDER_KEY:-}") || exit 1
echo "DIR   $TS (Zielordner)"
upload_dir "$DIR" "$ROOT_KEY"
exit $failed
