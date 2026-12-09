# Camunda-Artefakte im Camunda Hub ablegen

Prozessmodelle, Entscheidungstabellen und Formulare liegen meist im Git-Repository einer Anwendung. Für
Business-Analysten und Fachbereiche ist das schwer zugänglich, und die Frage „Welcher Stand war wann
aktiv?“ lässt sich dort nur mit Entwickler-Know-how beantworten.

Die Skripte in diesem Repository laden die Camunda-Artefakte eines lokalen Ordners (z. B. aus dem
Build oder Release) über die [Hub API](https://docs.camunda.io/docs/apis-tools/hub-api-saas/overview/)
in den [Camunda Hub](https://camunda.io/). Jeder Upload bekommt einen Zeitstempel, so ist im Hub
nachvollziehbar, wann welcher Stand vorhanden war. Fachbereiche können die Modelle dort direkt im
Browser ansehen, ohne Zugriff auf den Code oder lokale Tools.

Es gibt zwei Varianten, die sich darin unterscheiden, wie Stände im Hub abgelegt werden:

| | [Projekt mit Ordnern](#projekt-mit-ordnern) | [Projekt mit Versionen](#projekt-mit-versionen) |
|---|---|---|
| Ablage je Stand | eigener Ordner mit Zeitstempel | Version mit Zeitstempel je Datei |
| Stände vergleichen | nein | ja, über die Versionshistorie |
| Leserechte reichen | ja (Rolle Viewer) | nein (Rolle Editor nötig) |

Links: [Hub API Doku](https://docs.camunda.io/docs/apis-tools/hub-api-saas/overview/) ·
[Swagger](https://hub.camunda.io/swagger-ui/index.html)

## Funktionsweise

Beide Skripte laden einen lokalen Ordner inkl. Unterordnern in ein bestehendes Hub-Projekt
(`CAMUNDA_HUB_PROJECT_KEY`, optional unterhalb von `CAMUNDA_HUB_FOLDER_KEY`). Unterstützte Dateitypen:
`.bpmn`, `.dmn`, `.form`, `.json` (Element Template), `.md`, `.rpa` – alles andere wird übersprungen.
Funktioniert mit SaaS und Self-Managed (siehe `.env.example`).

## Projekt mit Ordnern

`./upload-seperate-folders.sh <ordner>` (Env: `.env-seperate-folders`)

Jeder Lauf legt einen neuen Ordner mit dem Zeitstempel als Namen an (`yyyy-MM-ddTHH:mm:ss`) und lädt
die lokale Struktur komplett dort hinein. Bestehende Inhalte werden nie angefasst.

- **Vorteil:** Jeder Stand ist genau eine Version in einem eigenen Ordner. Leser brauchen nur die
  Workspace-Rolle **Viewer** (read only).
- **Nachteil:** Kein Vergleich zwischen Ständen im Hub, nur nebeneinanderliegende Ordner.

```mermaid
flowchart TD
    A[Env laden, Parameter prüfen] --> B[OAuth-Token holen]
    B --> C["POST /folders: Zeitstempel-Ordner<br/>unter CAMUNDA_HUB_FOLDER_KEY bzw. Projekt-Root"]
    C --> D[Für jeden lokalen Unterordner rekursiv:<br/>POST /folders: Ordner anlegen]
    D --> E[Für jede unterstützte Datei:<br/>POST /files: Datei anlegen]
```

## Projekt mit Versionen

`./upload-with-versions.sh <ordner>` (Env: `.env-with-versions`)

Synchronisiert in einen festen Zielordner: vorhandene Ordner/Dateien (gleicher Name, bei Dateien auch
gleicher Typ) werden wiederverwendet bzw. aktualisiert, fehlende angelegt. Danach wird für jede
hochgeladene Datei eine Version mit dem Zeitstempel als Namen erzeugt.

- **Vorteil:** Stände lassen sich über die Versionshistorie im Hub vergleichen.
- **Nachteil:** Für den Versionsvergleich ist mindestens die Workspace-Rolle **Editor** nötig –
  read only ist damit nicht möglich.
- **Offen:** Lokal gelöschte Prozessmodelle bleiben im Hub bestehen (das Skript löscht nichts).
  Hier muss noch entschieden werden, wie damit umgegangen wird (z. B. löschen, in einen
  Archiv-Ordner verschieben oder nur melden).

```mermaid
flowchart TD
    A[Env laden, Parameter prüfen] --> B[OAuth-Token holen]
    B --> C["Zielordner = CAMUNDA_HUB_FOLDER_KEY bzw. Projekt-Root"]
    C --> L["GET /folders/{key} bzw. /projects/{key}:<br/>vorhandene Ordner und Dateien lesen"]
    L --> E{"Für jeden lokalen Unterordner rekursiv:<br/>Ordner mit gleichem Namen im Hub?"}
    E -->|ja| R[Vorhandenen Ordner verwenden]
    E -->|nein| N[POST /folders: Ordner anlegen]
    R --> X{"Für jede unterstützte Datei:<br/>Datei mit gleichem Namen und Typ im Hub?"}
    N --> X
    X -->|ja| U["PATCH /files/{key}: Inhalt aktualisieren"]
    X -->|nein| P[POST /files: Datei anlegen]
    U --> V[POST /versions: Version mit Zeitstempel anlegen]
    P --> V
```

Versionsvergleich im Hub (**Compare versions**):

![Versionsvergleich im Hub](images/compare-with-versions.png)


## Voraussetzungen

- `bash` (z. B. Git Bash), `curl`, `jq` >= 1.6
- Env-Datei neben dem Skript (`.env-seperate-folders` bzw. `.env-with-versions`), Vorlage: `.env.example`.
  Enthält das Client Secret

### Werte in der Env-Datei

| Variable | Pflicht | Bedeutung / wo zu finden |
|---|---|---|
| `CAMUNDA_CONSOLE_CLIENT_ID` | ja | Client ID der API-Credentials (siehe unten) |
| `CAMUNDA_CONSOLE_CLIENT_SECRET` | ja | Client Secret der API-Credentials (SaaS: wird nur einmal angezeigt) |
| `CAMUNDA_HUB_PROJECT_KEY` | ja | Projekt im Hub öffnen, Key aus der URL: `…/workspaces/<workspaceKey>/projects/<projectKey>` |
| `CAMUNDA_HUB_FOLDER_KEY` | nein | Zielordner im Projekt; Ordner im Hub öffnen, Key aus der URL. Leer = Projekt-Root |
| `CAMUNDA_OAUTH_URL` | nur Self-Managed | Token-Endpoint des IdP, z. B. `http://localhost:18080/auth/realms/camunda-platform/protocol/openid-connect/token` |
| `CAMUNDA_HUB_URL` | nur Self-Managed | Hub API, z. B. `http://localhost:8070/api/v2` (docker-compose-hub) |
| `CAMUNDA_CONSOLE_OAUTH_AUDIENCE` | nein | Nur setzen, wenn der IdP eine Audience verlangt. SaaS-Default `api.cloud.camunda.io` greift automatisch |

Ohne `CAMUNDA_OAUTH_URL`/`CAMUNDA_HUB_URL` laufen die Skripte gegen SaaS.

### API-Credentials anlegen

Benötigte Berechtigungen auf der **Hub API**: `create` und `update`, für `upload-with-versions.sh`
zusätzlich `read` (liest vorhandene Ordner/Dateien).

- **SaaS** (Rolle Admin nötig): Camunda Hub → **Organization → Manage organization → Administration API →
  Create new credentials** → Zugriff auf **Hub API** mit den Berechtigungen oben → Client ID/Secret übernehmen.
- **Self-Managed**: Management Identity (docker-compose: http://localhost:8084) → **Applications → Add application**
  (Typ M2M) → unter **Access to APIs** die **Hub API** mit den Berechtigungen oben zuweisen → Client ID/Secret
  übernehmen. Eine Audience ist nicht nötig, die Berechtigung fügt `web-modeler-public-api` automatisch ins Token ein.

### Verbindung prüfen

```bash
set -a; . ./.env-seperate-folders; set +a
TOKEN=$(curl -sSf -X POST "$CAMUNDA_OAUTH_URL" \
  --data-urlencode grant_type=client_credentials \
  --data-urlencode "client_id=$CAMUNDA_CONSOLE_CLIENT_ID" \
  --data-urlencode "client_secret=$CAMUNDA_CONSOLE_CLIENT_SECRET" \
  | jq -er .access_token)
curl -H "Authorization: Bearer $TOKEN" "$CAMUNDA_HUB_URL/info"
```

Antwort mit `version`/`authorizedOrganization` = Token und Audience ok. 401 = Audience fehlt (Hub-API-Berechtigung
fehlt), 403 = Berechtigung (`create`/`read`/`update`) fehlt.
