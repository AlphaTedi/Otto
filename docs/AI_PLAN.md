# Piano — "AI powers" in Otto con l'abbonamento dell'utente

## Contesto

Marcello vuole portare l'AI dentro Otto senza che Otto paghi token, sul modello di **Current.app**: Otto usa l'AI che l'utente ha già, con il suo piano. I due casi d'uso guida:

1. **Parlare a Otto.** Dici a voce cosa resta aperto e cosa va fatto oggi; con ⏎ Otto crea i to-do, ognuno nella sezione giusta e con la data.
2. **Meeting transcript.** Otto registra la riunione, ne tiene la trascrizione e alla fine propone riassunto e to-do.

Le funzioni nascono dall'onboarding e convivono con due esperienze: con l'AI collegata e senza. Tutto avviene su un branch separato, in una cartella separata, e passa su `main` solo quando lo dice Marcello.

### Cosa fa Current.app (verificato nel bundle, v0.2.17)

**Non ha chiavi proprie: lancia le CLI che l'utente ha già installato e collegato al suo piano.**

- **Come lancia le CLI:**
  - Claude Code: `claude -p --output-format stream-json …`, con tool, slash command e MCP chiusi.
  - Codex: `codex exec --json --skip-git-repo-check --ignore-user-config --ignore-rules -c sandbox_mode="read-only"`.
  - Gemini e OpenCode sono marginali.
- **Come controlla il login senza toccare le credenziali:**
  - Claude: `claude auth status --json`, con `.loggedIn`.
  - Codex: codice d'uscita di `codex login status`.
- **Come fa il login:** scrive uno script `.command` e lo apre nel Terminale con il login della CLI stessa (`claude auth login`, `codex login`). In parole sue: "Current never handles the credentials".
- **La voce non va mai al provider.** La dettatura e l'audio delle riunioni sono trascritti **sul Mac** (Parakeet/FluidAudio). Alla CLI arriva solo il testo.

Su questo Mac:
- `claude` 2.1.283 in `~/.local/bin`, collegato col piano Pro;
- `codex` dentro `/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex`, collegato con ChatGPT, ma non nel PATH: Current non lo troverebbe, Otto sì.

### Vincoli che contano

- **Anthropic:** i termini vietano alle app di terzi di offrire il login Claude.ai o di instradare richieste sui piani Pro/Max. Lasciano libero l'utente di usare il binario Claude Code non modificato col proprio abbonamento. Otto che lancia il `claude` dell'utente è la stessa zona grigia in cui sta Current; Marcello ha scelto di fare come Current.
  - Mitigazione: Otto non legge, non salva e non passa mai token; usa il binario così com'è.
  - Se un giorno serve la via pulita, Claude con API key.
- **OpenAI:** c'è un programma ufficiale, "Sign in with ChatGPT", per app **open-source e locali**, e Otto è MIT e pubblico. È la via d'uscita se lanciare la CLI diventasse un problema (fase 6).
- **Nessuna trascrizione dai piani:** l'audio non passa da questi canali, quindi la trascrizione è sempre locale.
- **Hardware nuovo:** il Mac adesso è arm64 con macOS 26.2, non più l'Intel del 2018. Disponibili SpeechAnalyzer e il modello on-device di Apple (FoundationModels): vanno aggiornati CONTEXT.md §5 e la memoria.
- **Target macOS 13:** sul 26 si usa SpeechAnalyzer; dal 13 al 25 `SFSpeechRecognizer` on-device. Per l'audio degli altri in riunione serve un Core Audio process tap, cioè macOS 14.2 o più recente: sotto c'è solo il microfono.
- **Lavoro già fatto da recuperare:** la dettatura a voce era stata costruita e poi cancellata. Si ripesca da git: `git show aab586f^:NotchSnap/Voice/…` (`VoiceTranscriber`, `BrainDumpParser`, `VoiceCaptureController`, `VoiceCaptureView`). Le lezioni di CONTEXT §5 restano valide:
  - microfono e riconoscimento vocale sono due permessi distinti;
  - il tap di `AVAudioEngine` va gestito `nonisolated`.

## Fase 0 — Branch e cartella separati

1. Su `main`, commit delle modifiche in corso: pallini sezioni, demo mode, card nuova sezione, skill verify, CONTEXT. Il riordino di `project.pbxproj` resta fuori. Niente push.
2. `git worktree add ~/Otto-ai -b experiments/ai` (il vecchio branch `experiments` è già tutto in main). Tutto il lavoro AI si fa lì; `~/Otto` resta su `main`.
3. **Per provarlo:**
   - `Scripts/lab.sh --seed --run` dal worktree. Installa **Otto Lab**, che ha bundle id `com.notchsnap.app.lab`, dati e permessi suoi.
   - Il microfono va concesso a Otto Lab, non a Otto.
   - Si tiene aperta una copia alla volta, perché le scorciatoie globali sono le stesse.
   - Il Debug da Xcode del worktree userebbe invece i dati veri.
4. Ogni funzione sta dietro `AIExperiment`: Debug e Lab, chiave `aiPowers`, stesso schema di `NewSpaceCardExperiment`.

## Architettura

Nuove cartelle di funzione, da registrare in `docs/ARCHITECTURE.md`.

### `Otto/AI/` — il motore (CLI dell'utente)

- **`AIEngine`:** `.claude`, `.codex`, con nome, icona, comando di login e piano mostrato.
- **`EngineLocator`:**
  - **Dove cerca:** PATH, `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, più il Codex dentro ChatGPT.app e la copia di Claude Code in `~/Library/Application Support/Claude/claude-code/*`. Un'app GUI non eredita il PATH della shell.
  - **Cosa legge:** versione e stato del login con i comandi di Current. Solo i campi non segreti: `loggedIn`, `authMethod`, `subscriptionType`.
- **`AIConnection` (ObservableObject, singleton):**
  - `engines: [EngineStatus]`;
  - `chosen: AIEngine?`, persistito in `AppSettings` con la sua riga `decodeIfPresent`;
  - `isPowered`: c'è un motore scelto, installato e collegato. **È l'unico interruttore che divide le due esperienze.**
  - Ricontrolla lo stato all'avvio, quando l'app torna attiva e dopo un login.
- **`signIn(engine)`:** come Current, uno script `.command` temporaneo aperto nel Terminale con `claude auth login` o `codex login`. Quando l'app torna attiva, Otto rilegge lo stato.
- **`AIRunner` — una richiesta, testo in, JSON out, mai tool:**
  - **Claude:**
    - lancio: `claude -p --output-format json --model haiku --tools "" --strict-mcp-config --disable-slash-commands --append-system-prompt <istruzioni>`, prompt su stdin;
    - cartella di lavoro: una dir temporanea vuota.
  - **Codex:**
    - lancio: `codex exec --json --ephemeral --skip-git-repo-check --ignore-user-config --ignore-rules -s read-only --output-schema <schema.json> -o <out>`, con `model_reasoning_effort=low`;
    - cartella di lavoro: anche qui una dir temporanea vuota.
  - **Controllo del processo:**
    - `Process` fuori dal main actor, timeout di 45 s;
    - si può annullare con Esc;
    - stderr catturato per gli errori (non loggato altrove);
    - `--version` in cache.
  - **Lettura della risposta:** sempre JSON validato contro un tipo Swift. Se il JSON non è valido, si riprova una volta; poi vale il fallback locale.
- **`AITasks` — le funzioni, come chiamate pure sopra `AIRunner`:**
  - `extractTodos(transcript:, sections:, now:) -> [ProposedTodo]` (`title`, `sectionID?`, `dueDate?`, `steps`);
  - `summarizeMeeting(transcript:, notes:, meeting:) -> MeetingDigest` (`summary`, `decisions`, `actionItems` con titolo, frase d'origine e data);
  - `answer(question:, openTodos:) -> String` (fase 5).
- **Livelli di ripiego, come in `NoteTitler`:**
  1. CLI dell'utente;
  2. modello on-device di Apple (FoundationModels, macOS 26) quando c'è;
  3. regole (`BrainDumpParser`, `NLDateParser`, `ActionItemDetector`).

  Così senza AI la funzione resta utile, solo meno brava.
- **Privacy:** la regola scritta in `NoteTitler.swift` vale per tutto.
  - Un modello in rete va dichiarato e ha il suo interruttore.
  - Si manda solo il testo necessario (trascrizione, nomi delle sezioni, titoli aperti), mai file o allegati.
  - La telemetria conta solo gli eventi (`aiTaskRun(kind, engine, ok)`), mai i contenuti. `docs/TELEMETRY.md` e la pagina privacy vanno aggiornati.

### `Otto/Voice/` — la voce, sempre locale

- **`Transcriber` (protocollo, testo in diretta + finale):**
  - `SpeechAnalyzer`/`SpeechTranscriber` su macOS 26;
  - `SFSpeechRecognizer` con `requiresOnDeviceRecognition` dal 13 al 25.
- **`MicCapture`:** `AVAudioEngine`, recuperato da `VoiceTranscriber`.
- **`MeetingAudioCapture`:**
  - microfono ("Io") più audio di sistema ("Altri") via Core Audio process tap (`CATapDescription`, macOS 14.2+);
  - due flussi trascritti separati, uniti per tempo;
  - sotto 14.2 solo microfono, detto chiaramente.
- **Permessi e firma:**
  - `com.apple.security.device.audio-input` in `Config/Otto.entitlements`;
  - in `Config/Info.plist`: `NSMicrophoneUsageDescription`, `NSSpeechRecognitionUsageDescription`, `NSAudioCaptureUsageDescription`, tutte con la promessa "l'audio non lascia il Mac";
  - la riga corrispondente nel controllo degli entitlement di `Scripts/release.sh` (righe ~189–196).
  - Senza l'entitlement il microfono viene negato in silenzio (memoria "silent permission denial").
  - I permessi si chiedono al primo uso, non nell'onboarding.

## Le funzioni, in ordine di consegna

### Fase 1 — Motore e pagina AI (fondamenta)

- `Otto/AI/` come sopra.
- **Settings › Connections › "AI"** (nuova `SettingsSection`: `title`, `keywords`, `icon`, `tileColors`, `page(for:)`):
  - per ogni motore: stato (non installato / installato / collegato · piano), Sign in, Usa questo;
  - scelta del modello;
  - "Prova" (una richiesta finta);
  - testo sulla privacy;
  - un interruttore per funzione.
- **Debug:** comandi `ai-status`, `ai-extract <testo>`, `ai-digest <file>` in `DebugDriver`, per verificare senza microfono.

### Fase 2 — Parlare a Otto → to-do

- **Dove si attiva:**
  - un microfono nella prima riga, nello slot di destra quando il campo è vuoto (al posto del tasto ↵): `DockFirstRowChrome` in `Todos/Dock/DockFirstRow.swift`, `InlineDraftRow` nei floating panels;
  - da tastiera, **⇧⌘V** (on/off, decisione del 25/07) in `TodoBrowsingKeyHandler.handle`.
- **Mentre parli:** la riga diventa "In ascolto", con la trascrizione in diretta, il livello e il timer. Esc annulla, ⏎ chiude.
- **Dopo:**
  1. `AITasks.extractTodos` restituisce una **lista di proposte** sopra la lista.
  2. Ogni proposta ha titolo, chip della data e pallino della sezione.
  3. Su ogni proposta: Space la esclude, ⏎ la modifica, ←/→ cambia sezione.
  4. **⏎ conferma tutto**, Esc scarta.
  5. Si crea tutto con `TodoStore.addItem(title:collectionID:dueDate:)`, una sola animazione.
  6. Ogni to-do ha la data nel titolo come `commitDraft` (`NLDateParser.token`) e i passi in `checklist`.
- **Senza AI:** stessa interfaccia, divisione a regole (`BrainDumpParser`). Tutto finisce nella sezione attiva e nel piede c'è una riga "Collega ChatGPT o Claude per smistare in sezioni e date".
- **Siri e Shortcuts:** App Intent `AddTodosFromTextIntent` in `Otto/Intents/TodoIntents.swift`, che passa dallo stesso `TodoStore`.

### Fase 3 — Onboarding e le due esperienze

- **Nuovo step `.ai`** tra `.permissions` e `.done` in `Onboarding/OnboardingModel.swift`. Va aggiunto anche in:
  - `progress`;
  - i due switch di `OnboardingFlow.swift`;
  - `OnboardingSteps.swift` (`title`, `body`, `primaryTitle`, `onboardingGlows`);
  - l'enum degli step nella telemetria.
- **A sinistra:**
  - "Porta la tua AI": una riga per motore rilevato, con `OBPermissionRow`, stato e Sign in o "Usa";
  - se non c'è nessuna CLI, il link per installarne una;
  - "Più tardi" sempre visibile.
- **A destra:** un'anteprima disegnata, nel solito stile (`OnboardingPreviews.swift`), di voce → proposte smistate nelle sezioni.
- **Tour:** nuova voce `DiscoverItem.voice`.
- **Dentro l'app, un solo stato (`AIConnection.isPowered`) decide:**
  - **senza AI:** dettatura e trascrizione restano, con regole; dove l'AI farebbe di più c'è un richiamo discreto e chiudibile verso Settings › AI;
  - **con AI:** smistamento in sezioni e date, riassunti, Ask.

  Niente schermate bloccate e niente lucchetti.

### Fase 4 — Meeting transcript

- **Dove:**
  - nella nota della riunione (spazio Calendar), un tasto **Registra** in `MeetingContextControls` (`Notes/MeetingNotes.swift`), più il tasto **R** nel ramo `meetingFocus == 3`;
  - nella notch, lo stesso tasto in `DockEditorBar` (`Todos/Dock/DockNoteEditor.swift`);
  - sulla card della riunione (`PanelMeetingCard`) solo dopo l'inizio, e solo se Marcello lo vuole: oggi la card ha solo Join e Snooze, per scelta.
- **Durante:**
  - un indicatore rosso nella notch chiusa (timer), così si vede che registra;
  - la trascrizione cresce in una sezione "Trascrizione" piegata in fondo alla nota.
- **Alla fine:**
  1. `AITasks.summarizeMeeting` scrive in testa alla nota Riassunto e Decisioni.
  2. Le azioni diventano proposte in `MeetingTasksView`.
  3. La conferma passa da `TodoStore.addMeetingItem(…, noteID:, phrase:)`: scrittura sincrona e legame con la frase d'origine.
- **Senza AI:** trascrizione più `ActionItemDetector` (oggi spento con `NoteActions.enabled = false`, si riaccende solo qui).
- **Archivio:** la trascrizione sta nella nota e quindi nel mirror Markdown, come chiede il principio 7. L'audio non si conserva.

### Fase 5 — Chiedi a Otto

- Nella prima riga, `?` all'inizio, o la voce, fa una domanda invece di creare un to-do: "cosa mi resta per oggi?".
- `AITasks.answer` riceve solo i to-do aperti (titolo, sezione, data) e risponde in una card sopra la lista.
- Se la risposta propone azioni, compaiono come proposte (fase 2).

### Fase 6 — Dopo, se serve

- **Sign in with ChatGPT ufficiale (OpenAI SIWC):**
  - OAuth PKCE su loopback 127.0.0.1;
  - token nel Keychain;
  - `codex app-server` figlio con `ACCESS_TOKEN`, oppure `/v1/responses`.

  Funziona anche a chi non ha la CLI. Da valutare solo se lanciare la CLI dà problemi.
- **Gemini CLI e OpenCode** come motori in più (Current li supporta già).
- **Titoli delle note** via motore, come primo livello di `NoteTitler`.

## Verifica (per ogni fase)

- **Build:**
  - Debug, con `-derivedDataPath` nello scratchpad;
  - Release prima di un merge;
  - `Scripts/lab.sh` per Otto Lab.
- **Senza microfono:**
  - `DebugDriver`: `ai-status` (rilevamento e login), `ai-extract "devo chiamare Luca domani e comprare il latte"` (proposte e sezioni), `ai-digest` su una trascrizione di prova;
  - `panel-render` per gli stati: ascolto, proposte, senza AI, onboarding.
- **Unit test** sul parsing del JSON dei motori e sui fallback (JSON rotto, timeout, CLI assente, login scaduto).
- **A mano, su Otto Lab:**
  - permesso del microfono;
  - dettatura reale in italiano e inglese;
  - una riunione vera su Meet o Zoom con l'audio degli altri;
  - login nel Terminale;
  - l'esperienza intera con l'AI scollegata.
- **Requisiti di sempre:**
  - ogni superficie nuova ha il suo percorso da tastiera (principio 6) e il pannello abbraccia il contenuto (principio 2);
  - i nuovi campi persistiti hanno la loro riga `decodeIfPresent`.

## File principali

- **Nuovi:**
  - `Otto/AI/`: `AIEngine`, `EngineLocator`, `AIConnection`, `AIRunner`, `AITasks`, `AIExperiment`;
  - `Otto/Voice/`: `Transcriber`, `MicCapture`, `MeetingAudioCapture`, più i file recuperati da `aab586f^`.
- **Da toccare:**
  - impostazioni: `Settings/SettingsView.swift`, `App/AppSettings.swift`;
  - onboarding: `Onboarding/OnboardingModel.swift`, `OnboardingFlow.swift`, `OnboardingSteps.swift`, `OnboardingPreviews.swift`;
  - to-do: `Todos/Dock/DockFirstRow.swift`, `Todos/InlineDraftRow.swift`, `Todos/TodoBrowsingKeyHandler.swift`, `Todos/TodoStore.swift` (solo l'uso di `addItem` e `addMeetingItem`);
  - note e riunioni: `Notes/MeetingNotes.swift`, `Todos/Dock/DockNoteEditor.swift`;
  - intents e telemetria: `Intents/TodoIntents.swift`, `Telemetry/Analytics.swift`;
  - config: `Config/Otto.entitlements`, `Config/Info.plist`, `Scripts/release.sh`;
  - documenti: `docs/ARCHITECTURE.md`, `docs/CONTEXT.md` (decision log e hardware), `docs/TELEMETRY.md`.


## Dial kit — EXPERIMENT ONLY, never merged to main

`Otto/DialKit/` is a floating panel (bottom-right, Debug and Otto Lab only) that
stages every new AI screen with sample data: listening, proposals, the call
offer, recording (note and closed notch), summary, failures, Settings › AI.

When `ai-experiments` goes to main, leave out:
- the folders `Otto/DialKit/` and `Otto/LabTools/` (the review toolbar);
- the `LabTools.shared.start()` block in `Otto/App/AppDelegate.swift`.

`Otto/DesignSystem/LabHooks.swift` (`.dsInspect`, `DSTweak.v`, `BreakUI`,
`LabPin`, `.labRefreshable()`) may stay: outside Debug and Otto Lab every hook
compiles to its plain value.

The `stage…` / `clearMeetingAI` hooks in the models are `#if DEBUG || OTTO_LAB`
and may stay or go; nothing else depends on the dial kit.


## Review toolbar — EXPERIMENT ONLY (Otto/LabTools)

A Figma-style bar at the bottom of the screen in Otto Lab: Inspect (⌃⌥I),
Measure (⌃⌥M), Rulers (⌃⌥R), Annotate (⌃⌥A) + Copy for Claude (⌃⌥C), Break UI
(stretched strings ⌃⌥B, extreme to-dos ⌃⌥D), States (the dial kit, ⌃⌥S) and
Tweaks (live design-token knobs with versions, ⌃⌥T).

## Dettatura ovunque + pagina Voce (2026-11-15)

Piano completo: `~/.claude/plans/users-marcellozanetta-downloads-otto-b3-virtual-whale.md`.

- **Push-to-talk:** tieni premuto Fn/🌐 (oppure ⌥ o ⌃ destro), parli, rilasci.
  - La notch resta chiusa e la sua fascia mostra pallino e waveform, poi "Trascrivo".
  - Se il cursore era in un campo di testo, Otto incolla (clipboard + ⌘V, poi ripristina la clipboard precedente).
  - Altrimenti la notch si apre con la card compatta "Nowhere to paste it · Copy".
  - Permessi: Monitoraggio input (il tasto) e Accessibilità (il campo e l'incolla), in Settings › AI › Dettatura e nell'onboarding.
- **Storico:** `TranscriptStore`, solo testo, cancellato dopo 10 giorni; mirror in `Dictation.md`.
- **Pagina Voce:** si apre dalla metà destra del pulsante doppio Notes | Voce, oppure con ⌃⇧D. Ha due tab:
  - **Riunioni:** le note del notetaker, che prima non avevano accesso dal dock;
  - **Dettature:** lo storico.
- **Dial kit:** gruppo "Dictation"; il comando `ptt-text <testo>` simula il rilascio con un testo dato.

## Collegare Claude o ChatGPT (2026-11-21)

- **Funzioni locali sempre attive:** dettatura ovunque, registrazione e trascrizione dei meeting girano sul Mac e non chiedono nessun piano.
- **Il piano (Claude o ChatGPT, tramite la CLI dell'utente) aggiunge l'intelligenza:** smistamento in sezioni e date, riassunti e to-do dei meeting, Ask.
- **Stesso componente, tre posti** (`Otto/AI/AIConnectViews.swift`, stato per motore `AIConnection.step`: Installa → Collega → Usa → Collegato):
  1. **Onboarding:** step `.ai` dopo i permessi (`AIStepContent`, tasti 1/2). Appare solo dove esistono le AI powers; si può sempre proseguire.
  2. **Carosello delle novità:** ultimo passo "Collega la tua AI" (`AIConnectRows`, tasti 1/2). L'id del tour è passato a `ai-powers-3`.
  3. **Inviti nel punto d'uso:** `AIInvite`, chiudibile e ricordato per id. Il primo è sotto un meeting trascritto senza riassunto.
- **Usare o collegare un motore accende le AI powers:** scegliere un motore vale come sì.

### Continua con ChatGPT (2026-11-21)

- **Come funziona:** `Otto/AI/ChatGPTAccount.swift` implementa "Sign in with ChatGPT" per app open source e locali (developers.openai.com/siwc):
  - OAuth con PKCE, con callback su 127.0.0.1:1455;
  - client id assegnato al primo accesso;
  - token nel Portachiavi, con il refresh token che ruota;
  - richieste alla Responses API (`stream: true`, `store: false`, `text.format` json_schema).
- **Nell'app:** è il motore `AIEngine.chatgpt`, il primo tra quelli offerti nei punti di collegamento. Claude Code compare solo se è installato, Codex solo se ha già fatto l'accesso.
- **Stato al 21/11:** l'endpoint `authorize` risponde `400 invalid_authorize_request` anche a una richiesta conforme alla documentazione. L'accesso sembra riservato ai partner ammessi tramite il modulo di interesse di OpenAI. Otto lo controlla prima di aprire il browser e mostra "OpenAI non ha ancora aperto l'accesso con ChatGPT a Otto".
- **Da verificare quando l'accesso sarà aperto:**
  - quale parametro di callback contiene il client id assegnato;
  - se `text.format` json_schema è accettato;
  - la scelta del modello;
  - il logo ufficiale sul bottone.
