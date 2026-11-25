# opencode als umschaltbare Alternative zu Claude Code — Design

Stand: 2026-11-25 · Status: Ansatz freigegeben (Gespräch), Spec zur Review

## Ziel

opencode (CLI, v2) steht im `dev`-Workflow gleichberechtigt neben Claude Code:
Es kann den Platz neben Neovim einnehmen, und der Wechsel zwischen beiden ist
jederzeit möglich, auch mitten in der Arbeit, ohne dass ein Gespräch verloren
geht.

**Warum:** Der Nutzer will eine Alternative zu Claude Code, zu der er wechseln
und von der er jederzeit zurückwechseln kann.

**Erfolgskriterien**

- `./install.sh` installiert opencode auf macOS und allen unterstützten
  Linux-Distributionen; der zweite Lauf ändert nichts.
- `dev -o <repo>` startet die Session mit opencode neben Neovim, `dev <repo>`
  wie bisher mit Claude.
- `Ctrl-a a` tauscht in einer laufenden Session den Agenten neben Neovim. Das
  Layout (Seitenverhältnis, nebeneinander/übereinander) bleibt gleich. Nochmal
  drücken holt den vorherigen Agenten zurück: derselbe Prozess, dasselbe
  Gespräch.
- opencode führt die Kommandos nicht aus, die `claude/hooks/guard-bash.sh`
  heute blockiert, auch dann nicht, wenn ein Repo eigene
  opencode-Berechtigungen mitbringt.

## Nicht im Umfang

- Neovim-Anbindung für opencode (Auswahl senden, Diffs als Buffer). Die
  `<leader>k`-Tasten bleiben Claude-only. opencode dokumentiert dafür nur
  `opencode acp`; das ist ein eigenes Vorhaben.
- Ein `opencode`-Shell-Wrapper analog zur `claude`-Funktion (Warnung bei
  doppelter Session, `--continue`). Sessions nimmt man in opencode selbst
  wieder auf (`/sessions`).
- Modell- und Provider-Wahl für opencode. Die Anmeldung macht der Nutzer einmal
  pro Maschine von Hand, wie bei `claude`.
- Ein dauerhafter Standard-Agent pro Maschine (z. B. per Umgebungsvariable).
- Mehr als zwei Agenten.

**Anti-Ziele**

- Der Claude-Pfad darf sich nicht ändern: `dev <repo>` ohne `-o` verhält sich
  exakt wie heute.
- Der opencode-Installer darf `~/.zshrc` und andere Shell-Dateien nicht
  anfassen. `PATH` verwaltet dieses Repo selbst.
- Kein Umschalten durch Beenden und Neustarten: Der verlassene Agent läuft
  weiter.

## Rahmenbedingungen

Aus der opencode-Dokumentation (v2, gelesen am 2026-11-25):

- Installation: `curl -fsSL https://opencode.ai/v2/install | bash`. Das Skript
  installiert nach `~/.opencode/bin` und kennt `--no-modify-path`.
- Start der TUI: `opencode` im Projektverzeichnis. Standardmäßig hängen sich
  alle Clients an einen gemeinsamen Hintergrund-Server pro Benutzer
  (`opencode service start|stop|restart|status`).
- Globale Config: `~/.config/opencode/opencode.json(c)`.
- Regeln: Ohne `~/.config/opencode/AGENTS.md` liest opencode
  `~/.claude/CLAUDE.md`. Diese Datei verlinkt der Installer schon.
- Berechtigungen: geordnete Liste `permissions` mit `action`
  (`shell`, `read`, `edit` …), `resource` (Glob mit `*` und `?`) und `effect`
  (`allow`/`ask`/`deny`). Die letzte passende Regel gewinnt. Bei
  zusammengesetzten Shell-Kommandos wird jedes Teilkommando einzeln geprüft.
  Projekt-Configs und Agenten-Definitionen hängen ihre Regeln hinten an und
  können eine globale `deny`-Regel damit wieder aufheben.
- Richtlinien: eigene Liste `policies`, z. B.
  `{"action": "tool.use", "resource": "shell:git push *", "effect": "deny"}`.
  Ein Treffer bricht mit „Blocked by configuration policy“ ab, ohne Rückfrage.
  Globale Richtlinien schlagen Projekt-Config, Agenten-Regeln und gespeicherte
  „Allow always“-Freigaben.
- Formatierung: `"formatter": true` schaltet die eingebauten Formatter ein;
  sie laufen nach `write`/`edit`/`patch`.
- MCP: Remote-Server mit Header aus der Umgebung, `{env:NAME}`.

Am installierten Binary geprüft (v2.4.1 auf diesem Mac):

- `opencode --version` gibt `opencode v2.4.1` aus; `tool_version` liest das.
- Anmeldung: `opencode auth login`.
- Schon `--version`/`--help` legt leere Verzeichnisse an
  (`~/.config/opencode`, `~/.local/share/opencode`, `~/.cache/opencode`,
  `~/.local/state/opencode`). Ein Hintergrund-Server startet dabei nicht.
- Auf diesem Mac wurde opencode am 2026-11-25 mit dem offiziellen Skript ohne
  `--no-modify-path` installiert. Davon steht eine `PATH`-Zeile in `~/.zshrc`
  (Zeilen 125–126). Der Installer dieses Repos fasst sie nicht an.

Aus einem Versuch auf einem privaten tmux-Server (tmux 3.7c, mit der
`.tmux.conf` aus dem Repo):

- `swap-pane -d -s <geparkt> -t <sichtbar>` tauscht zwei Panes über
  Fenstergrenzen hinweg; Position und Größe im `edit`-Fenster bleiben erhalten.
- Pane-Optionen (`set-option -p @agent …`) wandern mit dem Pane und lassen sich
  per `list-panes -f '#{!=:#{@agent},}'` filtern.
- `Ctrl-a v` funktioniert nach dem Tausch unverändert.
- `Ctrl-a a` ist frei.

## Ansätze

| | Ansatz | Abwägung |
|---|---|---|
| A | Wahl beim Start: `dev -o` | Kleinste Änderung. Wechsel in der laufenden Session nur von Hand (Agent beenden, anderen starten, Gespräch wieder aufnehmen). |
| **B** | **Umschalt-Taste in der laufenden Session** | Der verlassene Agent läuft geparkt weiter, Zurückwechseln landet im selben Gespräch. Kostet etwas tmux-Logik und den Speicher von zwei Agenten, sobald beide benutzt werden. |
| C | Eigenes opencode-Fenster | Fast keine Logik (`Ctrl-a 2`). opencode sitzt aber nie neben Neovim. |

**Gewählt: B** (Entscheidung des Nutzers). Nur dort gilt „jederzeit zurück“,
ohne den Platz im Gespräch zu verlieren. `dev -o` aus A ist als Startwahl
enthalten.

## Design

### 1. Installation

- `install.sh`: neue Funktion `install_opencode`, aufgerufen direkt nach
  `install_claude`. Ist `opencode` auf dem `PATH` (mit `~/.opencode/bin`
  vorangestellt), meldet sie die Version; sonst
  `curl -fsSL https://opencode.ai/v2/install | bash -s -- --no-modify-path`.
  Gleicher Weg auf macOS und Linux, nichts gepinnt.
- `.zsh-tools`: `~/.opencode/bin` kommt auf den `PATH`, nach demselben Muster
  wie `~/.local/bin`.
- `link_configs`: `opencode/opencode.json` → `~/.config/opencode/opencode.json`
  und `bin/dev-agent` → `~/.local/bin/dev-agent`.
- Der Installer legt **kein** `~/.config/opencode/AGENTS.md` an, sonst greift
  der Rückfall auf `~/.claude/CLAUDE.md` nicht mehr.
- `platform_finish` (macOS und Linux): Die Abschlussmeldung nennt zusätzlich
  die einmalige opencode-Anmeldung.

### 2. opencode-Konfiguration (`opencode/opencode.json`)

Reines JSON ohne Kommentare, damit die Tests es mit `jq` lesen können.

- **`permissions`** regeln den Alltag, in dieser Reihenfolge (die letzte
  passende Regel gewinnt):
  1. `shell` `*` → `ask`.
  2. `allow`-Regeln, die die `Bash(...)`-Einträge aus
     `claude/settings.json` spiegeln (`pnpm lint`, `git status`, `rg` …).
- **`policies`** sind der Wächter (`action: tool.use`, `effect: deny`). Ein
  Repo kann sie nicht aufheben, wie bei Claudes Hook:
  1. `shell:…` für die Kommandos, die `guard-bash.sh` blockiert.
  2. `read:…` für `.env`, `.env.*`, `*.pem`, `id_rsa*` und alles unter
     `~/.ssh`, wie die `Read(...)`-Einträge unter `deny` in
     `claude/settings.json`, dazu `*.key`, `*.p12`, `id_ed25519*`,
     `id_ecdsa*` und `~/.zsh-secrets`.
  3. `shell:…` für Kommandos, die diese Dateien nennen (`cat .env`,
     `cat ".env"`, `cat <.env`, `source ~/.zsh-secrets` …). Das deckt die
     üblichen Formen ab, ist aber keine Garantie; gequotete `.key`-Pfade sind
     nicht erfasst, damit `rg "event.key" src` erlaubt bleibt.
- **`formatter`: `true`**. Das ersetzt `format-file.sh`; es gilt das Verhalten
  der eingebauten Formatter.
- **`mcp.servers.context7`**: Remote-Server `https://mcp.context7.com/mcp`,
  `oauth: false`, Header `CONTEXT7_API_KEY` aus `{env:CONTEXT7_API_KEY}`.

Die `shell:`-Richtlinien müssen diese Tabelle erfüllen. Sie ist die Abnahme,
die genauen Globs wählt der Builder. Die Fixture `test/fixtures/guard-cases.tsv`
führt sie zeilenweise; Zeilen der Art `shell` prüft der Test auch gegen
`guard-bash.sh`, Zeilen der Art `shell-opencode` nur gegen die Richtlinien,
weil Claudes Hook sie nicht abdeckt (etwa die Dateinamen-Sperren).

| Kommando | Ergebnis |
|---|---|
| `pnpm db:push`, `pnpm run db:reset`, `npx db:seed`, `yarn db:deploy`, `bun run db:migrate:apply`, `npm run db:migrate:deploy` | deny |
| `cd apps/web && pnpm db:push` | deny |
| `prisma db push`, `npx prisma migrate deploy`, `prisma migrate reset`, `drizzle-kit push` | deny |
| `git commit --no-verify -m x`, `git push --no-verify` | deny |
| `psql -c "DROP TABLE x"`, `psql -c "truncate x"`, `psql -c "delete from x"`, `psql -c "ALTER TABLE x …"` | deny |
| `pnpm db:generate`, `pnpm db:studio`, `prisma generate`, `git commit -m x`, `git push`, `rg db:push` | nicht deny |

Bekannte Abweichung: Globs kennen keine Groß-/Kleinschreibung-Ignorierung. Die
`psql`-Regeln decken klein- und großgeschriebene SQL-Schlüsselwörter ab;
gemischte Schreibweise (`DrOp`) fällt durch die Richtlinie und landet bei
`ask`, weil `psql` nicht freigegeben ist. Globs dürfen breiter sein als die Regexe in
`guard-bash.sh`, solange die Zeile „nicht deny“ erfüllt bleibt.

### 3. `dev`

- Aufruf: `dev [-v|-h] [-o] <dir>`, Flags in beliebiger Reihenfolge.
  `-o` startet opencode im Agenten-Pane, ohne `-o` startet Claude.
- `dev` tippt wie bisher das Startkommando in eine Shell (`claude --ide` bzw.
  `opencode`), damit nach dem Beenden des Agenten eine Shell bleibt.
- `dev` markiert das Agenten-Pane mit der Pane-Option `@agent`
  (`claude` oder `opencode`).
- Existiert die Session schon: `dev <repo>` hängt sich unverändert an.
  `dev -o <repo>` schaltet vorher auf opencode um, falls gerade Claude neben
  Neovim sitzt.

### 4. Umschalten: `Ctrl-a a`

`.tmux.conf`: `bind a run-shell '~/.local/bin/dev-agent toggle'`. Die Logik
liegt im Skript `bin/dev-agent` (bash), nicht in der tmux-Config.

Verhalten:

- **Erster Druck:** Der andere Agent existiert noch nicht. Das Skript legt in
  der Session ein Fenster im Hintergrund an (Verzeichnis der Session), tippt
  dort das Startkommando des anderen Agenten ein, markiert das Pane mit
  `@agent` und tauscht es mit dem Agenten-Pane neben Neovim.
- **Jeder weitere Druck:** Die beiden Panes tauschen die Plätze.
- Das geparkte Fenster heißt immer wie der Agent, der gerade darin sitzt
  (`claude` oder `opencode`). Die Fensterliste in der Statuszeile zeigt damit,
  wer geparkt ist.
- Nach dem Tausch ist das `edit`-Fenster ausgewählt und der Fokus liegt auf dem
  Agenten-Pane. Die Taste wirkt aus jedem Fenster der Session.
- Der geparkte Agent läuft weiter, auch eine laufende Aufgabe.

Sonderfälle:

- Geparktes Pane wurde geschlossen → wie erster Druck, der Agent startet neu.
- Session von vor dieser Änderung (kein Pane trägt `@agent`): Hat das
  `edit`-Fenster genau zwei Panes, gilt das zweite als Claude und wird
  markiert; danach läuft der Tausch normal. `install.sh` lädt die tmux-Config
  in laufende Sessions nach, die Taste soll dort also sofort funktionieren.
  Dasselbe gilt für `dev -o` auf einer solchen Session.
- Kein Agenten-Pane neben Neovim (keine `dev`-Session, oder das Pane wurde
  geschlossen) → Meldung in der tmux-Statuszeile, sonst passiert nichts.
- Der andere Agent ist nicht installiert → „command not found“ steht im Pane.
  Keine Sonderbehandlung.

### 5. Neovim und Regeln

- `nvim/init.lua` bleibt unverändert. Dateien, die opencode schreibt, lädt
  Neovim über `autoread` und `focus-events` nach, wie bei Claude.
- claudecode.nvim bleibt mit Claude verbunden, auch wenn Claude geparkt ist:
  `<leader>ks` schickt die Auswahl dann an den geparkten Claude.
- `claude/CLAUDE.md`: Der Context7-Absatz nennt heute nur die Tool-Namen des
  Claude-Plugins. Er wird so umformuliert, dass er für beide Agenten stimmt.

## Tests

Reihenfolge wie im Repo üblich: erst der fehlschlagende Test, dann der Code.

- **`test/dev.sh`** (privater tmux-Server, Stubs für `nvim`, `claude` und neu
  `opencode`; `dev-agent` wird ins Test-`HOME` verlinkt):
  - `dev -o` startet opencode im Agenten-Pane, `dev` ohne Flag Claude.
  - `-o` und `-v`/`-h` funktionieren in beiden Reihenfolgen.
  - `Ctrl-a a` ist gebunden.
  - Erster Druck: opencode sitzt neben Neovim, Claude ist geparkt, das geparkte
    Fenster heißt `claude`, Neovim behält ~55 % Breite.
  - Zweiter Druck: dasselbe Claude-Pane (gleiche Pane-ID) sitzt wieder neben
    Neovim, das geparkte Fenster heißt `opencode`.
  - Tausch nach `Ctrl-a v` behält das gestapelte Layout.
  - Die Taste wirkt aus dem `shell`-Fenster.
  - In einer Session ohne Agenten-Pane entsteht kein neues Fenster.
  - Geschlossenes geparktes Pane: Der nächste Druck startet es neu.
  - `dev -o` auf einer bestehenden Claude-Session schaltet um.
  - Session ohne `@agent`-Markierung (wie von der alten `dev`-Version
    angelegt): Die Taste übernimmt das zweite Pane als Claude und tauscht.
- **`test/unit.sh`**:
  - `opencode/opencode.json` ist gültiges JSON.
  - Jede Zeile der Wächter-Tabelle oben, geprüft gegen die
    `shell:`-Richtlinien aus der Datei mit einem Glob-Vergleich in bash, und
    dieselben Zeilen gegen `guard-bash.sh` (das Skript hat bisher keinen
    Test). So laufen beide Wächter nicht auseinander.
  - Der Wächter steht unter `policies`, nicht unter `permissions`.
  - `install_opencode` überspringt die Installation, wenn `opencode` da ist.
- **`test/verify.sh`**: `opencode` ist auf dem `PATH`,
  `~/.config/opencode/opencode.json` und `~/.local/bin/dev-agent` sind
  verlinkt.
- **`test/linux.sh`**: alle fünf Distributionen; der zweite Lauf bleibt ohne
  rote Meldung.
- **`test/lint.sh`**: shellcheck auch über `bin/dev-agent`.
- **Von Hand, einmal, mit echtem opencode** (braucht die Anmeldung des
  Nutzers, also ein Halt im Plan): In einem Wegwerf-Repo den Agenten bitten,
  `git commit --no-verify` auszuführen und eine `.env` zu lesen. Erwartet ist
  beide Male „Blocked by configuration policy“. Das Ergebnis gehört in die
  Abschlussmeldung.

## Dokumentation

README: Einleitung, Install-Liste und einmalige Anmeldung, „Daily workflow“
(`dev -o`, `Ctrl-a a`, geparkter Agent arbeitet weiter und teilt sich den
Arbeitsbaum mit dem sichtbaren), „Memory budget“ (zwei Agenten, der
opencode-Hintergrund-Server läuft nach Session-Ende weiter und endet mit
`opencode service stop`), Tabelle „What's inside“ (`opencode/opencode.json`,
`bin/dev-agent`). Kopfkommentar in `install.sh` und der Kommentar über `dev`
in `.zsh-tools`.

## Dem Builder überlassen

- Die genauen Globs der `permissions`-Regeln, solange die Wächter-Tabelle gilt.
- Aufbau von `bin/dev-agent` und wie es das `edit`-Fenster und das geparkte
  Fenster wiederfindet.
- Wie die Stubs in `test/dev.sh` Claude und opencode unterscheidbar machen.
- Wortlaut von README, Abschlussmeldung und Context7-Absatz.

Beim Test von Hand zu bestätigen. Die Angaben stammen aus der Doku und sind
noch nicht am laufenden opencode geprüft:

- `read:`-Muster vergleichen projektrelative Pfade, `*` überspringt auch `/`,
  ein führendes `~` wird aufgelöst.
- Ein nicht gesetztes `{env:CONTEXT7_API_KEY}` wird zur leeren Zeichenkette,
  opencode startet trotzdem. Falls nicht: den MCP-Block aus der Config nehmen
  und die Einrichtung im README beschreiben.

## Festlegungen ohne Rückfrage

Diese Punkte hat nicht der Nutzer entschieden, sondern der Autor dieses
Dokuments. Sie sind beim Review zu bestätigen oder zu ändern.

1. opencode übernimmt Claudes Haltung zu Shell-Kommandos: nachfragen, außer
   bei der gespiegelten Freigabeliste.
2. Der Wächter wird als globale `policies` in der Config nachgebaut. Als
   `permissions`-Regeln könnte ein Repo ihn aufheben; ein Plugin, das
   `guard-bash.sh` aufruft, bräuchte die Plugin-API. Ein gemeinsamer Test hält
   beide Wächter synchron.
3. Context7 wird für opencode als MCP-Server mitkonfiguriert, weil die
   globalen Regeln den Agenten anweisen, es zu benutzen.
4. Taste `Ctrl-a a`, Flag `-o`, Skript unter `~/.local/bin/dev-agent`.
5. Nach dem Umschalten liegt der Fokus auf dem Agenten-Pane.
6. Wurde das Agenten-Pane neben Neovim geschlossen, meldet die Taste das nur
   und baut nichts wieder auf.
7. `dev -o` auf einer bestehenden Session schaltet um, `dev` ohne Flag lässt
   sie, wie sie ist.
8. Sessions von vor dieser Änderung werden übernommen (zweites Pane im
   `edit`-Fenster gilt als Claude), statt einen Neustart der Session zu
   verlangen.
9. Der Wächter von opencode ist strenger als Claudes Deny-Liste: Er sperrt
   zusätzlich `*.key`, `*.p12`, `id_ed25519*`, `id_ecdsa*` und
   `~/.zsh-secrets`.
10. Shell-Kommandos, die solche Dateien nennen, werden verweigert, nicht
    nachgefragt (etwa `cp .env.example .env`); der Entwickler führt sie selbst
    aus.
