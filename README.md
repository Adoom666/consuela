<div align="center">

# Consuela

### Stop talking to a boring glowing orb. Put unhinged cartoon voice assistants directly on your Mac desktop.

**Windowless, transparent cartoon characters that literally walk out onto your screen, roast your thermostat, flip your Home Assistant lights, boss around your [Carnivore.ai](https://carnivore.ai) AI coding agents, and clone any voice 100% locally on Apple Silicon.**

[![Watch Consuela in Action — All 14 Characters with Real Local Voices](docs/screenshots/video-poster.png)](https://adoom666.github.io/consuela/)

**▲ Click the image above to play the action demo in your browser with sound** *(all 14 characters, real local Qwen3-TTS voices, animations, Home Assistant & [Carnivore.ai](https://carnivore.ai))* · [Open Player](https://adoom666.github.io/consuela/) · [Download MP4](https://github.com/Adoom666/consuela/releases/download/v1.2.0/consuela-demo.mp4)

<p>
  <img alt="macOS Apple Silicon" src="https://img.shields.io/badge/macOS-Apple%20Silicon-111216?style=for-the-badge&logo=apple&logoColor=white" />
  <img alt="Local Qwen3-TTS" src="https://img.shields.io/badge/Voice-100%25%20Local%20Qwen3--TTS-5AB2FF?style=for-the-badge" />
  <img alt="Home Assistant" src="https://img.shields.io/badge/Home%20Assistant-Direct%20Control-34D399?style=for-the-badge&logo=homeassistant&logoColor=white" />
  <a href="https://carnivore.ai"><img alt="Carnivore.ai MCP" src="https://img.shields.io/badge/Carnivore.ai-MCP%20Agent%20Links-A78BFA?style=for-the-badge" /></a>
  <img alt="Plugin System" src="https://img.shields.io/badge/Plugins-11%20Ready%20.consuelachar%20Packs-F59E0B?style=for-the-badge" />
</p>

</div>

---

## Why Does This Exist?

Because yelling at Siri to turn off the office lights only to hear *"I found some web results for 'orifice fights'"* is a crime against humanity.

With **Consuela**, you just say a character's name out loud — **"Consuelita!"**, **"Hey Kerry!"**, **"Spaceman!"**, **"Cartkid!"**, **"Doc Ricky!"**, **"Marty!"**, **"Stumpy!"**, **"Donnie!"**, **"Krampus!"**, **"Wizard!"**, **"Sakura!"**, **"Overlord!"**, **"Vex!"**, **"Igor!"** — and an actual borderless cartoon character **walks straight onto your desktop over your windows**, does their signature waiting animation while working (wiping your desktop glass, shredding a fiery thrash-metal solo, ripping a cosmic space bong, munching cheese puffs, dialing a portal gun, biting fingernails, hovering over a big red button, rattling iron chains, swirling a rainbow crystal orb, swirling a bubbling green brain flask), lip-syncs their answer in their own cloned voice, and walks right back off screen.

Mac on mute during a Zoom call? They automatically pop a **comic-book speech bubble** right next to their mouth instead of blowing up your meeting.

![Consuela 14-Character Cast — Consuelita, Kerry Shred, Spaceman, Cartkid, Doc Ricky, Marty, Stumpy, Donnie Deals, Krampus, Cosmic Wizard, Sakura, Lord Malakor, Vex, and Igor](docs/screenshots/hero-cast.png)

---

## Meet the Starter Cast (Built-In)

| Character | Wake Phrase | Vibe | Thinking Animation |
| :--- | :--- | :--- | :--- |
| **Consuelita** | `"Consuelita"` / `"Consuela"` | Deadpan housekeeper. *"No... no... I turn off office lights."* | Wipes your desktop like a dirty window with lemon spray |
| **Kerry Shred** | `"Hey Kerry"` | Thrash-metal guitar legend. *"Hell yeah, lights are dead."* | Headbangs & shreds guitar while inferno flames erupt |
| **Spaceman** | `"Spaceman"` | Deep-voiced stoned astronaut drifting in orbit. *"Whoa... duuude."* | Rips a space bong through his spacesuit with smoke & coughs |

...plus **11 ready-to-import community characters** (`Cartkid`, `Doc Ricky`, `Marty`, `Stumpy`, `Donnie Deals`, `Krampus`, `Cosmic Wizard`, `Sakura`, `Lord Malakor`, `Vex`, `Igor`) waiting in `community-characters/` — and two all-in-one AI skills to conjure literally *anyone* else in 5 minutes!

---

## What It Actually Controls (Pick One or Both)

You don't need a crazy homelab to use this. Flip switches in the native macOS Settings window for whatever you run:

- **Home Assistant Only:** Direct local REST control (`~600ms`) for lights, switches, thermostats, RGB effects/colors, fans, locks, media players — with parallel execution and real state readback so they never lie and say a light turned on when it didn't.
- **[Carnivore.ai](https://carnivore.ai) MCP Only:** Pin any character to a specific **Company → Project → Agent** in [Carnivore.ai](https://carnivore.ai) (or spawn a `+ New Agent` right from Settings). Asleep agents wake up automatically, send progress updates, and report back onto your desktop in character when the job finishes.
- **Both Together (The Dream):** Smart-home commands execute straight against Home Assistant instantaneously; coding, research, and complex asks automatically dispatch to that character's linked [Carnivore.ai](https://carnivore.ai) agent.
- **Bonus — Built-In MCP Server (`mcp_server.py`):** Hook Claude Code, Codex, Antigravity, or [Carnivore.ai](https://carnivore.ai) up to Consuela so your agents can pop a cartoon onto your screen to announce finished builds, failed tests, or tell you a joke.

---

## Crafted Native macOS UI (Zero JSON Editing)

Click the broom icon in your menu bar → **Settings... (`⌘,`)**:

### 1. Clean Connections (Keychain-Locked)
Enable Home Assistant, [Carnivore.ai](https://carnivore.ai), or both. Every token and API key lives strictly in **macOS Keychain** — never plaintext JSON.

![Consuela Settings — Connections](docs/screenshots/settings-connections.png)

### 2. Visual Character Gallery + Instant Voice Demos
Browse built-ins and imported `.consuelachar` plugins as portrait cards, hit **Voice Demo** to hear them talk on the spot, export any character to send to a friend, or drop in a new plugin in one click.

![Consuela Settings — Characters Gallery](docs/screenshots/settings-characters.png)

### 3. Per-Character [Carnivore.ai](https://carnivore.ai) Agent Links (+ New Agent)
Pick a character at the top, browse your live **Companies → Projects → Agents** hierarchy from [Carnivore.ai](https://carnivore.ai), click **Pin** to permanently link them (sleeping agents auto-wake!), or hit **+ New Agent** to spin up a fresh agent right inside any project.

![Consuela Settings — Agent Links](docs/screenshots/settings-agents.png)

---

## Dummyproof 60-Second Install

**Requirements:**
- macOS on **Apple Silicon** (M1/M2/M3/M4 — needed for fast local MLX `Qwen3-TTS` voice cloning)
- Python 3.11+ (`brew install python@3.12`)
- Xcode Command Line Tools (`xcode-select --install`)
- An [OpenRouter](https://openrouter.ai/) API key (uses `google/gemini-2.5-flash-lite` — pennies a month)
- *(Optional)* [Deepgram](https://deepgram.com/) key for ultra-fast ~260ms Flux turn detection (otherwise falls back cleanly to Apple's free on-device Speech Recognition!)

### Step 1 — Clone & Run Setup

```bash
git clone https://github.com/Adoom666/consuela.git
cd consuela
./setup.sh
```

`setup.sh` creates `.venv`, installs the local MLX voice engine, compiles the native Swift/SwiftUI app, and installs `/Applications/Consuela.app`.

### Step 2 — Launch It

```bash
./start.sh
```

*(First launch downloads the local `Qwen3-TTS` MLX weights from Hugging Face once — after that, startup takes a few seconds and voices stream locally at ~370ms TTFA!)*

### Step 3 — Connect Your Stuff

1. Click the **broom icon** in your macOS menu bar → **Settings... (`⌘,`)**.
2. Open **AI Router & Speech Keys** and paste your **OpenRouter API key**.
3. Toggle **Home Assistant** and/or **[Carnivore.ai](https://carnivore.ai) MCP** on, paste your URL + token, click **Test Connection**, and hit **Save & Apply**.
4. Approve macOS Microphone & Speech permissions when prompted — then say **"Consuela!"**, **"Hey Kerry!"**, or **"Spaceman!"** out loud and watch them stroll onto your screen.

> **Tip:** Click the broom icon anytime to pick which monitor they walk out on, left or right edge, adjust their height with the small-to-giant slider, or hit **Hide Character** to send them packing.

---

## Community Character Packs (Download & Import!)

Every character is a single portable `.consuelachar` zip file containing transparent 512px sprites, 100% original local VoiceDesign WAVs, wake words, and personality prompts.

To install any character below: **Download the `.consuelachar` file → Menu Bar → Settings → Characters → Import.** Done. Zero restarts.

| Preview | Character | Wake Phrase | Vibe | Download |
| :---: | :--- | :--- | :--- | :--- |
| <img src="community-characters/cartkid/preview.png" height="84" alt="Cartkid" /> | **Cartkid** | `"Cartkid"` | Bossy, snarky fourth-grader who munches cheese puffs while running your smart home. *"Respect my authority!"* | [cartkid.consuelachar](community-characters/cartkid/cartkid.consuelachar) |
| <img src="community-characters/doc_ricky/preview.png" height="84" alt="Doc Ricky" /> | **Doc Ricky** | `"Doc Ricky"` | Cynical sci-fi genius grandpa dialing his glowing portal gun while roasting your test suite. | [doc_ricky.consuelachar](community-characters/doc_ricky/doc_ricky.consuelachar) |
| <img src="community-characters/marty/preview.png" height="84" alt="Marty" /> | **Marty** | `"Marty"` | Nervous, stuttering sidekick biting his nails while flipping your lights and pinging your agents. *"Aw geez!"* | [marty.consuelachar](community-characters/marty/marty.consuelachar) |
| <img src="community-characters/stumpy/preview.png" height="84" alt="Stumpy" /> | **Stumpy** | `"Stumpy"` | Lovable goofy cartoon cat hovering nervously over a big shiny red button. *"Oh boy, oh boy!"* | [stumpy.consuelachar](community-characters/stumpy/stumpy.consuelachar) |
| <img src="community-characters/donnie/preview.png" height="84" alt="Donnie Deals" /> | **Donnie Deals** | `"Donnie"` | Lighthearted parody tycoon flexing accordion hands and bragging about your tremendous builds. | [donnie.consuelachar](community-characters/donnie/donnie.consuelachar) |
| <img src="community-characters/krampus/preview.png" height="84" alt="Krampus" /> | **Krampus** | `"Krampus"` | Booming Alpine demon who freezes your thermostat and rattles iron chains. *"Naughty, naughty!"* | [krampus.consuelachar](community-characters/krampus/krampus.consuelachar) |
| <img src="community-characters/wizard/preview.png" height="84" alt="Cosmic Wizard" /> | **Cosmic Wizard** | `"Wizard"` | Ancient bearded sorcerer blissfully baked on cosmic haze. *"Behold, mortal... far out."* | [wizard.consuelachar](community-characters/wizard/wizard.consuelachar) |
| <img src="community-characters/sakura/preview.png" height="84" alt="Sakura" /> | **Sakura** | `"Sakura"` | Playful, bubbly beach-episode anime assistant. *"Hey cutie! Your pull request passed!"* | [sakura.consuelachar](community-characters/sakura/sakura.consuelachar) |
| <img src="community-characters/villain/preview.png" height="84" alt="Lord Malakor" /> | **Lord Malakor** | `"Overlord"` | Creepy ancient evil-lair mastermind treating every light switch like world domination. | [villain.consuelachar](community-characters/villain/villain.consuelachar) |
| <img src="community-characters/goth_girl/preview.png" height="84" alt="Vex" /> | **Vex** | `"Vex"` | Outrageously dramatic 90s goth girl brooding in platform boots with fluttering bats. | [goth_girl.consuelachar](community-characters/goth_girl/goth_girl.consuelachar) |
| <img src="community-characters/igor/preview.png" height="84" alt="Igor" /> | **Igor** | `"Igor"` | Frankenstein's hunchbacked lab minion throwing giant sparking breaker switches. *"Yes, Master!"* | [igor.consuelachar](community-characters/igor/igor.consuelachar) |

*(All 11 packs above were built end-to-end using the included AI skills below!)*

---

## Make Your Own Character in 5 Minutes (Included AI Skills!)

Want **your own original mascot**, a **pirate captain**, a **gothic vampire**, or **your own voice** walking across your desktop?

This repo ships two ready-to-run AI agent skills:

### 1. [`skills/make-consuela-character/`](skills/make-consuela-character/SKILL.md) — End-to-End Character Builder
```text
skills/make-consuela-character/
├── SKILL.md                      # One-shot agent playbook (parody-safe, cyclical loops, zero-jitter QA)
└── scripts/
    ├── slice_sprites.py          # Uniform canvas, VFX ink-wall dehalo, torso walk-lock & consensus mouth-lock
    ├── qa_preview.py             # 24fps dark-bg 3-panel QA video + automated drift/halo gate
    ├── synth_voice.py            # Designs & locks an original voice locally via Qwen3-TTS VoiceDesign MLX
    └── pack_character.py         # Validates PNG/WAV magic headers & packs <id>.consuelachar
```

### 2. [`skills/clone-voice/`](skills/clone-voice/SKILL.md) — Drop Your Own Recordings Folder
Record 6–8 seconds of yourself (Voice Memos, `.wav`, `.m4a`, `.mp3`, `.flac`) in a folder and point `scripts/clone_voice.py` at it — converts to exact **24 kHz mono 16-bit PCM `ref_locked.wav`**, trims dead air, normalizes to `-1 dB`, validates headers, and updates `character.json` automatically.

### How to Use the Skills

1. Copy `skills/make-consuela-character` (and `skills/clone-voice`) into your agent's skills folder (e.g. `~/.agents/skills/` or `~/.claude/skills/`).
2. Tell Claude Code, Codex, Antigravity, [Carnivore.ai](https://carnivore.ai), or Cursor:
   > *"Use the `make-consuela-character` skill to create a `<Character Name>` character for Consuela."*
3. Submit a PR to add your `.consuelachar` to `community-characters/` — see [CONTRIBUTING.md](CONTRIBUTING.md).

---

## Optional: Hook Up the MCP Server for Your Coding Agents

Add Consuela as a stdio MCP server in Claude Code, Codex, Antigravity, or [Carnivore.ai](https://carnivore.ai) so your agents can physically walk onto your screen to report results:

```json
{
  "mcpServers": {
    "consuela": {
      "command": "/path/to/consuela/.venv/bin/python",
      "args": ["/path/to/consuela/mcp_server.py"]
    }
  }
}
```

Tools exposed:
- `consuela_notify` — Walk a character out onto your screen and speak a message in character (or show a comic speech bubble if muted)
- `consuela_animate` — Trigger an animation (`clean`, `shred`, `smoke`, `lights_on`, `climate_heat`, `no_no`, `custom`, etc.)
- `consuela_ask` — Send a natural-language command through a character's brain
- `consuela_status` — Check backend health, loaded characters, and overlay connection

---

## Architecture Under the Hood

- **Overlay & Settings UI:** Native macOS Swift + SwiftUI (`ConsuelaApp.swift`, `ConsuelaSettings.swift`, `ConsuelaCharactersGallery.swift`, `ConsuelaCarnivoreAgents.swift`) — zero Electron bloat, borderless click-through transparent `NSWindow`, real-time amplitude lip-sync, `AVAudioEngine` + optional Deepgram Flux WebSocket STT.
- **Local Voice Engine:** `server.py` + `tts_engine.py` running `Qwen3-TTS-12Hz-0.6B-Base-8bit` on Apple Silicon MLX with live streaming PCM + SHA256 phrase caching (0ms switch between unlimited characters on one warm model).
- **Modular Plugin Registry:** `character_registry.py` with strict Zip Slip protection, symlink rejection, PNG/WAV magic-header checks, and hot SSE reload into the running menubar & wake-word listener.
- **[Carnivore.ai](https://carnivore.ai) Integration:** `carnivore_client.py` + `agent_watcher.py` connect over local Streamable-HTTP MCP to pin per-character agents, auto-wake asleep sessions, and stream two-step progress/final callbacks back onto your desktop.
- **Security:** `config_store.py` stores non-secret preferences in `~/.config/consuela/config.json` (`0600`) and keeps all tokens/keys strictly in macOS Keychain via `/usr/bin/security`.

---

## License

MIT — fork it, mod it, and ship weird cartoon characters to `community-characters/`.
