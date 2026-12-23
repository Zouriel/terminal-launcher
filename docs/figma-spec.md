# Terminal Launcher — Figma UI Specification

Extracted directly from the Figma design export (`variables.json`, `index.json`, `notes.md`, `notes.json`, and all 246 node JSONs / 2x PNGs), combined with **Owner Round-4** decisions.

Reference canvas size: **412 × 892 dp/px** (Android phone frame).

---

## 1. Design Tokens & Themes

Source: `variables.json` (`theme` collection, default mode `1:0`) and `225_Sheet_colours.json` (`SET_VARIABLE` reactions on `theme chip cocoa`, `theme chip midnight`, `theme chip graphite`, and the 5 accent swatches).

### 1.1 Theme Palettes

| Token | Variable ID | Cocoa Dark (default) | Midnight | Graphite |
|---|---|---|---|---|
| `bg` | `VariableID:1:88875` | `#1f1612` | `#101218` | `#121212` |
| `surface` | `VariableID:1:88876` | `#271c17` | `#14171d` | `#1c1c1e` |
| `raised` | `VariableID:1:88877` | `#2f231d` | `#1b1f27` | `#2c2c2e` |
| `border` | `VariableID:1:88878` | `#493e37` | `#2e3566` | `#3a3a3e` |
| `strong` | `VariableID:1:88879` | `#857a70` | `#6673b0` | `#8e8e93` |
| `text` | `VariableID:1:88880` | `#eee4d6` | `#c9d6ff` | `#f2f2f7` |
| `text2` | `VariableID:1:88881` | `#e0d4c5` | `#b4c2f0` | `#d8d8de` |
| `muted` | `VariableID:1:88882` | `#bfae9e` | `#9daadc` | `#aeaeb2` |
| `dim` | `VariableID:1:88883` | `#726860` | `#5a6390` | `#636366` |
| `bg-dim` | `VariableID:1:88895` | `#1f1612` @ 45% | `#101218` @ 45% | `#121212` @ 45% |
| `glass` | `VariableID:1:88896` | `#271c17` @ 72% | `#14171d` @ 72% | `#1c1c1e` @ 72% |
| `sheet-glass` | `VariableID:1:88897` | `#271c17` @ 60% | `#14171d` @ 60% | `#1c1c1e` @ 60% |
| `card-glass` | `VariableID:1:88898` | `#2f231d` @ 55% | `#1b1f27` @ 55% | `#2c2c2e` @ 55% |
| `accent` | `VariableID:1:84204` | `#ff7d93` (default) | `#ff7d93` (independent) | `#ff7d93` (independent) |
| `icon` | `VariableID:1:88893` | Alias → `accent` | Alias → `accent` | Alias → `accent` |

> **Theme selector state variables** (`variables.json`): `theme_sel_0` (`true` = Cocoa), `theme_sel_1` (Midnight), `theme_sel_2` (Graphite).

### 1.2 Accent Swatches

Five accent swatches are defined in `Sheet — colours` (`Ellipse` nodes `24×24`, selection ring `32×32` stroke `2px text`):

| Index | Variable | Hex | Default |
|---|---|---|---|
| 0 | `acc_sel_0` | `#ff7d93` (Coral Pink) | `true` |
| 1 | `acc_sel_1` | `#7ce38b` (Mint Green) | `false` |
| 2 | `acc_sel_2` | `#e8b04a` (Warm Amber) | `false` |
| 3 | `acc_sel_3` | `#7fb7ff` (Sky Blue) | `false` |
| 4 | `acc_sel_4` | `#ff8fc7` (Bubblegum Pink) | `false` |

When `colour icons` is ON, home app icons use their app colours; when OFF (or default monochrome mode in Figma), home app icon glyphs use `icon` (`accent`).

### 1.3 Semantic Status & Voice Colours

- **Agent Blob Statuses**:
  - `thinking` / `sub-agent`: `#b69cff` (dots at 100%, 60%, 30% opacity)
  - `running`: `accent` (`#ff7d93`, track `#ff7d93@25%`, progress track `#ffffff@8%`)
  - `reading` / `copying` / `web`: `#7cc0ff`
  - `editing` / `needs you`: `#ffc861` (`needs you` blob border: `#ffc861@60%`)
  - `done`: label `#8acb98` (checkmark icon uses `accent` `#ff7d93`; history done checkmark uses `#8acb98`)
  - `error` / `failed`: `#ff8e8e` (`error` blob border: `#ff8e8e@60%`)
- **Voice Mode Wave Colours**:
  - `connecting`: primary `#9fb4ff` (`95%`), secondary `#e2e8ff` (`75%`), tertiary `#7d8cff` (`60%`), border `#9fb4ff@35%`
  - `listening`: primary `#36d6ff` (`95%`), secondary `#3ef0c8` (`75%`), tertiary `#5b7cff` (`60%`), border `#36d6ff@35%`
  - `thinking`: primary `#7c9cff` (`95%`), secondary `#b48cff` (`75%`), tertiary `#4fd1ff` (`60%`), border `#7c9cff@35%`
  - `speaking`: primary `#a86bff` (`95%`), secondary `#ff6bd5` (`75%`), tertiary `#6b8cff` (`60%`), border `#a86bff@35%`
  - `working`: primary `#ffb547` (`95%`), secondary `#ff7a45` (`75%`), tertiary `#ffd36b` (`60%`), border `#ffb547@35%`, comet gradient `#fff2d6` (`0%` → `100%`) with drop shadow `r=12 #ffb547@90%`
  - `muted`: wave collapses to a dotted horizontal line in `muted` (`#bfae9e`, `1.6px` stroke), rail border `#ff8e8e@35%`, mic icon & slash `#ff8e8e`
  - `ending` / `end ring` / `end button`: `#ff8e8e` (track `#ff8e8e@22%`, active arc `#ff8e8e@100%`, countdown text `#ff8e8e`)

### 1.4 Typography

Primary UI/terminal font: **JetBrains Mono** (selectable in `[text]` sheet: `jetbrains`, `space`, `plex`, `fira`, `vt323`). Banner font: **Orbitron Black**.

| Role | Font Family & Weight | Size | Tracking / Line Height |
|---|---|---|---|
| Home banner (`ZOURIEL`) | Orbitron Black | `22px` | `+18%` letter-spacing |
| Terminal banner (`ZOURIEL`) | Orbitron Black | `30px` | `+18%` letter-spacing |
| Home hero clock (`14:18:17`) | JetBrains Mono Regular | `60px` | `-2%` letter-spacing |
| Calendar day number (`9`) | JetBrains Mono Regular | `56px` | `0%` |
| Terminal header clock (`14:18`) | JetBrains Mono Regular | `22px` | `0%` |
| Calendar-mode flying clock | JetBrains Mono Regular | `18px` | `0%` |
| Keyboard key label | JetBrains Mono Regular | `18px` | `0%` |
| Android nav glyphs (`◀ ● ■`) / `×` | JetBrains Mono Regular | `16px` | `0%` |
| Sheet header (`[colours]`, etc.) | JetBrains Mono Bold | `15px` | `0%` |
| Prompt (`~ $`, typed, log) / Clock weekday | JetBrains Mono Regular | `14px` | `0%` |
| Extra-keys toolbar (`tab`, `-`, `CTRL`) | JetBrains Mono Regular | `13.2px` | `0%` |
| Status bar time / Sheet row labels / Suggestions | JetBrains Mono Regular (Bold for active suggestion) | `13px` | `0%` |
| Over-app blob title | JetBrains Mono Bold | `13px` | `0%` |
| Blob title (`thinking`, `$ flutter test`, etc.) | JetBrains Mono Bold | `12px` | `0%` |
| Rail stats (`ram 70%  cpu 23%`) / Clock date / Sheet `[on]`/`[off]` | JetBrains Mono Regular (Bold for `[on]`/`[off]`) | `12px` | `0%` |
| Segmented pill labels | JetBrains Mono Regular / Bold (active) | `11.5px` | `0%` |
| Status bar icons / History header / Sheet hints | JetBrains Mono Regular / Bold | `11px` | `0%` |
| Ending pill (`ending in 3`) / Over-app blob subtitle | JetBrains Mono Regular | `10.5px` | `0%` |
| Blob subtitle / Home app labels / Edit tile labels / Calendar grid | JetBrains Mono Regular (Bold on today's date) | `10px` | `0%` |
| Edit sheet theme chip labels | JetBrains Mono Regular | `9.5px` | `0%` |
| Board annotation notes / History swipe hint | JetBrains Mono Regular | `9px` | `0%` |

### 1.5 Radii, Elevation & Spacing

- **Corner radii**:
  - Rail tab (idle): `8px` (`16px` on 2× board)
  - Extra-key / Keyboard keys: `8px`; Settings text input box: `8px`
  - Over-app voice pill: `10px`; Ending pill: `10px`; Theme chip: `10px` (`sel ring`: `13px`)
  - Prompt bar: `12px`; Active segmented-control thumb: `12px`
  - Segmented-control track: `14px`; Edit grid tile bg (hidden at rest): `14px`
  - Home clock pane: `16px`; App icon tile (hidden at rest): `16px`
  - Circular icon buttons (`Settings`, `New tab`, terminal `close`, sheet `close`, `mute`, `end`, switches): full pill/circle (`17px` for `34×34`, `16px` for `32×32`, `22px` for `44×44`, `11px` for `22px`-tall switch)
  - Edit-mode slid home card: `18px`
  - Settings right-side drawer (`sheet`): `[18, 0, 0, 18]` (top-left & bottom-left `18px`, right edge `0px`)
- **Shadows & Blurs** (note performance rule below—prefer pre-blurred/simple canvas shadow over `BackdropFilter`):
  - Rail tab: `DROP_SHADOW(r=8, offset=(0, 2), #000000@45%)`
  - Blobs (`agent`, `cmd`, `history`): `DROP_SHADOW(r=24, offset=(0, 8), #000000@70%)` (board shows `r=18, offset=(0,4), #000000@50%`)
  - Over-app pill: `DROP_SHADOW(r=18, offset=(0, 6), #000000@35%)`
  - Over-app expanded blob: `DROP_SHADOW(r=24, offset=(0, 8), #000000@45%)`
  - Edit-mode home card: `DROP_SHADOW(r=28, offset=(10, 0), #000000@55%)`
  - Settings drawer: `DROP_SHADOW(r=48, offset=(0, 16), #000000@80%)` + `BACKGROUND_BLUR(r=20)`
  - Home icon glyphs: `DROP_SHADOW(r=4, offset=(0, 1), #000000@60%)`; labels: `DROP_SHADOW(r=3, offset=(0, 1), #000000@60%)`
- **Vertical Home Layout (`412 × 892`)**:
  - `Status bar`: `y=0..32` (`h=32`, horizontal padding `20px`)
  - `Banner row`: `y=32..78` (`h=46`, padding `6, 16, 6, 16`)
  - `Header / widgets` (Clock/Calendar): `y=78..213` (`h=135`, padding `18, 4, 10, 4`)
  - `Home icons` canvas: `y=213..713` (`h=500`, 4-column grid, `72×76` cells, row 1 `y=23`, row 2 `y=117`, col x-positions `15.5, 118.5, 221.5, 324.5` — spacing `103px` center-to-center)
  - `Dot rail`: `y=770..794` (`h=24` idle; `y=764..794`, `h=30` in voice mode)
  - `Prompt wrap`: `y=794..844` (`h=50`, `Prompt bar` `398×46` at `[7, 2]`)
  - `Android nav bar`: `y=844..884` (`h=40`)

---

## 2. Behaviour Rules from Figma Notes

Synthesized from `notes.md` (`001_Note_tab_dot_rail`, `004_Blob_states_agent_status`, `005_Note_blob_status`, `007_Rail_voice_states`, and board annotations):

### 2.1 Tab Dot Rail
- **Purpose**: Replaces the old `~ 1 2 3 +` tab row and separate bottom CPU bar. Shows one dot per terminal tab plus Home.
- **Dot order**: Home is always the **first** dot (leftmost inside the pill); new terminal tabs are added to its right. The current page dot gets the accent ring (`10×10` ring, `1.5px` stroke `accent`) around the `5×5` filled `accent` centre dot; inactive tabs are `5×5` hollow dots (`1px` stroke `muted`).
- **Fixed width**: The rail tab is fixed-width (`76×16` idle) and never shrinks. With all terminal tabs closed, the ringed home dot sits alone in the centre.
- **Not a tab-switch tap target**: At ~`16px` tall it is too small for reliable per-dot tapping (a finger needs ~`48px`). Switching tabs happens by **swiping left / right** on the page/terminal. Swiping past the last tab (or tapping the `New tab` terminal icon button in the banner row) opens a new terminal tab. *(See Section 3 for Round-4 rail tap/long-press override.)*

### 2.2 Blob Status & Transitions
- **Replaces old terminal log lines**: Home terminal log lines (`$ run ...`) are hidden; agent work and command outputs display inside a unified blob that springs upward out of the rail tab.
- **Event mapping** (same event stream as desk chat: thinking blocks, tool calls, final result):
  - Turn start / thinking block → `thinking`
  - `Bash` / `Shell` → `running`
  - `Read` / `Grep` / `Glob` → `reading`
  - `Edit` / `Write` → `editing`
  - `cp` / `mv` / `clipboard` → `copying`
  - `WebSearch` / `WebFetch` → `web`
  - `Task` / `Sub-agent` → `sub-agent`
  - Permission request / question → `needs you`
  - Final result (`success`) → `done`
  - Final result (`is_error`) → `failed` (`error`)
- **Label rule**: Tool name / state title on line 1 (`12px` Bold `text`), main argument (command, file path, or search query) on line 2 (`10px` Regular `muted`), truncated to one line.
- **Blob motion**:
  - Springs open out of the rail tab when work starts.
  - Icon crossfades between states as tool calls update.
  - `thinking` dots pulse; `running` spinner rotates.
  - `done` holds for **2s** (`2.5s` in Figma `Proto — Agent working` timeout) then shrinks back into the rail tab.
  - `needs you` and `error` (`failed`) **stay open until tapped**.
  - History blob is opened from the rail (showing recent commands with `✓` / spinner / `✗` and one-line result).

### 2.3 Voice Mode Rail Line
- While voice mode is active, the rail dots melt into a live multi-layered 3-stroke wave (with blurred `wave glow` layer underneath) inside a taller/wider rail tab (`96×22`, `h=30` row).
- **5 phases**: `connecting` → `listening` → `thinking` → `speaking` → `working` (plus `muted` state).
- **Motion**:
  - Dots melt into the wave over **~600ms** when voice starts.
  - Colours crossfade over **700ms** between states.
  - Wave melts back into dots on voice end (`500–600ms` GENTLE smart-animate in Figma).
- **Mic button lifecycle**:
  - Tap mic while voice is on → toggles **mute / unmute** (keeps session alive).
  - Long-press mic while voice is on (or muted) → circular `end ring` fills clockwise around mic while an `ending pill` counts down `ending in 3` → `ending in 2` → `ending in 1` → `ended`, then ends voice. Releasing early cancels and returns to current voice state.

### 2.4 Over-App Voice Pill & Expanded Blob
- Floats over other apps while voice mode is active.
- Shows the live voice wave inside a compact rounded pill (`120×27.5`, `r=10`, `raised` fill, phase-coloured border at `35%`).
- Tapping the pill springs open the expanded `pill blob` (`300×135.7` total including stem) with status title, subtitle/transcript snippet, circular `mute button` (`44×44`), and circular `end button` (`44×44`).
- Tapping outside (`dismiss` backdrop) shrinks the blob back to the pill.
- Dragging the pill to a screen edge tucks it into a vertical edge `glow bar` (`6×64`, `r=3` inside `28×72` `tuck tab`); tapping or dragging the tuck tab pops the pill back out (`320ms` cubic `(0.2, 0, 0, 1)`).
- *(See Section 3 for Round-4 overrides on pill default position, visibility scope, and long-press pill body.)*

### 2.5 Edit Mode, Settings Strip & Panels
*(Replaces the original design: ten equal tiles, and drawers that covered them.)*
- Entered via the `Settings` (`34×34`) button in the banner row or `500ms` long-press on the home screen. The page slides left by **`-88px`** (`editPageShift`), revealing the strip.
- **Strip** (`88px`, `lib/ui/shell/edit_mode.dart`): 9 equal tiles in three groups with a short rule between them: `wallpaper, colours, text, clock` · `keys, reels, agent` · `permissions, android`. Tiles are `56..76px` tall; a short screen scrolls them. A tile is a `22px` icon over a `10px` label; the open section has an accent-tinted `48×28` pill behind its icon.
- **Panel**: opens between the page and the strip, at most `360px` wide. The strip stays in reach: another tile switches section in place. The open tile, `×`, Back, or a push toward the strip closes the panel; Back again leaves edit mode.
- **Contents** (`lib/ui/settings/settings_widgets.dart`): every panel is made of `SettingsGroup` (accent heading, optional note and `+ add` action, one bordered box with hairlines) and `SettingsRow` (title, wrapping hint; small control at the end, wide control below; a switch row toggles from edge to edge). A pick of a few is `SettingsChoices` (chips that wrap, never scroll).
- **Agent tabs** (`SettingsTabs`): `agent, voice, tasks, schedules, feedback`, equal widths, pinned under the title, unread notes counted on `feedback`. Each tab keeps its scroll position.

### 2.6 Clock / Calendar Swipe & Tab Flight
- Horizontal drag on the `135px` header widget strip (`Widget strip`) pages between `clock widget` and `calendar widget` (`320ms`, cubic `(0.2, 0, 0, 1)`).
- On the calendar page, the `14:18:17` clock shrinks (`60px` → `18px`) and flies up into the banner row (`[224, 43]`) between the banner and action buttons.
- Tab flight (`home ↔ terminal`): `480ms` (`16 frames × 32ms`), banner scales/flies from `[16, 41]` (`22px`) to `[113.5, 66]` (`30px`), clock flies from `[65, 100]` (`60px`) to `[173.5, 36]` (`22px` without seconds), prompt bar fades out, and dot rail flies down from `y=774` to `y=826`.

---

## 3. Owner Round-4 Overrides

Where **Owner Round-4** decisions differ from the Figma prototype or Round-3 defaults, **Round-4 wins**:

| Area | Figma / Round-3 Behaviour | Owner Round-4 Rule (Authoritative) |
|---|---|---|
| **Rail dot taps** | Figma `Rail tab` was a single frame; Round-3 noted no dot tap | **No tap-dot-to-jump**: individual dots never jump to tabs; tab switching is swipe-only. |
| **Rail tap & long-press** | Figma `Proto — Home idle` had `ON_CLICK` on `Rail tab`; `005` note said long-press; Round-3 used typed `history` | **Both tap AND long-press on the rail open the history blob** (note: swipe left/right on terminal/home still switches tabs). |
| **Over-app pill long-press** | Not wired separately in Figma | **Long-press on the pill body opens the launcher directly with the history blob open.** |
| **Over-app pill / mic hold-to-end** | Figma `end button` in pill blob & `mic` on home have 3s hold-to-end | **Hold-to-end (3s countdown) stays on the mic button (home) and end button (expanded pill blob).** |
| **Over-app pill default position** | Figma `Proto — Over app 1` placed pill at bottom-centre (`[146, 810.5]`) | **Default position is top-centre** (still draggable; tucking to side edge on drag remains). |
| **Over-app pill visibility** | Figma showed pill over Gmail | **Pill only shows over OTHER apps** (never over the launcher itself, and never while screen is off or locked). |
| **Closing a terminal tab** | Figma `Terminal — full` `close` button navigated back to `Proto — Home idle` | **Closing a terminal tab navigates to the nearest remaining tab** (only returns to Home if no terminal tabs remain). |
| **Clock / calendar widget page** | Ephemeral page state in Figma | **Selected clock/calendar swipe page persists in settings.** |
| **Home search / typing** | Figma `Home — keyboard` hid lower icons (Camera/Spotify/Notes/Maps) | **Typing/search hides pinned home icons and shows the matching app icon grid.** |
| **Voice backend ("Iris")** | Figma notes say "Iris voice" | **No Iris cloud voice.** Use `oss` voice backends/modes with the Figma wave visual states and colours. |
| **Approval mode ("Needs you")** | Figma `Blob — needs you` showed permission prompt | **Keep "Needs you" approval mode** via agent rules: home agent stops and asks a yes/no question as its last line before sensitive actions, triggering the sticky amber `needs you` blob. |
| **Widget ownership (`zouriel_ui`)** | House rule normally puts reusable widgets in `zouriel_ui` | **Blob, rail, voice line, and mic ring stay in the app** (built using app widgets / `zouriel_ui` drawer & spring primitives, not exported to `zouriel_ui`). |

---

## 4. Blob States Board & Agent Statuses

Source: `004_Blob_states_agent_status.json`, `002_Home_agent_working_blob_rail.json`, `017_Proto_Agent_working.json`, `018_Proto_Command_output.json`, `019_Proto_History.json`.

### 4.1 Blob Geometry & Silhouette

The blob is **not** a disconnected floating card; it is a single continuous outline (`blob outline`) formed by a rounded body seamlessly joined via concave fillets at the bottom-centre to a protruding rail stem (`Rail tab`):

- **Agent / Command Blob container (`Blob rail`)**:
  - Screen position: `x=56, y=707.4` (settled in `017`/`018`), size **`300 × 82.6`** (`300×76` on the `004` board; `300×80` in `002`).
  - Body outline (`blob outline`): `300 × 80` (`y=2.64` inside container), `fill = raised` (`#2f231d`), `stroke = 1px border` (`#493e37`, or `#ffc861@60%` for `needs you`, `#ff8e8e@60%` for `error`).
  - Shadow: `DROP_SHADOW(r=24, offset=(0, 8), #000000@70%)`.
  - Embedded `Rail tab` stem at bottom-centre: `x=112, y=66.64` (inside container, `y=60` on `004` board), `w=74, h=14`, `r=8`, `padding=(2,8,2,8)`, `gap=6`.
- **History Blob container (`Blob rail — history`)**:
  - Screen position: `x=36, y=528.5`, size **`340 × 261.5`**.
  - Body outline: `340 × 252` (`y=9.52` inside container), `fill = raised` (`#2f231d`), `DROP_SHADOW(r=24, offset=(0, 8), #000000@70%)`.
  - Embedded `Rail tab` stem at bottom-centre: `x=132, y=245.52`, `w=74, h=14`, `r=8`.
- **Over-App Expanded Pill Blob (`pill blob`)**:
  - Screen position: `x=56, y=702.3` (in Figma bottom mockup; top-centre anchor per Round-4 flips/attaches to pill), size **`300 × 135.7`** (`content` area `300×108.2`, `blob outline` `300×131.5` at `y=4.16`).
  - Stem holds the `voice pill` (`120 × 27.5`, `r=10`).
  - Shadow: `DROP_SHADOW(r=24, offset=(0, 8), #000000@45%)`.

### 4.2 Agent Statuses Matrix (`004_Blob_states_agent_status.json`)

Each blob places a **`20×20` icon** at `[16, 20]` (or `18×18` spinner at `[14, 14.6]` in `017`), **title** at `[46, 14]` (`12px` Bold `text`), and **subtitle** at `[46, 32]` (`10px` Regular `muted`, single line):

| State | Event / Tool Mapping | Icon (`20×20` @ `[16,20]`) | Icon & Label Colour | Border Stroke | Title Example | Subtitle Example | Progress Bar | Auto-Dismiss / Hold |
|---|---|---|---|---|---|---|---|---|
| `thinking` | Thinking block / turn start | 3 horizontal `4×4` dots (`100%`, `60%`, `30%` op) | `#b69cff` | `border` (`#493e37`) | `thinking` | `~1.2k tokens · 8s` | None | Stays while active; dots pulse |
| `running` | `Bash` / `Shell` / `run_command` | Circular spinner (`13.3×13.3` track `@25%` + `6.7×6.7` arc, `w=1.83`) | `accent` (`#ff7d93`) | `border` (`#493e37`) | `$ flutter test` | `<project> · 3 of 12` | `[46, 50] 238×2 r=1` (`272×3 r=2` in `017`), track `#ffffff@8%`, fill `accent` (hidden if count unknown) | Stays while active; spinner turns |
| `reading` | `Read` / `Grep` / `Glob` | Document outline (`10×15` + text lines, `w=1.67`) | `#7cc0ff` | `border` (`#493e37`) | `reading` | `lib/home/rail.dart` | None | Stays while active |
| `editing` | `Edit` / `Write` | Pencil (`12.5×12.5`, `w=1.67`) | `#ffc861` | `border` (`#493e37`) | `editing 2 files` | `rail.dart, blob_shape.dart` | None | Stays while active |
| `copying` | `cp` / `mv` / `clipboard` | Overlapping squares (`10×10` each, `w=1.67`) | `#7cc0ff` | `border` (`#493e37`) | `copying` | `photo.jpg → ~/wallpapers` | None | Stays while active |
| `web` | `WebSearch` / `WebFetch` | Globe (`15×15`, `w=1.67`) | `#7cc0ff` | `border` (`#493e37`) | `searching web` | `<query>` | None | Stays while active |
| `sub-agent` | `Task` / `Sub-agent` | Branching nodes (3 circles + paths, `w=1.67`) | `#b69cff` | `border` (`#493e37`) | `2 helpers working` | `codex · agy` | None | Stays while active |
| `needs you` | Permission / yes-no question | Circle with `?` (`15×15`, `w=1.67`) | `#ffc861` | **`#ffc861@60%`** (`w=1`) | `needs you` | `<question>  tap to answer` | None | **Sticky: stays open until tapped** |
| `done` | Final result (`success`) | Checkmark (`11.7×7.9`, `w=1.67`) | Icon: `accent` (`#ff7d93`); Board label: `#8acb98` | `border` (`#493e37`) | `done` | `12 of 12 passed · 2m 14s` | None | **Holds 2s** (`2.5s` in proto), then shrinks into rail tab |
| `error` | Final result (`is_error`) | `×` cross (`10×10`, `w=1.67`) | `#ff8e8e` | **`#ff8e8e@60%`** (`w=1`) | `failed` | `flutter test · 2 failing` | None | **Sticky: stays open until tapped** |

### 4.3 Command Output Blob (`018_Proto_Command_output.json`)
- Same `300 × 82.6` geometry and spring as Agent Working blob.
- Spinner (`18×18` at `[14, 14.64]`): track `accent@25%`, active arc `accent`, stroke `2px`.
- Title at `[40, 14.64]`: `$ <command>` (`12px` Bold `text`).
- Subtitle at `[40, 32.64]`: one-line command status/output (`10px` Regular `muted`).
- Progress track/bar (`[14, 52.64] 272×3 r=2`) exists as hidden (`vis=False`).
- Auto-closes like `done` on success; errors stay open until tapped.

### 4.4 History Blob (`019_Proto_History.json`)
- Geometry: `340 × 261.5` at `[36, 528.5]` (`blob outline` `340 × 252`).
- Header row:
  - `history` (`[16, 21.5]`, `11px` Bold `muted`)
  - `swipe down to close` (`[221, 23.5]`, `9px` Regular `muted`, `opacity=0.70`)
- Rows (4 visible in mockup, stacked vertically with `1px` `#ffffff@6%` separators of width `284px` at `x=40`, vertical stride `46px`; older rows fade in opacity from bottom `1.0` → `0.80` → `0.65` → `0.55`):
  - Status icon (`14×14` at `x=16`): `done` checkmark (`#8acb98`, `w=1.8`), active `spinner` (`accent` / `accent@25%`, `w=1.56`), or `error` (`#ff8e8e`).
  - Command text (`x=40`, `12px` Bold `text`): `$ <cmd>`.
  - Result text (`x=40`, `y+17`, `10px` Regular `muted`): one-line summary.
- Dismissal: tap blob or swipe down → closes back into rail tab.

---

## 5. Every Prototype Flow & `Seq —` Animation Sequence

All frame-by-frame data below is extracted from the `nodes/*.json` `Seq —` and `Proto —` frames and their `reactions`.

### 5.1 Blob Open / Close Sequences

#### A. `Seq — agent open 0..18` → `Proto — Agent working`
- **Trigger**: Typing Enter / selecting command in `Home — keyboard` (`0ms` → `Seq — agent open 0`).
- **Timing**: 19 sequence frames (`0..18`), each `AFTER_TIMEOUT(33.3ms)` = **~633ms total** spring curve (no Figma Smart Animate; baked per-frame spring positions).
- **Rail tab**: Hidden (`Dot rail/Rail tab` `opacity=0` behind blob's embedded `Rail tab`).
- **Blob outline (`blob outline` inside `300×82.6` container at `[56, 707.36]`)**:
  - `f00`: `x=113, y=68.64, w=74, h=14` (matches rail tab)
  - `f02`: `x=80.12, y=46.71, w=139.75, h=35.93`
  - `f04`: `x=30.0, y=19.14, w=240.0, h=63.5`
  - `f07`: `x=0, y=2.02, w=300, h=80.62` (reaches full width)
  - `f09`: `x=0, y=0.66, w=300, h=81.98` (**peak spring overshoot**: `-1.98px` past settled `y=2.64`)
  - `f15`: `x=0, y=2.60, w=300, h=80.04`
  - `f19` (`Proto — Agent working`): `x=0, y=2.64, w=300, h=80`
- **Content (`spinner`, `title`, `subtitle`, `progress track`, `progress`) opacity**:
  - `f00..f02`: `0.0`
  - `f03`: `0.203`
  - `f04`: `0.545`
  - `f05`: `0.787`
  - `f06`: `0.937`
  - `f07..f19`: `1.0`
- **Completion in prototype**: `Proto — Agent working` has `AFTER_TIMEOUT(2500ms)` → `Seq — agent close 0` (or `ON_CLICK` on blob → `Seq — agent close 0`).

#### B. `Seq — agent close 0..7` → `Seq — cmd open 0`
- **Timing**: 8 frames (`0..7`), each `AFTER_TIMEOUT(33.3ms)` = **~267ms total**.
- **Content opacity**: `1.0` (`f00`) → `0.80` (`f02`) → `0.396` (`f03`) → `0.0` (`f04..f08`).
- **Blob outline (`blob outline`)**:
  - `f00`: `x=0, y=2.64, w=300, h=80`
  - `f02`: `x=13.21, y=9.90, w=273.59, h=72.74`
  - `f04`: `x=67.42, y=39.72, w=165.17, h=42.92`
  - `f06`: `x=105.97, y=60.92, w=88.06, h=21.72`
  - `f07`: `x=113, y=66.37, w=74, h=16.27`
  - `f08`: `x=113, y=68.64, w=74, h=14` → hands off to `Seq — cmd open 0`.

#### C. `Seq — cmd open 0..18` → `Proto — Command output` → `Seq — cmd close 0..7` → `Proto — Home idle`
- `Seq — cmd open 0` pauses `AFTER_TIMEOUT(180ms)`, then frames `1..18` run at `33.3ms` per frame (~`600ms` spring, identical curve & overshoot to `agent open`: `y=0.66` peak at `f09`, settling at `[0, 2.64, 300×80]`; content fades `0 → 0.203 → 0.545 → 0.787 → 0.937 → 1.0` across `f03..f07`).
- `Proto — Command output` `ON_CLICK` → `Seq — cmd close 0..7` (`8 × 33.3ms` = ~`267ms`, identical shrink curve to `agent close`) → `Proto — Home idle` (restores `Dot rail/Rail tab` `opacity=1`).

#### D. `Seq — history open 0..18` → `Proto — History` → `Seq — history close 0..7` → `Proto — Home idle`
- **Trigger**: Tap/long-press `Rail tab` on `Proto — Home idle`, `Proto — Home calendar`, or `Terminal — full` (`ON_CLICK` → `Seq — history open 0`).
- **Open timing**: 19 frames (`0..18`), `33.3ms` each (~`633ms`).
- **History blob outline (`blob outline` inside `340×261.5` at `[36, 528.48]`)**:
  - `f00`: `x=133, y=247.52, w=74, h=14`
  - `f02`: `x=93.48, y=168.43, w=153.04, h=93.09`
  - `f04`: `x=35.0, y=69.02, w=270.0, h=192.5`
  - `f07`: `x=0, y=7.29, w=340, h=254.23`
  - `f09`: `x=0, y=2.40, w=340, h=259.12` (**peak spring overshoot**: `-7.12px` past settled `y=9.52`)
  - `f15`: `x=0, y=9.37, w=340, h=252.15`
  - `f19` (`Proto — History`): `x=0, y=9.52, w=340, h=252`
- **History content opacity**: Fades `0 → 0.203 → 0.545 → 0.787 → 0.937 → 1.0` across `f03..f07` (older history rows scale proportionally to their resting opacities `0.55`, `0.65`, `0.80`).
- **Close (`Seq — history close 0..7`)**: 8 frames × `33.3ms` (~`267ms`); content fades out `1.0 → 0.8 → 0.396 → 0` by `f04`, outline shrinks from `340×252` back to `74×14` at `[133, 247.52]`.

---

### 5.2 In-App Rail & Voice States

#### A. Entering & Exiting Voice Mode
- **Enter**: Tap `icon/mic` (`600ms` `SMART_ANIMATE`, `GENTLE`) or `mic hit` (`48×48` touch target at `[359, 795]`, `400ms` `SMART_ANIMATE`, `GENTLE`) → `Proto — Voice 1`.
  - `Dot rail` expands from `y=770, h=24` to `y=764, h=30` (`Terminal log` shrinks `h=557 → 551`).
  - `Rail tab` expands from `[168, 4, 76×16]` to `[158, 4, 96×22]`, stroke changes from `border` to phase stroke (`#36d6ff@35%` for listening), dots hide, `wave` (`80×16` at `[8, 3]`) + `wave glow` (`opacity=0.80`, `LAYER_BLUR r=4`) appear.
  - `icon/mic` strokes change from `muted` (`#bfae9e`) to `#36d6ff`.
- **Exit (via rail tap in Figma / end hold)**: `SMART_ANIMATE` `GENTLE` `600ms` (from `Voice 1..8`) or `500ms` (from `Voice muted`) back to `Proto — Home idle`.

#### B. `Proto — Voice 1..8` Wave Animation Loop
- **Timing**: 8 frames, each `AFTER_TIMEOUT(140ms)` = **1.12s full cycle**, looping `Voice 8 → Voice 1`.
- **Wave geometry (`80×16` inside `96×22` rail tab)**: 3 overlapping vector strokes (`wave` + identical `wave glow` with `LAYER_BLUR r=4, op=0.80`):
  - Stroke 1 (primary): width `1.68px`, `#36d6ff@95%` (listening); vertical envelope varies per frame (`h=3.12 → 5.10 → 8.39 → 4.73 → 5.98 → 3.50 → 6.99 → 2.43`).
  - Stroke 2 (secondary): width `1.26px`, `#3ef0c8@75%` (`h=1.60 → 4.53 → 6.55 → 2.86 → 3.59 → 3.22 → 5.09 → 1.40`).
  - Stroke 3 (tertiary): width `0.98px`, `#5b7cff@60%` (`h=1.52 → 3.36 → 4.21 → 2.00 → 3.92 → 2.32 → 2.74 → 1.30`).
- **Voice state board (`007_Rail_voice_states.json`, 2× scale `240×44` rail tab, `208×32` wave, `LAYER_BLUR r=8`)**:
  - `connecting`: `#9fb4ff` / `#e2e8ff` / `#7d8cff`, nearly flat (`h=2.5 / 1.5 / 1.5` at 1× scale: `1.25 / 0.75 / 0.75`).
  - `listening`: `#36d6ff` / `#3ef0c8` / `#5b7cff`, swells with mic level.
  - `thinking`: `#7c9cff` / `#b48cff` / `#4fd1ff`, travelling bulge.
  - `speaking`: `#a86bff` / `#ff6bd5` / `#6b8cff`, driven by TTS/audio level.
  - `working`: `#ffb547` / `#ff7a45` / `#ffd36b`, flat wave + `comet` (`44×4` at 2× → `22×2` at 1×, `r=2` at 2× → `1px` at 1×, linear gradient `#fff2d6` `0%→100%`, shadow `r=12 #ffb547@90%`).
  - State colour crossfade: **700ms**; dots ↔ wave melt: **~600ms**.

#### C. Mute & `Seq — mic hold live 0..6` / `Seq — mic hold muted 0..6`
- **Short tap on mic (`MOUSE_UP` during `mic hold ... 0`, i.e., `< 220ms`)**:
  - `live` → `Proto — Voice muted` (`SMART_ANIMATE`, `GENTLE`, `400ms`).
  - `muted` → `Proto — Voice 1` (`SMART_ANIMATE`, `GENTLE`, `400ms`).
  - In `Proto — Voice muted`: `Rail tab` border becomes `#ff8e8e@35%`; wave becomes a single flat dotted horizontal line (`[2, 8] w=76`, stroke `1.6px` `muted`); `icon/mic` + `mic slash` (`20×20`, `w=2`) turn `#ff8e8e`.
- **Long-press hold on mic (`MOUSE_DOWN` → `Seq — mic hold live/muted 0..6`)**:
  - `f0` (`0..220ms`): `end ring` (`40×40` at `[363, 799]`) appears with `34×34` track circle (`#ff8e8e@22%`). Releasing here toggles mute.
  - `f1` (`+250ms`): `ending pill` (`[314, 769, 90×22, r=10, #2f231d]`, `op=0.5`) shows `"ending in 3"` (`10.5px #ff8e8e`); `end ring` arc fills first segment (`w=14.72, h=8.5`).
  - `f2` (`+250ms`): `ending pill` `op=1.0`; `end ring` arc sweeps further (`w=17.0, h=25.5`).
  - `f3` (`+250ms`): `ending pill` text switches to `"ending in 2"`; `end ring` arc reaches bottom (`h=34`).
  - `f4` (`+250ms`): `end ring` arc wraps left (`x=5.28, w=31.72`).
  - `f5` (`+250ms`): `ending pill` text switches to `"ending in 1"`; `end ring` arc nears full circle (`x=3.0, w=34.0`).
  - `f6` (`+350ms`): `ending pill` shrinks to `[352, 769, 52×22]`, text switches to `"ended"`, then transitions (`SMART_ANIMATE`, `GENTLE`, `400ms`) → `Proto — Home idle`.
  - Releasing (`MOUSE_UP`) on any of `f1..f5` cancels and returns immediately to `Proto — Voice 1` (or `Proto — Voice muted`).
  - *(Note: Figma sequence timeouts sum to ~1.82s for rapid preview; Round-4 specifies a **3s** hold-to-end duration in the app.)*

---

### 5.3 Over-App Voice Pill & Blob

Source: `172..179` (`Proto — Over app 1..8`), `180..198` (`Seq — pill open 0..18`), `199..206` (`Seq — pill close 0..7`), `207` (`Proto — Over app blob`), `208` (`Proto — Over app blob muted`), `209..216` (`Seq — pill close muted 0..7`), `217..220` (`Seq — pill end hold 0..3`), `221` (`Proto — Over app tucked`).

- **Entry**: From `Proto — Voice 1..8`, tapping another app (`Gmail`) transitions (`DISSOLVE`, `EASE_OUT`, `250ms`) → `Proto — Over app 1`. *(Round-4: pill only shows over OTHER apps, default position top-centre.)*
- **Pill (`voice pill`)**: `120 × 27.5`, `r=10`, `fill = raised` (`#2f231d`), `stroke = 1.25px` phase colour `@35%`, `DROP_SHADOW(r=18, offset=(0,6), #000000@35%)`, `padding=(2.5, 10)`. Inside: `wave` (`100×20` at `[10, 3.75]`, strokes `2.1 / 1.575 / 1.225px`) + `wave glow` (`LAYER_BLUR r=5, op=0.80`).
- **Idle Wave Loop (`Proto — Over app 1..8`)**: 8 frames × `AFTER_TIMEOUT(140ms)` = `1.12s` loop, matching the `Voice 1..8` wave shapes scaled to `100×20`.
- **Tuck to Edge (`ON_DRAG` on `voice pill` ↔ `Proto — Over app tucked`)**:
  - `SMART_ANIMATE`, `CUSTOM_CUBIC_BEZIER(0.2, 0, 0, 1)`, `320ms`.
  - `voice pill` slides off-edge (`x=432`, `op=0`); `tuck tab` (`28×72`) slides into right (or left) screen edge (`x=384, y=788.2`, `op=1`), displaying `glow bar` (`[18, 4, 6×64, r=3]`, linear gradient `#36d6ff → #3ef0c8 → #5b7cff`, `DROP_SHADOW(r=12, offset=(0,0), #36d6ff@80%)`).
  - Tap or drag `tuck tab` → untucks back to `Proto — Over app 1` (`320ms`, `cubic(0.2, 0, 0, 1)`).
- **Expand Pill Blob (`Seq — pill open 0..18` → `Proto — Over app blob`)**:
  - Trigger: `ON_CLICK` on `voice pill`.
  - Timing: 19 frames × `33.3ms` = **~633ms** spring.
  - `pill blob` container `[56, 702.34, 300×135.66]` + full-screen transparent `dismiss` hit target (`412×892`).
  - `blob outline` springs from `[90, 108.16, 120×27.5]` → peaks at `f10` (`[0, 1.05, 300×134.61]`, `-3.11px` overshoot) → settles at `f20` (`[0, 4.16, 300×131.5]`).
  - `content` (`300×108.16`) fades `0 → 0.203 → 0.545 → 0.787 → 0.937 → 1.0` across `f04..f08`.
  - Inside `content`:
    - Status title (`[16, 33]`, `13px` Bold `text`): `"listening"` (or `"muted"`).
    - Subtitle (`[16, 54]`, `10.5px` Regular `muted`): live transcript snippet (or `"mic muted"` when muted).
    - `mute button` (`[186, 30, 44×44, r=22]`, `fill = surface`, mic icon `20×20` in `#36d6ff`, or `#ff8e8e` with slash when muted).
    - `end button` (`[240, 30, 44×44, r=22]`, `fill = #ff8e8e`, phone-hangup glyph `22×22` in `bg`).
  - *(Round-4 addition: long-pressing the pill body opens the launcher directly with the history blob.)*
- **Toggle Mute in Pill Blob (`Proto — Over app blob` ↔ `Proto — Over app blob muted`)**:
  - `ON_CLICK` on `mute button` → `SMART_ANIMATE`, `EASE_OUT`, `200ms`.
- **Close Pill Blob (`Seq — pill close 0..7` / `Seq — pill close muted 0..7`)**:
  - Trigger: `ON_CLICK` on `dismiss` backdrop.
  - Timing: 8 frames × `33.3ms` = **~267ms**. `content` fades `1 → 0.8 → 0.396 → 0` by `f04`; `blob outline` shrinks `[0, 4.16, 300×131.5]` → `[90, 108.16, 120×27.5]` → `Proto — Over app 1`.
- **Hold-to-End on Pill (`Seq — pill end hold 0..3`)**:
  - Trigger: `MOUSE_DOWN` on `end button`.
  - Timing: `f0` (`200ms`) → `f1` (`500ms`) → `f2` (`500ms`) → `f3` (`400ms`) → `DISSOLVE` (`EASE_OUT`, `300ms`) → `Proto — Home idle` (reduces to **3s** total hold in Round-4 app implementation).
  - Visuals: `end ring` (`[235, 25, 54×54]`, `50×50` stroke) fills clockwise in `#ff8e8e` around the `end button`, while `subtitle` switches to `"ending in 3"` → `"ending in 2"` → `"ending in 1"` in `#ff8e8e`. `MOUSE_UP` at `f0..f2` cancels back to `Proto — Over app blob`.

---

### 5.4 Tab Flight (`Home ↔ Terminal`)

Source: `104..119` (`Seq — to terminal 0..15`), `120..135` (`Seq — to home 0..15`), `103_Terminal_full.json`.

- **Trigger**:
  - Home → Terminal: `ON_DRAG` (`PUSH LEFT`, `10ms` LINEAR) on `Proto — Home idle` / `Home — keyboard` / `Proto — Home calendar`, or `ON_CLICK` on `New tab` button (`34×34` at `[362, 38]`).
  - Terminal → Home: `ON_DRAG` (`PUSH RIGHT`, `10ms` LINEAR) on `Terminal — full`, or `ON_CLICK` on `close` button (`[362, 36, 34×34]`). *(Round-4 override: closing a terminal tab goes to the nearest remaining tab; only returns to Home if none remain.)*
- **Timing**: 16 sequence frames (`0..15`) × `AFTER_TIMEOUT(32ms)` = **512ms**. Note: `close` button also has `DISSOLVE EASE_IN_AND_OUT 480ms` fallback.
- **Per-element interpolation (`Home → Terminal`, `f01..f16`, exact easeInOutCubic values)**:
  - **Home content (`Banner row`, `Header / widgets`, `Terminal log`, `Prompt wrap`, `Home icons`)**: opacity fades `1.0 → 0.813 → 0.651 → 0.512 → 0.394 → 0.296 → 0.216 → 0.152 → 0.102 → 0.064 → 0.037 → 0.019 → 0.008 → 0.002 → 0.0`.
  - **`Terminal tab` (`[0, 32, 412×794]`)**: opacity fades in inversely `0.0 → 0.187 → 0.349 → 0.488 → ... → 1.0`.
  - **`flight banner` (`ZOURIEL`)**:
    - Position & size: `[16, 41, 136×28]` (`22px`) → `[55.6, 51.2, 156×32]` (`25.25px` at `f08`) → `[113.5, 66, 185×38]` (`30px` at `f16`).
  - **`flight time` (`14:18:17` → `14:18`)**:
    - Whole container: `[65, 100, 282×79]` → `[117.06, 73.82, 177.89×59]` (`f08`) → `[173.49, 36, 65.01×29]` (`f16`).
    - `14:18` text: `60px` → `44.55px` (`f08`) → `22px` (`f16`).
    - `seconds` (`:17`): width collapses `106px → 46.89px → 0.01px` and opacity fades `1.0 → 0.593 → 0.0` as font size shrinks `60px → 22px`.
  - **`flight rail`**:
    - `Dot rail` moves from `y=774, h=24` → `y=795.14` (`f08`) → `y=826, h=26` (`f16`).
    - Crossfades between home-ringed rail (`op: 1.0 → 0.0`) and tab-1-ringed rail (`op: 0.0 → 1.0`) along the exact same `y` trajectory.
  - **`Android nav bar`**: shifts from `y=844` (`Home`) to `y=852` (`Terminal`).
- **Terminal → Home (`Seq — to home 0..15`)**: Exact symmetric reverse of every coordinate, font size, seconds collapse/expand, and opacity curve over `16 × 32ms` (`480–512ms`).
- **`Terminal — full` chrome**:
  - `14:18` at `[173, 36]` (`22px`), `ZOURIEL` at `[113.5, 66]` (`30px`), circular `close` button at `[362, 36, 34×34, r=17, fill=surface@72%]` with `×` (`16px`).
  - Terminal output area starts at `y=112` (`y=80` inside `[0, 32, 412×794]`), `14px` Regular, `16.1px` line height.

---

### 5.5 Edit Mode & Right-Side Settings Drawers

> Original Figma prototype, kept for its timings. The strip, panels and contents were redesigned: Section 2.5 is current.

Source: `136..144` (`Seq — edit in 1..9`), `145` (`Proto — Edit mode`), `146..155` (`Seq — edit out 1..10`), `156` (`Proto — Home pressing`), `222..245` (`Sheet — *` & `Seq — sheet * in/out`).

#### A. Entering / Exiting Edit Mode
- **Triggers**:
  - `ON_CLICK` on `Settings` (`34×34` gear button at `[320, 38]`) → `Seq — edit in 1`.
  - Or `MOUSE_DOWN` on home background/banner → `Proto — Home pressing` → `AFTER_TIMEOUT(500ms)` → `Seq — edit in 1` (`MOUSE_UP` before `500ms` cancels to `Proto — Home idle`).
- **`Seq — edit in 1..9` → `Proto — Edit mode`**:
  - Timing: 9 frames × `AFTER_TIMEOUT(32ms)` = **288ms** (decelerating cubic ease-out).
  - `home (scaled)` (`412×892`, `r=18`, `DROP_SHADOW(r=28, offset=(10,0), #000000@55%)`) slides left:
    - `f1`: `x=-31.44`, `f2`: `-56.61`, `f3`: `-76.21`, `f4`: `-90.94`, `f5`: `-101.50`, `f6`: `-108.58`, `f7`: `-112.87`, `f8`: `-115.07`, `f9`: `-115.88`, settled `Proto — Edit mode`: **`x=-116`**.
  - `Edit grid` (`100×892` at `y=0`, final `x=308`) slides in from right while fading in:
    - `f1`: `x=329.87, op=0.271` → `f5`: `x=311.75, op=0.875` → `f9`: `x=308.03, op=0.999` → settled: **`x=308, op=1.0`**.
  - **9 vertical tiles** (`100 × 89.33` each, starting at `y=44`): `wallpaper`, `colours`, `text`, `clock`, `keys`, `reels`, `permissions`, `agent`, `android`. Each has a `22×22` icon (`stroke 1.65px icon`) at `[39, 24.17]` and `10px` label at `y=65.17`.
- **`Seq — edit out 1..10` → `Proto — Home idle`**:
  - Trigger: `ON_CLICK` on `home (scaled)`.
  - Timing: 10 frames × `AFTER_TIMEOUT(32ms)` = **320ms** (accelerating reverse of `edit in`).
  - `home (scaled)`: `x=-116` → `-115.88` (`f1`) → `-101.50` (`f5`) → `-31.44` (`f9`) → `0` (`f10`, `r=0`) → `Proto — Home idle`.
  - `Edit grid`: `x=308, op=1` → `x=329.87, op=0.271` (`f9`) → absent at `f10`.

#### B. Right-Side Settings Drawers (`Sheet — *`)
- **Open transition**: Tile `ON_CLICK` → `Seq — sheet <name> in` (`backdrop` at `op=0`, `sheet` off-screen right at `x=452`) → `AFTER_TIMEOUT(1ms)` → `SMART_ANIMATE`, **`CUSTOM_CUBIC_BEZIER(0, 0, 0, 1)`, `320ms`** → `Sheet — <name>` (`backdrop op=1` (`#0b0f14@45%`), `sheet x=52`).
- **Close transition**: `backdrop` or `close` (`32×32`) `ON_CLICK` → `SMART_ANIMATE`, **`CUSTOM_CUBIC_BEZIER(0.3, 0, 1, 1)`, `200ms`** → `Seq — sheet <name> out` (`backdrop op=0`, `sheet x=452`) → `AFTER_TIMEOUT(1ms)` → `Proto — Edit mode`.
- **Drawer shell**: `360×892` at `x=52`, `r=[18, 0, 0, 18]`, `fill=sheet-glass`, `stroke=1px border`, header `[name]` at `[16, 58]` (`15px` Bold `text`), close circle `[312, 50, 32×32]` (`fill=raised`, `stroke=border`, `×` `16px`), content `card` at `[8, 100, w=344]`.
- **Contents of all 8 drawers**:
  1. `[wallpaper]`: `mode` (`system | black | image` segmented pill `170×28`); `wallpapers` horizontal thumbnail strip (`64×48`, `r=6`, active `2px accent` border, `22×22` `×` badge at top-right, `+` add tile) + hint `tap to select · × to remove`; `dim` slider (`0–100%`, `35%` default, `130×4` track, `16×16` `accent` thumb).
  2. `[colours]`: `accent` (5 `24×24` circular swatches + `32×32` `text` ring); `theme` (3 chips `68×46` `r=10`: `cocoa`, `midnight`, `graphite` inside `74×52 r=13` `accent` selection ring); `colour icons` (`40×22` toggle switch).
  3. `[text]`: `font` (`jetbrains | space | plex | fira | vt323` segmented pill `283×28`); `banner` text input (`150×30 r=8`, hint `A-Z0-9, max 8`); `glitch` toggle (`40×22`).
  4. `[clock]`: `format` (`24h | 12h` segmented pill `82×28`); `week starts` (`monday | sunday | saturday` segmented pill `198×28`).
  5. `[keys]`: `bracket pair` (`() | [] | {} | <>` segmented pill `132×28`).
  6. `[reels]`: 5 toggle rows (`instagram blocked`, `snapchat blocked`, `tiktok blocked`, `youtube blocked`, `facebook blocked`) + footer note `blocked apps open without their reels / shorts feed`.
  7. `[permissions]`: 18 `[on]`/`[off]` status rows (`home`, `phone`, `contacts`, `call log`, `files`, `accessibility`, `battery`, `music`, `wifi`, `bluetooth`, `sms`, `location`, `mic`, `camera`, `dnd`, `settings`, `calendar`, `usage`) — note Round-3 also adds an `overlay` (`SYSTEM_ALERT_WINDOW`) row for the over-app pill.
  8. `[agent]`: `home chat` (`claude | codex | agy` segmented pill `156×28`); `chat model` input (`150×30`, e.g. `opus`); backend status rows (`claude [ready]`, `codex [ready]`, `agy [log in]`, `grok [install]`); `voice` segmented pill (`agent | google | openai | grok`, `223×28`).

---

### 5.6 Home Calendar Swipe

Source: `008_Proto_Home_idle.json` ↔ `157_Proto_Home_calendar.json`.

- **Trigger**: `ON_DRAG` on `Widget strip` (`[0, 78, 412×135]`) in either direction.
- **Transition**: `SMART_ANIMATE`, **`CUSTOM_CUBIC_BEZIER(0.2, 0, 0, 1)`, `320ms`**.
- **Changes between `Home idle` and `Home calendar`**:
  - `Widget strip/pager` (`824×135`) slides horizontally: `x=0` → `x=-412`.
  - `flying clock` (`14:18:17`):
    - Home: `[66, 100, 280×79]`, `fontSize=60px`.
    - Calendar: `[224, 43, 84×24]`, `fontSize=18px` (sits in banner row to the left of `Settings` at `x=320`).
  - `widget dots` (`[196, 128, 20×6]`): `dot clock` (`5×5`) swaps `accent ↔ dim` with `dot calendar` (`5×5`).
  - `calendar widget` (`412×135`):
    - Left summary: weekday (`[50, 18]`, `12px accent`), day number (`[47, 30]`, `56px text`), month/year (`[50, 104]`, `12px muted`).
    - Right 7-column month grid (`x=200..356`, `24px` column step, `15.5px` row step, `10px` font): weekday headers `m t w t f s s` (`muted`), past days (`dim`), future weekdays (`text`), weekends (`muted`), today (`19×19` filled `accent` circle with `bg` Bold text), event days (`3×3` filled `accent` dot centred under the day number).
  - *(Round-4: selected page persists in settings.)*

---

### 5.7 Prompt Bar & Keyboard

Source: `008_Proto_Home_idle.json`, `102_Home_keyboard.json`.

- **Open / Close trigger**:
  - `ON_CLICK` on `Prompt bar` (`Proto — Home idle` / `Proto — Home calendar`) → `SMART_ANIMATE`, `EASE_OUT`, **`300ms`** → `Home — keyboard`.
  - `ON_CLICK` on `Terminal log` area (`Home — keyboard`) → `SMART_ANIMATE`, `EASE_OUT`, **`300ms`** → `Proto — Home idle`.
- **Layout shifts when keyboard is open (`Home — keyboard`)**:
  - `Terminal log` shrinks vertically: `h=557` → `h=183` (`y=213..396`).
  - `Dot rail` moves up: `y=770` → `y=396`.
  - `Prompt wrap` moves up: `y=794` → `y=420` (displays `~ $` in `accent`, typed text in `text`, `▏` caret in `accent`, mic icon at right).
  - `Key bar` (`412×96` at `y=470`, fill `#000000@72%`): 2 rows × 8 extra keys (`44.5×40`, `r=8`, `raised@78%` fill, `13.2px text`; active/toggled keys like `-`, `:`, `CTRL` get `1px accent` stroke).
    - Row 1 (`y=7`): `tab`, `-`, `_`, `(`, `↑`, `)`, `/`, `esc`
    - Row 2 (`y=53`): `~`, `:`, `"`, `←`, `↓`, `→`, `|`, `CTRL`
  - `Keyboard` (`412×286` at `y=566`, fill `bg` `#1f1612`): top suggestion strip (`y=12`, 3 columns separated by `1×18 border` hairlines, first suggestion in `13px` Bold `accent`, others in `13px` Regular `text2`) + QWERTY keys (`35×44 r=8 raised`) + accent `⏎` Enter key (`56×44 r=8 accent`, `bg` Bold glyph).
  - `Android nav bar` shifts `y=844` → `y=852`.
  - *(Round-4 rule: while searching/typing, pinned home icons hide and the matching icon grid is shown instead of the Figma partial icon hide.)*
