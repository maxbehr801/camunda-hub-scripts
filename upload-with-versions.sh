#!/usr/bin/env bash
# Synchronisiert einen Ordner inkl. Unterordnern in ein bestehendes Projekt im Camunda Hub (SaaS oder Self-Managed)
# und legt für jede hochgeladene Datei eine Version an (Name = Zeitstempel yyyy-MM-ddTHH:mm:ss).
# Vorhandene Ordner/Dateien (gleicher Name, bei Dateien auch gleicher Typ) werden wiederverwendet bzw. aktualisiert,
# fehlende angelegt. Im Hub vorhandene, lokal fehlende Dateien bleiben unangetastet.
# Nutzung: ./upload-with-versions.sh <ordner>
# Benötigt: curl, jq (>= 1.6 wegen --rawfile)
# Env:     CAMUNDA_CONSOLE_CLIENT_ID, CAMUNDA_CONSOLE_CLIENT_SECRET, CAMUNDA_HUB_PROJECT_KEY
#          optional: CAMUNDA_HUB_FOLDER_KEY (Zielordner, sonst Projekt-Root)
set -euo pipefail

ENV_FILE="$(dirname "$0")/.env-with-versions"
# set -a exportiert alle Variablen aus der Env-Datei, auch ohne "export" davor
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
VERSION_NAME=$(date +%Y-%m-%dT%H:%M:%S)
failed=0

# api <METHOD> <pfad>: JSON-Body (außer GET) von stdin; Antwort landet in $RESP, HTTP-Status auf stdout
api() {
  if [ "$1" = GET ]; then
    curl -sS -o "$RESP" -w '%{http_code}' "$HUB_URL/$2" -H "Authorization: Bearer $TOKEN"
  else
    curl -sS -o "$RESP" -w '%{http_code}' -X "$1" "$HUB_URL/$2" \
      -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' --data-binary @-
  fi
}

fail() { echo "FAIL  $1 (HTTP $2): $(cat "$RESP")" >&2; failed=1; }

# list_content <folderKey|""> -> {folders:[...], files:[...]} des Ordners bzw. des Projekt-Roots
list_content() {
  local path status
  if [ -z "$1" ]; then path="projects/$CAMUNDA_HUB_PROJECT_KEY"; else path="folders/$1"; fi
  status=$(api GET "$path")
  [ "$status" = 200 ] || { fail "Inhalt von $path" "$status"; return 1; }
  jq -c .content "$RESP"
}

# create_folder <name> <parentFolderKey|""> -> gibt folderKey aus
create_folder() {
  local status
  status=$(jq -n --arg name "$1" --arg projectKey "$CAMUNDA_HUB_PROJECT_KEY" --arg parent "$2" \
      '{name: $name, projectKey: $projectKey, parentFolderKey: ($parent | if . == "" then null else . end)}' \
    | api POST folders)
  [ "$status" = 200 ] || { fail "Ordner $1" "$status"; return 1; }
  jq -er .folderKey "$RESP"
}

# upload_file <datei> <folderKey|""> <listing>: anlegen oder aktualisieren, danach Version anlegen
upload_file() {
  local f=$1 type name existing fileKey status action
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
  existing=$(jq -c --arg n "$name" --arg t "$type" \
    'first(.files[] | select(.name == $n and .type == $t) | {fileKey, revision}) // empty' <<<"$3")

  if [ -n "$existing" ]; then
    fileKey=$(jq -r .fileKey <<<"$existing")
    status=$(jq -n --argjson revision "$(jq .revision <<<"$existing")" --rawfile content "$f" \
        '{content: $content, revision: $revision}' \
      | api PATCH "files/$fileKey")
    action=UPD
  else
    status=$(jq -n --arg name "$name" --arg projectKey "$CAMUNDA_HUB_PROJECT_KEY" --arg folderKey "$2" \
        --arg type "$type" --rawfile content "$f" \
        '{name: $name, projectKey: $projectKey, folderKey: ($folderKey | if . == "" then null else . end),
          type: $type, content: $content}' \
      | api POST files)
    action=NEW
  fi
  [ "$status" = 200 ] || { fail "$f" "$status"; return 0; }
  fileKey=$(jq -r .fileKey "$RESP")

  status=$(jq -n --arg fileKey "$fileKey" --arg name "$VERSION_NAME" '{fileKey: $fileKey, name: $name}' \
    | api POST versions)
  if [ "$status" = 200 ]; then
    echo "$action   $f (Version $VERSION_NAME)"
  else
    fail "Version für $f" "$status"
  fi
}

# upload_dir <lokaler ordner> <folderKey|"">: spiegelt die lokale Struktur rekursiv, nutzt vorhandene Ordner
upload_dir() {
  local listing entry key
  # failed=1 hier setzen: fail() läuft in $(...) in einer Subshell
  listing=$(list_content "$2") || { failed=1; return 0; }
  for entry in "$1"/*; do
    if [ -d "$entry" ]; then
      key=$(jq -r --arg n "$(basename "$entry")" \
        'first(.folders[] | select(.name == $n) | .folderKey) // empty' <<<"$listing")
      if [ -z "$key" ]; then
        key=$(create_folder "$(basename "$entry")" "$2") || { failed=1; continue; }
        echo "DIR   $entry (neu)"
      fi
      upload_dir "$entry" "$key"
    elif [ -f "$entry" ]; then
      upload_file "$entry" "$2" "$listing"
    fi
  done
}

upload_dir "$DIR" "${CAMUNDA_HUB_FOLDER_KEY:-}"
exit $failed
