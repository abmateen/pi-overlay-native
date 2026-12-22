# pi-overlay-native

A small native macOS overlay for [pi](https://github.com/earendil-works/pi) sessions.

It sits above other windows, captures keystrokes while focused, and sends the pending line to the terminal that is running `pi` when you press **Enter**.

The overlay itself is a native **Swift/AppKit** window, not a Tk window. It can
run in two ways: attach to an existing pi session (`tty` mode, started by the pi
extension) or own a headless pi session over pi's [RPC protocol](https://github.com/earendil-works/pi/blob/main/docs/rpc.md)
in a directory you pick (`self` mode, the default when launched on its own).

## What it looks like

The window is a light rounded card with a white input area (the same hairline border as the response panel) and a purple accent.
The top bar holds the profile pill, tabs, **＋**, and an icon cluster on the
right (terminal diagnostics, Response panel, settings, hide, collapse, maximize, close). Under it
sit the status pill, the folder, model and reasoning dropdowns, and the pi/ssh
PID chip, then the Sessions row, the answer panel with its action row, and —
pinned to the bottom edge — the single-line prompt card. A thin strip along the
bottom edge shows the context window usage and the output token rate (see
[Footer](#footer-context-usage-and-token-rate)).

```text
[👤 daily ▾] [ ✓ pi-overlay-native × ] [ ● /tmp × ] [ ✓ api-server × ]  ＋      >_  ▤  ⚙  👁  ▯  ⌄  ⛶  ×
READY  │  [📁 pi-overlay-native ▾]  [DeepSeek V4.1 ▾]  [🧠 high ▾]  [pi 42165]
💬 Sessions  [fix markdown tables · Oct 24                    ▾]  ＋  ⟳
 ▤ answer panel…
 ▸ Response  │  [Latest answer ▾]  💡                           ⧉   ⤓   ⤢
┌────────────────────────────────────────────────────────────────────────┐
│ type…                                                                  │
│  🎤  🖼  📎                                              ⌘ ↵ Send   ✓ Done │
└────────────────────────────────────────────────────────────────────────┘
──────────────────────────────────────────────────────────────────────────
▮▮░░░░░  60.1k / 200k   ↓57.9k          ⚡1.2s   ≈ 14.2 tok/s
```

In tty mode the label row shows the target terminal and window title instead of
the folder/model controls, with the reasoning dropdown at its right end.

Compact view (toggle in the menu-bar π menu) hides the label row and the Sessions
row entirely and moves their information into the footer (see
[Compact view](#compact-view)).

### Compact view

**Compact View** in the menu-bar π menu (saved as `compact_view` in `ui.conf`)
hides the label row — status pill, folder, model, reasoning and PID chip — and
the Sessions row, leaving the tab strip, the answer panel, the prompt card and
the footer. The answer panel and its action row widen to a 6 pt inset instead of
16 pt. It is separate from the capsule **▯ compact** textbox mode and from
**⌄** collapse.

- The folder, model and reasoning level move to the left of the footer strip as
  `📁 folder · provider/model · thinking`. The folder truncates with `…` first,
  then trailing parts drop out, before the context meter or rate is squeezed.
  In tty mode the extension includes `cwd` and `model` in its `usage` event for
  this.
- Whenever the hidden status pill has something other than `READY` to say —
  errors, busy refusals, switches, command results — that message is drawn in
  the footer in the pill's colour instead of the info cluster (errors in red,
  warnings orange, confirmations green).
- The hidden row's controls are also available from the **⚙** settings button in
  the top bar: its menu shows the current session, model and thinking level,
  and lists saved sessions, available models and reasoning levels, plus
  **New Session**, **Parallel Sessions** and **Refresh Models**.
- The same actions remain available as slash commands (also listed in the
  command palette):
  - `/session` (also `/sessions`) — open an inline session picker above the
    prompt card, listing the saved conversations with the current one checked
    and preselected; type to filter, use arrows, Return or double-click to
    switch, Esc cancels. Typing a space right after the command or picking it
    from the command palette opens the picker immediately. `/session [n|name]`
    switches directly without the picker: `n` is the 1-based list position, text
    matches the name, preview or file name. Parallel sessions open the session
    as its own child as usual.
  - `/model [name]` — open an inline model picker above the prompt card,
    listing the available models with the current one checked and preselected;
    type to filter, use arrows, Return or double-click to switch, Esc cancels.
    Typing a space right after the command or picking it from the command palette
    opens the picker immediately. `/model <name>` switches directly without the
    picker, text matches `provider/model`, the friendly name or the provider.
    `/model thinking [level]` is the reasoning variant.
  - `/refresh-models` — rebuild the model catalogue. The **↻** button is hidden in
    this layout, so this command and **⚙ → Model → Refresh Models** are the only
    ways to pick up models added since pi started.
  - `/thinking [level]` — set (or cycle, with no argument) the reasoning effort,
    the same path as the 🧠 dropdown.
  - `/parallel` — toggle Parallel sessions for the active tab (self mode only;
    tty mode reports that it needs self mode).
  - `/new` — start a new session (self mode; in tty mode pi's own command runs).
  `/session`, `/model`, `/thinking`, `/refresh-models` and `/new` are self-mode
  only; in tty mode they are typed into the terminal for pi's TUI.

### Compact textbox mode

The **▯** button in the top-right cluster hides the whole interface except one
capsule-shaped prompt on a transparent window: mic, text, `pi`/`ssh` pid, and
the Send/Cancel pill. **In tty mode the overlay opens in this mode by itself** —
the terminal already shows the conversation, so the overlay is only the prompt.
Above the capsule's right end sit an **eye** button (hide
the overlay; reopen it from the menu-bar icon) and a **⤢** button that brings the
full overlay back. A small translucent caption above the capsule names the
profile and tab the prompt will go to (e.g. `localllm · pi-overlay-native`); the
identity slot reads the RPC child's pid, or the target terminal in tty mode
(`TTY ttys009`). The
capsule opens bottom-centre on the current screen, with a 28 pt gap above the
Dock/screen edge, and returns to the previous window frame when you restore.
Enter sends, Shift+Enter inserts a newline, Esc cancels the running turn, and
the pi sessions, tabs and prompt keep running normally.
Drag the transparent strip above the capsule (or the capsule background) to
move it.

- Typing is always enabled: the overlay only receives keys while its window is
  focused, so there is no separate capture/START toggle.
- The window is resizable: drag any edge or corner. The size is remembered
  between launches; on a fresh launch it opens at 900 × 695 pt (clamped to the
  screen), centred on the visible area. The capsule is never saved as that frame.
  Extra height goes to the
  Response panel while it is open; otherwise the textbox grows with the window.
- The top-right icon cluster is **>_ diagnostics**, **▤ Response**, **⚙ settings**,
  **👁 hide**, **▯ compact**, **⌄/⌃ collapse/restore**, **⛶ maximize/restore** and
  **× close**. **⌄** shrinks the overlay to just the
  top bar (56 pt tall); **👁** hides the window — it keeps its size, position,
  prompt and running pi sessions, and comes back from **Show Overlay** in the
  menu-bar icon's menu; **×** closes the overlay. In self mode these live in the
  top bar, so they stay reachable while collapsed.
- `TTY /dev/ttys007` is the target terminal.
- In self mode, `📁 name ▾` is the working directory dropdown for the active
  tab (recent folders, **Choose Folder…**, Reveal in Finder, **Start/Restart pi**
  when the child is stopped, Close tab).
- `[model ▾]` lists the configured pi models as `provider/model` (the same
  reference pi's `--model` flag takes) and switches the active tab's RPC session
  with `set_model`. The provider's display name is in the item tooltip. The
  **↻** button beside it refreshes the catalogue: pi re-reads provider catalogs
  only when its RPC child starts, and `get_available_models` just re-reads that
  child's snapshot, so the button restarts the child (resuming this tab's session
  file, so the conversation comes back) and then re-asks. A model added to the
  provider since launch appears after that, not before. The button spins while
  the restart runs, and is refused while a turn or a compaction is in flight. In
  compact view the button is hidden: use **⚙ → Model → Refresh Models** or
  `/refresh-models`.
- `pi 42165` is the live RPC child PID for the active tab.
- The menu-bar icon is just the π badge — no text next to it. The first-response
  clock lives in the window footer (see below); hovering the icon and the per-tab rows
  in its menu still report it, and with Parallel sessions on the Sessions dropdown
  marks sessions that already have their own child with `●`. Its menu also has
  **Compact View** (see [Compact view](#compact-view)).
- The **Sessions** row is a dropdown listing the saved conversations for the
  active tab's directory, newest first. Entries show the session name (or the
  first user message when the session has none) plus a timestamp; the current
  session is checked. Pick one to resume it in the active tab — pi loads it in the
  running child, so this is a `switch_session` RPC call, not a restart. The name is
  read from the whole session file, so a session renamed halfway through a long
  conversation still shows its name rather than falling back to the first prompt. **⟳** next to it appears only for IM profiles and
  syncs threads from the bound channel.
- The Chrome-style tab strip at the top shows one tab per independent pi RPC
  session. `●` means processing (red), `✓` done (green), `!` exited. **×** closes
  a tab and **＋** opens a new one.
- The **profile dropdown** is the first control in the tab strip: profiles are
  the parent of tabs. Switching profiles swaps the whole tab strip (each profile
  keeps its own ordered tabs, pinned sessions, and active tab). The outgoing
  profile's tabs are parked in memory and their pi children keep running, so a
  prompt started there finishes while you are in another profile; switching back
  shows the result. Its menu also has New/Rename/Delete Profile (deleting stops
  those children).
- A **menu-bar status icon** (a bold π) mirrors all profiles: an orange π while
  any tab is processing, a green π when the most recent work completed, and a
  neutral template π when idle (it follows the menu-bar appearance). Its menu
  lists every profile with pending/completed
  counts plus each profile's tabs; pick a profile or tab to switch to it and
  show the overlay. Its **Show Overlay** item also brings back a hidden window,
  and it is installed in every mode so hiding is never a one-way trip.
  **Restart Overlay** relaunches the overlay window; tabs and sessions come back
  from `profiles.conf`. It is refused while a turn or compaction is running.
- The terminal window title is shown next to the TTY.
- The large text area is a real text box: the caret, arrow keys, selection, mouse placement, undo, cut/copy/paste and word wrap are the native macOS ones.
- The bottom-right status shows **Processing** while the agent is running and **Done** in green when it settles.
- A collapsible **Response** section under the textbox renders the final assistant text as GitHub-flavored Markdown, including headings, tables, lists, code blocks, and emphasis. Thinking/reasoning is hidden by default (use the 💡 toggle). Provider errors, request timeouts and failed prompt commands are shown here too (as a **Request failed** block with the provider message) and in the prompt history; automatic retries show a **Request failed — retrying n/m** notice instead of leaving the panel blank. The rendered answer is selectable; Ctrl+C or Cmd+C copies the selection, or the whole response when nothing is selected. The **💡 thinking** toggle next to the prompt-history dropdown shows the model's visible reasoning: while a turn is generating it streams live under **Thinking**, followed by the partial answer under **Response**, and the finished turn keeps both. The Thinking section is a **transcript of the whole turn**, like the TUI: every reasoning block and every tool call in the order they happened, and it stays after the turn finishes (the next prompt starts a new one). Thinking text is rendered in grey so the black final **Response** stays visually distinct. A tool call renders as its own block — the command, the tail of its output, and how long it took:

````text
Proxy died at 13:13:52 and restarted at 13:22:10 — an exact match. Checking the journal:

**⚙ bash · 2.2s**

```console
$ ssh -o BatchMode=yes p1965-stg-master 'sudo -n journalctl … | head -40'
Dec 12 13:21:35 master-1-1 sshd[1084297]: Accepted publickey for francis …
… (76 earlier lines)
```
````

Long output keeps its last 12 lines / 1400 characters and says how many earlier lines were dropped, failures are marked `· failed`, and a call still in flight reads `· running` (the status pill also shows `RUNNING BASH · 12s`, with the seconds ticking there). The elapsed time is deliberately kept out of the panel: it is markdown that would have to be re-rendered every second, which resets the panel's scroll position and any text selection. The panel follows the stream only while you are scrolled to the bottom. The call is cleared when its `tool_execution_end` arrives, or when the turn ends. The **Thinking** section only exists when the model actually returns reasoning — a model that streams none (many llama.cpp setups never send `reasoning_content`, and a discovered model can report `reasoning: false` to pi even when it thinks) shows just the answer, with `_Waiting for the model…_` while the first token is still on its way, instead of a section that sits on "Waiting for reasoning…".
- A **prompt history** dropdown beside the Response toggle lists the session's previous user prompts (newest first). Pick one to show the answer that followed it; **Latest answer** returns to the most recent turn. The list refreshes after each turn and when a session is loaded or switched. With no selection, the panel always shows the latest answer.

## Controls

| Key / control | Action |
|---|---|
| **Option + V** | Start / stop voice input |
| **Enter** | Send the pending line to the target TTY / pi session |
| **Shift + Enter** | Insert a line break instead of sending |
| **Send pill** | Reads **■ Cancel** while a turn or a compaction is running; a send is refused during a compaction (`COMPACTING — CANNOT SEND`) |
| **Esc** | Abort the running RPC turn (self mode), or a running compaction |
| **Ctrl + N** | Choose a folder and open (or switch to) a pi session there |
| **Ctrl + T** | New blank tab; choose its project directory |
| **Ctrl + W** | Close the active tab |
| **Cmd + 1…9** | Jump to the 1st…9th tab |
| **Model dropdown** | Switch the active tab's model without restarting pi |
| **↻ model refresh** | Fetch newly added models: restarts the active tab's pi child (resuming its session) because pi only re-reads provider catalogs at launch. Refused while busy. Same action as `/refresh-models`, which is the path in compact view where the button is hidden |
| **Reasoning dropdown** 🧠 | Set the thinking effort for the active tab's model; reads as a label when the model supports only `off` (see [Reasoning effort](#reasoning-effort)) |
| **Sessions dropdown** | Resume a saved session from this folder in the active tab |
| **Connect to Remote Host…** | Folder dropdown → run `pi --mode rpc` on another machine over SSH (see [Remote sessions](#remote-sessions-ssh)) |
| **＋ next to Sessions** | Start a new conversation in the active tab (like `/new`) |
| **⟳ next to ＋** | IM profiles only: take the 5 newest channel conversations that have no session and give each an empty one; press again for the next 5 (see [Messages become sessions](#messages-become-sessions)) |
| **🪄 next to ⟳** | IM profiles only: **Auto investigate**. On, every incoming channel message is investigated in that chat's tab; when the turn settles a sheet offers the drafted `REPLY:` line for editing and sending. Nothing is posted without that confirmation |
| **Prompt history dropdown** | Show the answer for a previous user prompt, or **Latest answer** |
| **Profile dropdown** | Switch, create, rename, or delete profiles; each profile owns its tab set, and the menu lists local workspaces and chat (IM) profiles in two sections |
| **New IM Profile…** | Create a tab-owning profile that also carries a Lark CLI path, a signed-in account, and the event command its streamer runs |
| **IM profile (💬)** | A normal profile with an attached chat account, listed under **Chat profiles**; switching it swaps tabs like any other profile and starts its event stream on first selection. The button reads `💬 name` |
| **New group chats become tabs** | Checkbox in **New IM Profile…**: also subscribe to `im.chat.member.bot.added_v1`, so a group the bot joins gets a folder and a tab |
| **✉ badge** | Unread chat messages received while a profile's stream is running; the menu-bar profile list and the profile button tooltip show the count and the newest line |
| **Copy Newest Chat Message** | Profile menu, when messages are waiting: put the newest one on the clipboard. Nothing is inserted into the prompt box by itself |
| **Clear Chat Messages (n)** | Profile menu: drop the queued chat messages for the active profile |
| **Footer clock** | `⏳3s` while the active tab waits for its first visible output, then `🧠1.2s` (first reasoning token, shown with 💡 on) or `⚡3.6s` (first answer token, shown with 💡 off), left of the tok/s number |
| **Parallel toggle next to ＋** | Sessions row, every self-mode profile: each session gets its own `pi` child in this tab, so switching sessions never interrupts a running turn. Saved per tab (`parallel` column in `profiles.conf`) |
| **Response Style** | Menu-bar menu: `Classic (light)` or `Terminal (mono)` answer rendering (both white background, black text), saved to `ui.conf` |
| **Compact View** | Menu-bar menu item: hide the status/folder/model row and the Sessions row, move folder/model/reasoning into the footer, and widen the answer panel; saved to `ui.conf`. Replace their controls with the **⚙** settings menu and `/session`, `/model`, `/thinking`, `/parallel` and `/new` |
| **⚙ (settings)** | Top bar: configure **Session** (saved sessions, New Session, Parallel Sessions), **Model** (available models, Refresh Models) and **Thinking** (reasoning levels); works in compact view, where `/session`, `/model`, `/thinking`, `/refresh-models`, `/parallel` and `/new` replace the hidden controls |
| **Footer Lark pill** | IM profiles only: `● Lark 2/2 · 27 ev [Stop]` — channel event-stream state and a Start/Stop button for this profile's subscriptions (`lark-cli event consume`) |
| **Menu-bar icon** | Pending/completed status across profiles (icon only; the timing stays in the footer, though the tooltip and tab rows report it). **Send Test Notification** (check that banners arrive), **Show Overlay**, **Restart Overlay**, open a profile/tab, or quit |
| **Tab strip** | Switch between independent RPC sessions; **＋** opens a new tab |
| **Cmd + V** | Paste at the caret (leading/trailing newlines are trimmed) |
| **Cmd + C / X / A** | Copy, cut, select all in the pending line |
| **Cmd + Z / Shift + Cmd + Z** | Undo / redo edits in the pending line |
| **Speak button** 🎤 | Start/stop voice input (bottom-left inside the textbox; same as Option + V) |
| **Arrows / click / drag** | Move the caret, place it with the mouse, or select text |
| **Backspace** | Delete the character or selection before the caret |
| **▯ (compact)** | Shrink the overlay to a single rounded textbox on a transparent window; the **⤢** button above it restores the full UI. tty mode starts in this mode |
| **⌄ / ⌃** in the top bar | Minimize the overlay to just the top bar / restore it |
| **⛶ (maximize)** | Expand the window to the screen's usable area (menu bar and Dock excluded); click again to return to the previous frame |
| **👁 (hide)** | Hide the window only; reopen it with **Show Overlay** from the menu-bar icon |
| **>_ (diagnostics)** | Show the debug log, open `profiles.conf`, or open pi's agent folder |
| **Send / Cancel** (⌘ ↵) | Send the pending prompt (same as Return). While a turn is running the same pill becomes **■ Cancel** and aborts it (same as Esc) |
| **🖼 (image)** and **📎 (attach)** | Attach images to the next prompt, or insert file paths into it |
| **💡 (thinking)** | Show/hide visible reasoning for the current answer; streams live while the turn is generating |
| **Ctrl+C / Cmd+C in Response** | Copy the selected text from the rendered answer; with no selection, copy the whole response (including thinking when enabled) |
| **Response icons** | Copy the answer (with thinking when enabled), save it as Markdown, or expand/collapse the panel |
| **Footer strip** | Context window usage (current / total) and the output token rate — `≈` while streaming; hover for the exact numbers and percentage. In compact view its left side shows `📁 folder · provider/model · thinking`, or the hidden status pill's message while one is showing |
| **Notification click** | Brings the overlay back on the tab whose turn finished |
| **Cmd + M** | Same as **▾ / ▴** |
| **Drag edge or corner** | Resize the overlay; the size is remembered (the Response panel takes extra height while open) |
| **×** | Close the overlay |

The overlay receives keys only while it has focus; there is no separate capture
toggle. It is not a global keylogger.

### Footer (context usage and token rate)

The bottom strip shows two numbers for the active tab:

- **context usage** — the current context estimate over the model's context
  window, e.g. `60.1k / 200k`, with a small meter that turns amber past 70% and
  red past 85%;
- **channel event stream** (IM profiles only) — `● Lark 2/2 · 27 ev` with a **Stop** /
  **Start** pill next to it: the profile's `lark-cli event consume` subscriptions, how
  many of them are running and how many events they have delivered. Stop pauses them
  (the dot turns orange, the label reads `Lark paused`, and a dead subscription is not
  retried while paused); Start resumes them. Paused is kept in memory only, so a
  restart streams again. The pill is left out when the window is too narrow to hold it
  between the context numbers and the rate.
- **first-token clock** — left of the rate, with a glyph that says *which* measurement
  you are looking at:
  - `⏳3s` — counts up from the moment the prompt was handed to pi until that output
    arrives;
  - `🧠1.2s` — the first **reasoning** token. Shown while the 💡 thinking panel is
    open, because that is the first thing on screen;
  - `⚡3.6s` — the first **answer** token. Shown with 💡 closed, because until then
    nothing is visible; a thinking model can reason for a long time first, and timing
    the reasoning there would report a number much smaller than the wait.

  Toggling 💡 re-reads whichever applies, so the glyph and the number both change. It
  includes queueing and provider prefill, which is the wait a local llama.cpp model
  makes obvious. The tooltip lists both times
  (`first thought 1.2s · first answer token 3.6s`), and falls back to `⚡` when a model
  never returns reasoning.
- **token rate** — output tokens per second for the turn that is generating, or
  for the last one while idle. It reads in the accent colour while streaming and
  in the secondary colour once the turn has settled.
- **compaction** — the tokens the last compaction freed, drawn as `↓57.9k` in green
  after the usage number. Compaction is the only thing that moves the meter without
  an answer, so the drop sits next to the number it produced; it is dropped when the
  window is too narrow for it, and a session switch clears it.

Providers only report `usage` in the final chunk of a stream, so mid-turn the
rate is an **estimate** from the characters that have streamed (chars / 4 over the
elapsed wall clock) and reads as `≈ 11 tok/s`. Once the turn ends the number is the
provider's own usage for the whole turn, drawn without the `≈`. The first 200 ms of
a turn shows no rate at all, since a rate over that little time is not readable.

The numbers come from pi: `get_session_stats` (`contextUsage.tokens` /
`contextWindow`) and the `usage` record on each assistant message. In tty mode
the extension sends them as `usage` events, throttled to one line every 400 ms
so a long streamed answer does not flood the pipe. Hover the strip for the exact
token counts, percentage, and rate. The strip is hidden in compact mode and when
the overlay is collapsed to the top bar.

### Reasoning effort

The 🧠 dropdown next to the model dropdown holds the thinking level for the
active tab's model — `off`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max`.
Changing it does not restart pi.

- **Self mode** — the list comes from `get_available_thinking_levels` and a
  selection sends `set_thinking_level`. `get_state.thinkingLevel` seeds it, and
  `thinking_level_changed` keeps it in step when pi changes the level by itself
  (`/thinking` in the terminal, or a model whose default differs).
- **tty mode** — the overlay has no command channel back into pi, so a selection
  types `/thinking <level>` into the controlling TTY and the extension sends the
  result back as a `thinking` event:
  ```json
  {"type":"thinking","level":"medium","levels":["off","low","medium","high"]}
  ```
  The level in that event is pi's *effective* level, not the one the overlay last
  picked, because pi clamps it to the model.

Levels are per model: `thinkingLevelMap` entries that are `null` are dropped, and
a model that cannot reason lists only `off`. A single level leaves the control
visible but disabled — a vanished control would read as a bug — and its tool tip
says so. In a narrow window the control drops out rather than squeezing the model
name, and it is hidden in compact mode.

### Slash commands

Typing `/` opens a small floating command list above the prompt card. For now
it contains the discoverable **skills**, the **MCP** command, `/name`, `/reload`,
`/trust`, `/compact`, `/session`, `/model`, `/refresh-models`, `/thinking`,
`/parallel`, and `/new`:

- `/skill` or `/skill:` lists the available `skill:name` commands; keep typing
  to filter.
- `/mcp` runs pi's MCP command. Its status notifications are collected briefly
  and shown in a small **MCP** sheet (RPC mode prints status instead of
  opening the TUI manager).
- `/name [name]` renames the current session; with no argument it opens a small
  name sheet. The new name is stored through `set_session_name` and is used by
  the session store/listings.
- `/reload` restarts the active tab's pi RPC process, resuming the same session
  file, so extensions, skills, prompt templates, models and configuration are
  re-read. It is refused while a turn is running (`BUSY — CANNOT RELOAD`).
- `/trust` (and `/untrust`) saves a project-trust decision for the active tab's
  folder in pi's own store, `~/.pi/agent/trust.json`, and restarts that tab's pi
  child so the project's `.pi` settings, MCP servers, extensions, skills, prompt
  templates and system-prompt files are loaded — RPC mode cannot show pi's trust
  prompt, so without a saved decision those resources are skipped. The decision is
  keyed by the folder's canonical path — `realpath`, so `/tmp/x` and
  `/private/tmp/x` are one entry — and pi applies the closest entry found on the
  folder or one of its parents, so a decision on a parent covers its subfolders.
  `/untrust` writes `false` and reloads the same way. A busy tab keeps the decision for its next launch
  (`TRUSTED — APPLIES WHEN PI STARTS`), and remote tabs refuse it — their trust
  store lives on the other machine.
- `/session` (or `/sessions`), `/model`, `/thinking`, `/parallel`, `/new` —
  the compact-view replacements for the hidden controls; see
  [Compact view](#compact-view) for arguments. `/session` and `/model` with no
  argument open their inline picker above the prompt card. In the palette,
  `/session` and `/model` also open their pickers immediately, as does typing a
  space right after the command; `/new`, `/parallel` and `/refresh-models` run at
  once.
- `/refresh-models` (`/refreshmodels`) — run the model refresh through the same
  code as the **↻** button and **⚙ → Model → Refresh Models**: it restarts the active
  tab's pi child (resuming its session file, so the conversation comes back) because
  `get_available_models` only answers from that child's launch-time snapshot, then
  re-asks a few times for the new list. Refused while a turn or a compaction is in
  flight (`BUSY — TRY AGAIN WHEN IDLE`), so run `/model` afterwards to pick the new
  entry. Self mode only — in tty mode there is no overlay-owned child to restart, so
  it reports that it needs self mode.
- `/compact [instructions]` compacts the active tab's session with the RPC
  `compact` command, the same summary pi writes for auto-compaction. Optional
  text focuses the summary, e.g. `/compact focus on the parser changes`.
  Self mode only: in tty mode the line is typed into the terminal and pi's TUI
  handles it. The status pill reads **COMPACTING** while the summary is being
  generated (pi aborts any turn in flight first), then **COMPACTED 65k → 22k**
  with the before/after token counts, or `COMPACT ERROR` / `COMPACT CANCELLED`.
  Auto-compaction reports the same way as `AUTO COMPACTED …`, and the footer
  meter is seeded from the post-compaction estimate because pi's live usage is
  null until the next answer, and the footer strip shows the freed amount as `↓43k`.
  Nothing can be sent while a summary is running (`COMPACTING — CANNOT SEND`): the
  Send pill reads **■ Cancel** for its whole duration, and pressing it (or Esc)
  aborts the summary.
- Up/Down moves the selection, Tab or Return accepts, Esc closes the list.
  Selecting a skill inserts `/skill:name ` so arguments can be added; an
  exactly typed command runs immediately.
- The list is fetched from pi with `get_commands`, so it matches the extensions,
  prompt templates and skills loaded in the session. Other command types and
  built-in TUI commands are intentionally not listed yet.

While minimized, only the top bar is clickable: text keys are ignored, but tab
switching, **＋**, **⌄/⌃**, Ctrl+T/Ctrl+W, Ctrl+N and Cmd+M still work.

## Notifications

While the overlay is hidden, every finished turn posts a system notification:
the title is the tab's name (the folder it runs in) and the body is simply
"Update is available under the tab". No answer text is copied into the
notification — clicking it reopens the overlay on that tab (switching profile
first if the tab belongs to another one). Nothing is posted while the window is
visible, and hiding does not lose anything — the notification is only a way
back.

The first notification asks macOS for permission for **Pi Overlay**. Allow it
once; if the prompt was dismissed, enable it later under **System Settings →
Notifications → Pi Overlay**.

Notifications are posted by a small helper app, `PiOverlayNotifier.app`
(`notifier.swift`), because a process spawned by the pi extension is not
allowed to use UserNotifications itself. A release install nests it in
`PiOverlay.app/Contents/Resources`; the overlay also looks in `~/Applications`,
next to its own binary, and at `$PI_OVERLAY_NOTIFIER`. `make install-notifier`
still exists for a bare dev build. Without the helper, hiding still works —
only the notification is skipped, and the debug log says so.

## Voice input

Click the **Speak** button (microphone icon at the bottom-left inside the
textbox) or press **Option + V** to dictate into the overlay. The transcript
appends to the current pending line; press
**Enter** to send it.

The first use asks macOS for:

- **Microphone** access
- **Speech Recognition** access

If you deny them, enable them in **System Settings → Privacy & Security**.
On-device recognition is used when the installed speech recognizer supports it.

## Requirements

- macOS 13 or later
- Xcode Command Line Tools (`swiftc`) — only needed to build from source
- `pi` installed
- A terminal session running `pi` (`tty` mode) or Terminal.app (`self-tui` mode)
- Key-based SSH access to any remote host you want to use in a remote tab

## Install from a release

No Xcode needed. The release ships `PiOverlay.app`, a universal (`arm64` +
`x86_64`) bundle that carries the binary, the extension, `markdown-it.min.js`
and the notifier helper inside `Contents/Resources`.

### One-liner

```bash
curl -fsSL https://raw.githubusercontent.com/abmateen/pi-overlay-native/main/install.sh | sh
```

That fetches the latest release, verifies the tarball's SHA256 against the
release's `SHA256SUMS`, installs the app, and links pi's extension to it. To
pin a version (recommended in scripts, and what the tag-pinned URL gives you):

```bash
curl -fsSL https://raw.githubusercontent.com/abmateen/pi-overlay-native/v1.0.0/install.sh \
  | sh -s -- --version 1.0.0
```

Options: `--install-extension` (only link pi's extension, for an app that is
already installed), `--apps-dir PATH` (default `/Applications` when writable,
else `~/Applications`; also `PI_OVERLAY_APPS_DIR`), `--dir PATH` (extension
directory, default `~/.pi/agent/extensions/tty-overlay`; also
`PI_OVERLAY_EXT_DIR`), `--no-notifier`, `--dry-run`, `--uninstall`,
`--keep-notifier`, `--help`. `PI_OVERLAY_ASSET_BASE` points the download at a
mirror or an air-gapped copy of the release instead of GitHub Releases.

### From an unpacked tarball

```bash
tar xzf pi-overlay-native-<version>-macos-universal.tar.gz
cd pi-overlay-native-<version>-macos-universal
./install.sh
```

The same script runs in both modes; from a directory holding the built app it
installs that copy and skips the download.

### What it installs

Two separate places:

- **The app** goes into `/Applications` (or `~/Applications`), with the
  extension, renderer and notifier helper inside the bundle.
- **The pi extension** is only a symlink:
  `~/.pi/agent/extensions/tty-overlay/index.ts` →
  `…/PiOverlay.app/Contents/Resources/extension.ts`. Updating the app updates
  the extension; the extension directory never holds a second binary.

`install.sh --install-extension` does only the second step. The installer also
clears the quarantine flag from the downloaded app, because pi spawns the
binary itself and a Gatekeeper prompt could never be answered.

Then restart pi (or `/reload`) and run `/overlay` in the terminal you want to
type into. In tty mode the overlay opens as the compact capsule; `/overlay`
again stops it.

`./install.sh --uninstall` removes the app and the extension link (and, unless
`--keep-notifier`, a legacy `~/Applications/PiOverlayNotifier.app`) and leaves
`~/.config/pi-overlay` (profiles) alone.

Releases are **signed with a Developer ID and notarized when the repository has
`DEVELOPER_ID`, `APPLE_ID`, `APPLE_TEAM_ID` and `APPLE_APP_PASSWORD` secrets**
configured; otherwise they are ad-hoc signed, which is fine for the
`curl`/`tar` install above but shows the unidentified-developer dialog if the
tarball came from a browser with quarantine already applied.

## Build

```bash
make                # bare binary: pi-overlay-native
make app            # build/PiOverlay.app (binary + extension + renderer + notifier)
make install-app    # copy the app into /Applications (or ~/Applications)
```

The bare binary is handy while editing Swift; the app bundle is the installed
shape. `make install-app APPS_DIR=/tmp/apps` puts it somewhere else.

For the release artefacts (universal `PiOverlay.app`, `.tar.gz` +
`SHA256SUMS` in `build/`):

```bash
make dist VERSION=1.0.0
```

The app carries `markdown-it.min.js`, `extension.ts` and the notifier helper in
`Contents/Resources`; a bare build expects the renderer and helper next to
`pi-overlay-native` (`make install-notifier` installs the helper into
`~/Applications` for that case).

## Run manually

From a terminal:

```bash
./run_overlay.sh        # tty mode, targeting the current terminal
./pi-overlay-native    # self mode, launches its own pi session
open build/PiOverlay.app  # the app bundle, self mode
```

`run_overlay.sh` uses the current TTY and starts the overlay in `tty` mode.

## Use as a pi extension

Load it directly:

```bash
pi --extension /absolute/path/to/pi-overlay-native/extension.ts
```

Or install the pi extension. The app provides the binary; this target only
links the extension into pi's extension directory:

```bash
make install-app        # once: build and copy PiOverlay.app into Applications
make install-extension  # link ~/.pi/agent/extensions/tty-overlay/index.ts
```

It creates `~/.pi/agent/extensions/tty-overlay/index.ts` as a link to this
checkout. `extension.ts` resolves the binary from
`PiOverlay.app/Contents/MacOS/pi-overlay-native` in `~/Applications` or
`/Applications`. Prefer the link over copying: a copied extension keeps
spawning the binary from the day it was copied, which is how a tty overlay ends
up running without newer controls such as compact mode.

The installed app can also write that link itself (useful after dragging it
into Applications):

```bash
/Applications/PiOverlay.app/Contents/MacOS/pi-overlay-native --install-extension
```

To use a binary that is not in Applications, for example the bare
`./pi-overlay-native` you just built, point the extension at it:

```bash
export PI_OVERLAY_BIN=/absolute/path/to/pi-overlay-native
```

The extension:

- streams newline-delimited JSON events to the overlay through the child process's **stdin**,
- sends `{"type":"status","value":"processing"|"done"}` on agent lifecycle,
- sends the final assistant text as `{"type":"response","text":"..."}`,
- sends the session's prompt/answer pairs as `{"type":"queries","items":[...]}`,
- sends the footer numbers as `{"type":"usage","contextTokens":60124,`
  `"contextWindow":200000,"tokensPerSecond":14.2,`
  `"estimatedTokensPerSecond":11.3,"cwd":"/path/to/project",`
  `"model":"provider/model"}` — pi's own context estimate
  (`getContextUsage()`) plus the output token rate for the streaming turn, either
  reported usage or the char-count estimate used while the provider has not
  reported any, throttled to one line every 400 ms. `cwd` and `model` feed the
  compact-view footer info; `model` is `null` when no model is selected,
- sends the reasoning level as `{"type":"thinking","level":"medium",`
  `"levels":["off","low","medium","high"]}` on session start, model change, and
  level change, so the dropdown mirrors pi's effective level (see
  [Reasoning effort](#reasoning-effort)),
- seeds the response panel and prompt-history dropdown from the current session
  when the overlay starts or the session changes,
- keeps the overlay running when you switch conversations (only `quit` and
  `reload` stop it), and reseeds it on the next `session_start`,
- detects pi's TTY with `ps -o tty= -p <pi-pid>`,
- starts `pi-overlay-native --mode tty --tty /dev/ttysXXX`,
- does **not detach** the child, so it inherits pi's controlling TTY,
- kills any old overlay for that TTY,
- stops the overlay on `session_shutdown`,
- adds a `/overlay` command to start/stop it manually.

It does **not** auto-start on session start.

## Self mode (default, RPC)

Running the binary with no mode argument starts its own pi process:

```bash
./pi-overlay-native                      # pi in the last used directory
./pi-overlay-native --dir ~/code/project # pi in a specific directory
```

The initial directory is resolved from `--dir`, then `PI_OVERLAY_DIR`, then the
last directory used, then the overlay's working directory, then `$HOME`.

### How it works

Each tab spawns its own:

```text
pi --mode rpc
```

with that tab's selected directory as its working directory. Enter sends a
`prompt` command to the active tab's child over stdin. The overlay consumes that
child's JSONL event stream from stdout:

- `agent_start` → **Processing**
- `agent_settled` → **Done** + final Markdown response
- `message_end` → authoritative assistant text
- `message_start` / `message_update` / `message_end` `usage` → output token rate
  and the running context estimate for the footer strip
- `assistantMessageEvent` text/thinking deltas → the streamed char count the footer
  shows as `≈` while usage is still zero
- `get_session_stats` → `contextUsage` (`tokens` / `contextWindow`) for the
  footer strip, refreshed after each settled turn
- `get_entries` → active-branch prompt/answer pairs for the prompt-history dropdown
- `extension_ui_request` → confirm / select / input / editor dialogs
- `response(success: false)` → error status

The current model comes from `get_state`; the dropdown is populated from
`get_available_models` (labelled `provider/model`, since pi's `name` field is
sometimes padded with generated ids) and selecting an entry sends `set_model`.
Switching sessions also re-reads the model that session last used. The session,
conversation, and RPC child stay alive; the new model applies to subsequent
turns.

`get_available_models` answers from the child's in-memory snapshot; the snapshot
is refreshed from the provider once, when the child starts (pi's RPC mode has no
refresh command). That is why **↻** restarts the child instead of just
re-requesting the list.

This means no Terminal window, no TIOCSTI, and no Automation or Accessibility
permission. Folder switching and session management happen entirely in the
overlay.

- **Ctrl+T** opens a blank tab and asks for a project directory; the RPC child
  starts only after a directory is selected.- **Ctrl+N** or the folder dropdown opens `NSOpenPanel`; choosing a folder
  focuses an existing tab for that directory or opens a new one.
- Each tab has its own RPC child, input buffer, model state, status, and
  dedicated Markdown response view. Switching tabs preserves all of that.
- The dropdown lists the last 10 directories. Re-selecting a directory that
  already has a tab just switches back to it.
- Use **Close tab** in the dropdown or **Ctrl+W** to stop that tab's RPC child.
  RPC children are also stopped when the overlay exits.
- All tabs are independent: one tab can be processing while another is idle or
  showing a previous result.
- Tabs belong to the active profile and are remembered in
  `~/.config/pi-overlay/profiles.conf` (see below) and restored on the next
  launch. Only the active tab starts a pi child at launch; the others start when
  you first select them. A restored tab resumes its pinned session, or the newest
  session for its directory, so the response panel and the prompt-history
  dropdown are populated with the previous questions immediately.
- pi is found via `PI_OVERLAY_PI`, common Homebrew paths, or the login shell's
  `PATH`.
- The RPC child inherits your login-shell environment, so provider keys exported
  from `.zprofile`/`.zshrc` and Homebrew's `PATH` work even when the overlay is
  launched from Finder.
- Each tab is a separate `pi --mode rpc` process; memory and provider usage
  scale with the number of open tabs. A remote tab's child is `ssh`, which
  carries the same JSONL protocol to a `pi --mode rpc` on the other machine.

### Remote sessions (SSH)

A tab can drive pi on another machine instead of this Mac. pi's RPC protocol has
no socket, so the overlay runs

```text
ssh -T -o BatchMode=yes host -- sh -lc 'exec pi --mode rpc …'
```

as the tab's child. Its stdin/stdout are the remote pi's stdin/stdout, which is
exactly what a local tab already talks to. Everything about the session — pi's
configuration, `auth.json`, project `.pi` files, shell tools, working directory
and session store — stays on the remote machine.

Open one from the folder dropdown → **Connect to Remote Host…**. This is two
steps:

1. Enter a `~/.ssh/config` alias or `user@host` (optional `:port`) and press
   **Connect**. The overlay runs one SSH round trip (`pwd -P` + `command -v pi`)
   and reports auth/host-key/PATH problems before anything else happens.
2. A **folder browser** opens at the remote home (or the last folder used on
   that host). Double-click a folder or use **Enter** to go in, **↑ Up** to go
   back, and **Open Folder** to use the current directory. The path field at the
   top is always editable, so you can paste an absolute path or `~/…` directly
   (the `~` is expanded on the remote side, not on the Mac).

Remote folders are remembered in the dropdown with a ☁ and saved in
`profiles.conf` as

```text
ssh://user@host:2222/absolute/path	/absolute/path/to/session.jsonl
```

Tabs show `☁ name` in the tab strip, the window title includes `host:path`, and
the header PID is the local `ssh` client (the remote pi PID is not visible from
the Mac). The Sessions row is read from the remote
`~/.pi/agent/sessions/--<encoded-cwd>--/*.jsonl` store over a single batched SSH
call; the model dropdown, streaming status, Markdown response, prompt history,
session switching, `/new`, dialogs and abort all work unchanged.

Environment and credentials:

- The remote pi inherits the **remote** login shell's environment
  (`sh -lc`, or the executable in `PI_OVERLAY_REMOTE_SHELL`, e.g. `zsh`). It never
  receives the Mac's environment or provider keys.
- Credentials come from the remote `~/.pi/agent/auth.json` (run `/login` there)
  or from variables exported in the remote login profile (prefer `.zshenv` /
  `.zprofile`, which login shells read).
- SSH runs with `-T` (no pty, so stdout stays raw JSONL) and `BatchMode=yes` (no
  password prompts; a GUI app has no terminal). Accept a host key once in
  Terminal (`ssh host`) before using it here.
- SSH agent forwarding is **not** enabled. If the remote needs git-over-ssh,
  give it its own key rather than exposing the Mac's agent.

Tuning:

| Variable | Effect |
|---|---|
| `PI_OVERLAY_SSH` | ssh executable (default `/usr/bin/ssh`) |
| `PI_OVERLAY_REMOTE_SHELL` | remote shell used to load the login environment (default `sh`) |
| `PI_OVERLAY_REMOTE_PI` | absolute path to `pi` on the remote (skips the PATH lookup) |
| `PI_OVERLAY_SSH_CONTROL=0` | disable SSH connection sharing (`ControlMaster`) |

Remote limitations:

- The overlay cannot attach to a `pi --mode rpc` that is already running in a
  remote terminal. It starts its own remote RPC process and resumes the same
  session file; two front-ends on one session file behave like two local tabs.
- A dropped SSH connection ends that tab's remote pi (stdin EOF). Open the
  location again and pick the session in the Sessions row to continue.
- Remote entries in `profiles.conf` must use absolute paths; the connect sheet
  writes them that way. A hand-edited `~/…` remote path is kept but not started.
- The remote `pi` must be startable without prompts and already configured for
  its models and credentials.

### Saved sessions row

Under the header row, the overlay lists the saved pi sessions for the active
tab's directory:

- Read from pi's own store: `~/.pi/agent/sessions/--<encoded-cwd>--/*.jsonl`
  (honours `PI_CODING_AGENT_DIR` / `PI_CODING_AGENT_SESSION_DIR`).
- Newest first, capped at the 40 most recent files. Labels use the `/name`
  session title when set, otherwise the first user message; item tooltips have
  the full path and last-activity time.
- The popup shows the current session (checked in the menu). Picking another
  entry sends `switch_session` to that tab's RPC child and shows the resumed
  session's last assistant answer, so you can pick up where you left off.
- The **＋** button right after the popup starts a fresh conversation in the same
  tab and pi process (equivalent to `/new`). It is disabled while there is no
  live pi child and refused while a turn is running (`BUSY — CANNOT START NEW
  SESSION`).
- Switching is refused while a turn is running (`BUSY — CANNOT SWITCH`); abort
  with **Esc** first.
- The list is rescanned when you switch tabs, when a turn settles, and after a
  session switch. For remote tabs the same list is read from the remote host
  over SSH (see [Remote sessions](#remote-sessions-ssh)).

### Profiles and remembered tabs

The overlay is organised like Chrome profiles: every tab belongs to exactly one
profile, and each profile keeps its own ordered tab set, pinned sessions, and
active tab. The **profile dropdown** at the start of the tab strip switches the
whole tab strip at once; its menu lists the profiles in two sections — **Local
profiles** (workspaces) and **Chat profiles** (IM accounts) — followed by
**New Profile…**, **New IM Profile…**, **Rename Profile…**, and **Delete
Profile…**. An empty section is left out, so a workspace-only setup shows no chat
heading. An IM profile is the same tab-owning profile with optional
`provider`/`cli`/`user`/`event` keys added (see
[IM profiles](#im-profiles-lark)).

Profiles are stored in a plain-text file next to the old tab file:

```text
~/.config/pi-overlay/profiles.conf
```

```text
# pi-overlay: profiles. Each [name] section lists its tabs.
# '*' marks the active tab; 'active' names the profile opened on launch.
active = daily

[daily]
* /Users/me/code/project-a	/Users/me/.pi/agent/sessions/--Users-me-code-project-a--/2026-01-01T10-00-00-000Z_abc.jsonl
  /Users/me/code/project-b

[work]
  /Users/me/code/project-c
```

- `active = name` selects the profile restored at launch. If the name is
  missing, the first profile is used.
- Each `[name]` section owns the tab lines that follow it.
- Optional `provider = lark`, `cli = …`, `user = …`, `user_id = …`, `app = …`,
  `app_id = …`, `event = …`, `watch = …`, `root = …`, `sync = …`, `sessions = …`,
  `bot = …` and `investigate = on` lines mark an IM profile; they come before its tab lines. `event` is
  the shell command its event streamer runs, `watch` adds event keys (one child each),
  `root` is the folder a newly joined chat gets a tab in, `sync` is how many
  conversations one ⟳ press creates (default 5), `sessions` is `messages` (default) or
  `threads`, and `bot` is the bot's own open id when you want to skip the learned
  lookup.
- `*` marks the tab that was active; it is restored as the active tab.
- The optional tab-separated session file is the conversation the tab was last
  viewing (updated when you pick one in the Sessions row and when pi reports the
  active file). Without it, the newest session for the directory is resumed
  (local tabs; remote tabs start a new conversation unless pinned).
- Paths may use `~`. Blank lines and `#` comments are ignored.
- Remote tabs are written as `ssh://[user@]host[:port]/absolute/path` (for
  example `* ssh://me@192.168.1.21/srv/app`); the session column is the absolute
  path on that host. Plain paths are local tabs.
- The file is rewritten whenever a profile's tab set or active tab changes.
  Before each rewrite the previous version is kept as `profiles.conf.bak`, so a
  bad write can be recovered by copying that file back.
- Preview runs (`PI_OVERLAY_PREVIEW=…`) render a PNG and use a scratch file in
  the temp directory; they never read or write your profiles.
- Directories that do not exist right now (unmounted volume, deleted project)
  are skipped at launch but kept in the profile so they come back.
- Symlinks are written through, so you can point `profiles.conf` at a dotfiles
  repo.
- Override the location with `PI_OVERLAY_PROFILES=/path/to/profiles.conf`
  (or set `XDG_CONFIG_HOME`).
- On first run, an existing `~/.config/pi-overlay/tabs.conf` (or the file named
  by `PI_OVERLAY_TABS`) is imported into a profile named `default`. After that
  `profiles.conf` is authoritative.
- `--dir` on the command line wins over the remembered tabs.
- Only the restored *active* tab spawns a `pi --mode rpc` child at launch; the
  others start lazily when selected, so restoring ten tabs does not start ten
  pi processes.

### IM profiles (Lark)

An IM profile is a normal profile that also carries a chat-account
configuration. It owns tabs exactly like a workspace profile: selecting it
switches the tab strip, and it keeps its own directories, pinned sessions and
active tab. The profile menu lists local workspaces and chat accounts in two
sections (**Local profiles** / **Chat profiles**), and an IM profile's button
reads `💬 name`; its tooltip shows the CLI and account.

**New IM Profile…** in the profile menu asks for:

- **Provider** — Lark (more providers will be added here).
- **CLI path** — the chat CLI executable, pre-filled from `PI_OVERLAY_LARK_CLI`,
  then `PATH`, then the usual Homebrew locations (normally `lark-cli`).
  **Browse…** picks an executable directly.
- **User profile** — an account already signed in to the CLI. The Lark scanner
  reads `~/.lark-cli/config.json` (also `~/.config/lark-cli/config.json` and
  `~/.config/lark/config.json`; override with `PI_OVERLAY_LARK_CONFIG`),
  flattens each app's `users` array, and offers `user · app · open id`. You can
  type a different user name or open id.
- **Event command** — the shell command whose stdout is the event stream. It is
  pre-filled with the provider default and stays editable, so what runs is
  visible in `profiles.conf` instead of being derived silently. For Lark the
  default is `lark-cli event consume im.message.receive_v1 --as bot --profile <app>`.
- **New group chats become tabs** — checked by default; it is the second
  subscription (`im.chat.member.bot.added_v1`) that turns a group the bot joins
  into a tab. See [New group chats become tabs](#new-group-chats-become-tabs).
- **Profile name** — the label shown in the menu; suggested from the selected
  app and user and editable.

The new profile opens immediately with a blank tab, just like **New Profile…**.
It is stored in the same `profiles.conf`; the IM keys come before the profile's
tab lines:

```text
active = glintsiq

[glintsiq]
* /Users/me/code/project

[Lark · jr · Abdul Mateen]
provider = lark
cli = /opt/homebrew/bin/lark-cli
user = Abdul Mateen
user_id = ou_9c918415b28295dbb9fe6bf12a098722
app = jr
app_id = cli_aa0cc4d0a539deef
event = lark-cli event consume im.message.receive_v1 --as bot --profile jr
watch = im.chat.member.bot.added_v1
root = /Users/me/code/lark-work

* /Users/me/code/lark-work
  /Users/me/code/lark-tools
  /Users/me/code/lark-work/Team - Alpha
```

The CLI/account keys are optional; profiles without them remain ordinary
workspace profiles. **Rename Profile…** and **Delete Profile…** behave the
same for both kinds.

#### The event stream (the watchdog)

Selecting an IM profile for the first time starts its **event command**; the
profile opened at launch counts as selected, so its stream starts then too.
That stream is the watchdog: it is read continuously, not polled and not asked
for a batch. Each child's stdout pipe is drained by a `readabilityHandler` as
bytes arrive, the bytes are split into NDJSON lines on a background queue, and
each JSON object is handed to the main queue for the UI. There is no timer and
no request/response step — an event sits in the pipe until the handler runs.

The command runs under `zsh -lc`, so a login-shell `PATH` finds the CLI, and two
kinds of extra input are available to it:

- **stdin** — closed when the overlay stops the stream, which is how a consumer
  loop is told to exit.
- **environment** — `PI_OVERLAY_IM_PROFILE`, `_PROVIDER`, `_USER`, `_USER_ID`,
  `_APP`, `_APP_ID` and `_CLI` describe the profile, so one script can serve
  several accounts.

stdout is read as newline-delimited JSON, one object per line. Lines that are
not JSON (`lark-cli` prints ready/exit markers on the same pipe) are kept as
the last status line instead of being dropped; a line on stderr is kept as the
failure reason, so the tooltip says `Stream: exited 2 — resolved identity "user"
… only supports: bot` instead of just `exited 2`.

`lark-cli event consume` subscribes to exactly one EventKey, so a profile can run
**several children**, one per key. The `watch` key lists the extra keys (comma
or space separated); it defaults to `im.chat.member.bot.added_v1` and
`watch = none` disables them. Derived commands pass `--as bot`, because every IM
key is bot-scoped and `lark-cli` otherwise picks the signed-in user identity and
refuses to start:

```text
event = lark-cli event consume im.message.receive_v1 --as bot --profile jr
watch = im.chat.member.bot.added_v1
```

A key that the `event` command already consumes is not subscribed twice.

A stream is started **once per profile** and then kept: each child is a
subscriber (`event consume` holds a subscription on the local event-bus daemon),
so a second copy would deliver every message twice. In particular:

- Switching to another profile does **not** stop the stream; a parked profile
  keeps receiving messages, which is what makes the unread badge useful.
- Selecting the profile again while the child is alive is a no-op.
- A child that exits on its own is restarted automatically with backoff (15 s, 45 s,
  120 s, then it gives up and says so in the log). `lark-cli event consume` exits when
  its subscribe call fails — a 429 on the token endpoint is enough — and without this
  the dead subscription stayed dead until the profile was re-selected: the
  `im.chat.member.bot.added_v1` child was once dead for half a day that way. A working
  stream (one event) resets the backoff; an explicit stop (delete profile, quit, rename)
  is never retried. Selecting the profile again still restarts dead children too.
- **Delete Profile…** and quitting the app stop it (stdin is closed, which
  `lark-cli` honours, with SIGTERM as the fallback). If the overlay crashes, the
  pipe closes on its own and the consumers exit the same way.
- A rename keeps the children running; only their tooltip/log label is re-keyed,
  since restarting would briefly run two subscribers.

Incoming messages are never sent to pi and **never typed into the prompt box** —
a chat message must not look like something you wrote, and it must not be able
to hijack a draft or a running turn. Instead:

- the message queues per profile (newest 20 kept, a busy group is trimmed with a
  log line). The queue length shows as **✉ n** in the menu-bar profile list and
  in the profile button tooltip, which also shows the newest line, and the
  status pill flashes `IM MESSAGE · 2`.
- the only way a message reaches the prompt is by hand: **Copy Newest Chat
  Message** in the profile menu puts it on the clipboard, so a normal **Cmd + V**
  pastes it. **Clear Chat Messages (n)** drops the queue.
- messages whose `sender_id` is the profile's own `user_id` are dropped, so a
  reply is not fed back to pi as a new prompt.

A record with `text`, `message`, `content` or `body` supplies the message body,
and `sender_id` or `sender` supplies the author, so Lark's own
`im.message.receive_v1` records work as-is and a hand-written bridge can send
`{"event":"message","text":"…"}`. Events without a body still update the
stream's event count, which is what proves the pipe is alive.

#### New group chats become tabs

The `im.chat.member.bot.added_v1` subscription is handled as a watchdog rule:
being added to a chat creates a **tab** for it in that profile, so a new group is
reachable without editing `profiles.conf` by hand.

- A tab is a working directory, so the chat gets a folder: `<root>/<group name>`.
  `<root>` is the profile's `root` key when set, otherwise the folder of the
  profile's first tab (so groups land next to the rest of that profile), otherwise
  `~/<Provider> chats`. Set `root = ~/Work/Glints/Lark` to pin it.
- The group name is sanitised into a folder name: `/`, `\` and `:` become ` - `,
  the rest is kept (`Team / Alpha` → `Team - Alpha`), and a chat without a usable
  name falls back to `chat-<last 6 of the chat id>`.
- Not every `bot.added` event carries the chat's name — some have only `chat_id`. The
  name is then resolved with `im chats get` before the folder and tab are made, and a
  chat id is never used as a folder name.
- A chat first seen through a **message** has no name yet, so it is mapped to the
  profile's own folder. When its name becomes known (a `bot.added` event, or the repair
  pass at stream start that reads `+chat-list`) it is **upgraded** to `<root>/<name>`:
  the folder is created and the tab added, instead of reporting "tab exists" at the
  root. This is what made adding the bot to *Site Reliability Engineering* look like
  nothing happened.
- The tab is **added, not activated**: whatever you are working on keeps focus,
  and pi for the new folder starts lazily when you select it.
- The same chat never gets a second tab, whether its folder is already open in a
  parked profile or only present in `profiles.conf`.
- A chat added while another profile is on screen still gets its tab and its
  folder: the tab is parked with the profile's runtime and the path is written to
  `profiles.conf` immediately, so a restart in between does not lose it.

#### Messages become sessions

A chat message opens an empty pi session inside its chat's folder, so it is
pickable in the **Sessions** row immediately — before anyone writes anything in
it. Nothing is sent to pi: the session is created on disk with a name and no
messages, and the message itself still lands in the unread queue as usual.

- What counts as a conversation is the profile's `sessions` key. **`messages`** (the
  default) makes every top-level message its own conversation — what a monitoring
  channel needs, since its alerts are standalone cards that never belong to a
  thread. **`threads`** only gives sessions to messages carrying a `thread_id`; in a
  group a thread is created by replying, so the announcing event is the reply
  (`thread_id` plus a `root_id`).
- A reply **joins** the conversation of the message it answers: the root id is the
  identity, so one thread never gets several sessions. The mapping records both the
  thread id and the root id, so either key finds the session later.
- A message that **@mentions this bot** always gets a session, even with `sessions =
  threads` and even when it is a plain message: being addressed directly is a request
  to this account. This includes messages sent from the account's own user, which is
  what mentioning your own bot looks like — those are still kept out of the unread
  inbox (no echo of our own text), but they do open the session.
- Mention detection matches *this profile's* bot only: an `@iq` mention needs an `iq`
  IM profile with its own stream, since the open id belongs to that app.
- A mention in a conversation that **already has a session** — a reply inside a thread
  that was opened earlier — brings that session to the front instead of creating a
  second one: the tab for that chat is activated and, if it was showing another
  session, switched to it through `switch_session` (or a restart when the child is not
  running). Never mid-turn: then it only flashes `MENTION · BUSY`.

#### Auto investigate

The 🪄 toggle at the end of the Sessions row (**Auto investigate**, `investigate = on`
in `profiles.conf`, off by default) turns every incoming channel message into a turn in
that chat's tab:

1. the message is queued for the unread badge as usual, and the chat's tab and session
   are created if they do not exist yet (starting that tab's `pi` child in the
   background when it has none);
2. the session is asked to investigate — what the message means, what is wrong, what to
   do — and to end with a single `REPLY:` line holding a short, channel-ready answer;
3. when the turn settles, a sheet shows that `REPLY:` line in an editable box with
   **Send to Lark** and **Discard**. Nothing is posted until Send, and it is posted as a
   reply to the message that triggered it (`+messages-reply`, in the thread when the
   message came from one).

Safeguards: messages sent by **this bot** are never investigated, so its own replies
cannot loop; a turn that fails shows no sheet (the failure text is never offered as a
channel message); and everything is logged as `im auto investigate …` /
`im auto investigate ready … reply=…` / `im auto investigate send …`. Its metadata records `via = mention`. Detection compares
  `mentions[].id` with the bot's own open id, which is learned once per profile from
  the chat's bot list (`+chat-members-list --member-types bot` reports `app_id` beside
  `member_id`) and cached in `im-chats.json` under `bots`; `bot = ou_…` in
  `profiles.conf` overrides it. Until that one lookup has run (it starts with the
  event stream) a mention cannot be recognised, so the session is missed — with
  `sessions = messages` the message still gets one.
- On a reply the root message is fetched once (`+messages-mget`) so the session is
  named after what it is about instead of its first "ack"; if that lookup fails the
  reply's own text is used. A top-level message is named after itself.
- The session file is exactly what pi writes for an untouched session: a
  `version 3` header plus one `session_info` entry holding the name
  (see pi's `docs/session-format.md`), in
  `~/.pi/agent/sessions/--<folder>--/<timestamp>_<id>.jsonl`. `pi --mode rpc
  --session <file>` opens it and reports `messageCount: 0` with that name.
- Name: what the first message says, cleaned for a label — mentions (`@_user_1`,
  `@Name`) are dropped, rich-message markup becomes `[file]`/`[image]` (or the
  file's own name when it has one), HTML and entities are stripped, whitespace is
  collapsed, and the result is cut to 60 characters at a word boundary. A thread
  with nothing usable is named `Thread <last 6 of the thread id>`.
- The chat is resolved through the persisted map below, so a thread in a chat that
  was discovered by `bot_added` earlier — even in a previous run — lands in that
  chat's folder. An unknown chat without a name shares the profile's own folder
  (the folder of its first tab).
- Redelivered events and repeated thread starts reuse the recorded session; a chat
  thread never gets two empty sessions.

The live event stream only sees threads that start while it is running, so the
Sessions row has a **⟳** button (**Sync threads**) on IM profiles that catches up
from the channel itself:

- It scans channel history backwards from the newest message
  (`+chat-messages-list --page-all --page-size 50`, as the bot) and collects each
  conversation, newest first — every top-level message with `sessions = messages`,
  only threaded ones with `sessions = threads`. A conversation without a session
  gets one (same file, same naming as above); ones that already have theirs are
  skipped, and deleting a session file makes the next sync recreate it.
- **One press creates at most 5 sessions**, the newest conversations first, so the
  session list is not flooded with a channel's whole history (a busy channel reaches
  back to 2024). `sync = 5` in `profiles.conf` changes the budget (1…200).
- Pressing ⟳ again continues with the next-newest conversations that have no session
  yet; it does not re-read what it already created. The status pill says
  `SYNCED 5 THREADS · OLDER REMAIN` while a channel has more.
- Every press reads the **newest window first** (3 pages, 150 messages), so threads
  created since the last press are always picked up; the stored pagination cursor is
  only used for a second, older window when the newest one did not fill the budget.
  (Reading only from the cursor meant new threads stopped appearing once one deep
  press had run.)
- The channel is the one bound to the active tab's folder. A folder created from a
  chat name (`<root>/Project 1965`) binds automatically by matching the bot's chat
  list; otherwise a small menu of the bot's channels appears once, and the pick is
  saved.
- It is a burst of rate-limited API calls, so the button disables itself while it
  runs and retries `429` responses with a backoff. The status pill reports
  `SYNCED n THREADS`, `SYNCED n THREADS · OLDER REMAIN`, `NO NEW THREADS`,
  `NO THREADS IN CHANNEL` or `SYNC FAILED`; `/tmp/pi-overlay-native.log` records
  `pages`, `messages`, `threads`, `created`, `skipped`, `complete` and `more` for
  every press. Remote folders are refused — the sessions live on the machine that
  runs pi.
- `PI_OVERLAY_TEST_SYNC=1` presses it after launch for scripted checks.

Each generated session also remembers **which Lark message it came from**. The ids
are written in two places, so the trail survives either one being deleted:

- `~/.config/pi-overlay/im-chats.json`, under `sessions` (keyed by session file):
  `chat_id`, `message_id` (the message that created it), `thread_id`, `root_id`
  (for a reply), `message_link` when Lark returned an app link, and the title.
- inside the session file itself, as a `custom` entry pi keeps as metadata and
  never sends to the model (a mention-triggered session also carries `"via":
  "mention"`):
  `{"type":"custom","customType":"pi-overlay.lark","data":{…}}`. `pi --mode rpc
  --session <file>` still opens the session with `messageCount: 0`.

The Sessions row shows them in its tooltip (`Lark message om_…`, `Thread omt_…`,
`Chat oc_…`, and the link).

Chats and threads are remembered in `~/.config/pi-overlay/im-chats.json`
(`PI_OVERLAY_IM_CHATS` overrides the path):

```json
{ "chats":   { "<profile>": { "<chat_id>": "<folder>" } },
  "threads": { "<profile>": { "<chat_id>|<thread_id>": "<session file>" } } }
```

Deleting the file forgets the mappings; folders, tabs and sessions stay on disk.
Previews use a scratch copy, like `profiles.conf`.

The profile tooltip reports the state — `Stream: running (pid 1234, pid 1235) ·
12 event(s)`, `Stream: exited 1 — …`, `Stream: 2 subscriber(s), start when the
profile is selected`. Set `event = none` to turn the streamer off for a profile
that would otherwise inherit the provider default; the tooltip then reads
`Stream: disabled`.

The first IM build used a separate `im-profiles.conf`. On the next launch those
entries are imported into `profiles.conf` as tab-owning IM profiles, and the old
file is renamed to `im-profiles.conf.migrated`.

### Building without the Lark / IM features

Release builds compile the IM profile features out. The Makefile passes
`-D IM_DISABLED` to the `universal`, `stage` and `package` targets; the dev `make`
target keeps them. `make IM=1 universal` builds a distribution **with** them, and
`PI_OVERLAY_IM=0` turns them off at runtime in a build that has them (useful for
testing).

With the flag off:

- the profile menu has a single **Profiles** section and no **New IM Profile…**;
- the Sessions row has no `⟳` sync or `🪄` auto-investigate button, and the footer has
  no `Lark …` pill — an IM profile behaves like an ordinary workspace profile;
- no `lark-cli event consume` child is ever started, so nothing subscribes to the chat
  event bus;
- the IM keys in `profiles.conf` are still read and written, so opening a profile in a
  build without the flag neither loses its chat account nor rewrites it.

### Parallel sessions

By default a tab owns one `pi --mode rpc` child and choosing another session in the
Sessions dropdown sends `switch_session` to it — pi then drops what the current session
was doing. The split-pane toggle in the Sessions row, right after **＋**, turns on
parallel sessions **for that tab** (accent-tinted while on; saved with the tab in
`profiles.conf` as a `parallel` flag column). With it on, the session is the unit of
parallelism: the tab stays one tab, but every session it shows gets its own `pi --mode
rpc` child (a *slot* — its own process, transcript, thinking, footer numbers and turn):

- **Sessions dropdown** — picking a session shows it in the same tab. A session this tab
  already runs just switches the view back to its child (marked `●` in the list, with a
  tooltip saying whether its turn is still running). A session it has not opened yet
  starts its own `pi --mode rpc --session <file>`, so the session being left keeps
  running in the background — nothing is sent `switch_session`.
- **＋** (new session) starts a fresh `pi` in a new slot of the same tab; the previous
  session keeps its child and its turn.
- **Tab strip** — while a background slot is running a turn the tab shows `◐` (the
  active session's own `●`/`✓` wins when it is the busy one).
- **Running background sessions** keep updating their own state (text, thinking, tool
  activity, footer numbers) and still notify on settle. Dialogs from `extension_ui`
  are queued with the session that asked, so they are answered on the right child.
- **Restart / close** — restarting the session restarts only the active slot's child;
  closing a tab stops every child it owns. Changing a tab's folder drops the slots that
  belonged to the old folder.
- **profiles.conf** — one line per tab, optionally a third `parallel` column after the
  session: `path⇥session⇥parallel`. Only the active session of a tab is persisted; the
  other slot children are per-run and go away on quit.

### Response style

The answer panel renders markdown in one of two styles, both on a white background
with black text. `Classic` (default) is the proportional document look described
above; `Terminal` is a monospace look modelled on the pi TUI's answers — headings
with a `#` prefix, dashed rules, and markdown tables drawn as Unicode boxes the way
the pi TUI draws them (`┌─┬─┐` borders) instead of as an HTML table — wide cells wrap
to the panel width and shrink to fit. Classic keeps the HTML table.

Pick it in the menu-bar menu under **Response Style**, which is saved to
`~/.config/pi-overlay/ui.conf`:

```text
response_style = terminal
```

or set `PI_OVERLAY_RESPONSE_STYLE=terminal` for one run without saving it (the env var
wins over the file). Switching reloads every open response view, so the current answer
re-renders in place. Both palettes live in `markdownClassicCSS` / `markdownTerminalCSS`
in `pi_overlay_native.swift`, so tuning colours is a one-block edit.

### Limitations

Because RPC is headless, the overlay is the pi UI:

- pi's TUI (tool transcript, diffs, keybindings, session browser) is not
  shown. The overlay shows per-tab status, the final assistant response, and a
  per-tab model dropdown.
- TUI-only extension features such as custom terminal components are degraded;
  supported dialogs are forwarded by the overlay.
- Project trust cannot be *prompted* in RPC mode, so pi falls back to a saved
  decision (`~/.pi/agent/trust.json`) or `defaultProjectTrust` and otherwise skips
  project `.pi` settings/extensions. Run `/trust` in the overlay to save that
  decision for the active folder; it restarts the tab's pi child so the newly
  allowed resources load.
- The overlay does not expose every pi CLI flag yet (`--model`, `--approve`,
  etc.). Set defaults in pi's configuration or the login environment.

### Notifications

A finished turn posts `Update is available under the tab` when the window is hidden;
clicking it brings the overlay back on that tab. Posting goes through
`PiOverlayNotifier.app`, because macOS refuses `UserNotifications` for a process that
was not launched as an app bundle (the extension starts the overlay).

Delivery is easy to get wrong silently, so the helper reports what the system said to
`/tmp/pi_overlay_notifier.status` (`event=post authorized=2 alert=2 sound=2`, then
`event=posted`), and the overlay reads it back two seconds later: a clean post logs
`notifier status=posted`, anything else logs the raw line and flashes
`NOTIFICATION NOT SHOWN` (allowed but dropped — Focus, per-app banner style) or
`ALLOW NOTIFICATIONS FOR PI-OVERLAY` (never granted). `open`'s exit status is checked
too, so a helper that never launched is no longer logged as a posted notification.

**Send Test Notification** in the menu-bar menu posts one immediately, which is the
quickest way to tell a delivery problem from a "the turn finished while I was looking
at the window" non-event. `open -n ~/Applications/PiOverlayNotifier.app --args --status`
prints the same state without posting.

## Self TUI mode (optional)

The previous Terminal-launcher backend is still available:

```bash
./pi-overlay-native --mode self-tui --dir ~/code/project
```

It launches `pi` in a new Terminal.app window and injects keystrokes with
AppleScript/System Events. Use it when you want pi's full TUI visible. It needs
Automation permission (and Accessibility for the fallback).

## Modes

The Swift binary supports:

```bash
# Launch and own a headless RPC pi session in a directory (default)
./pi-overlay-native --mode self --dir ~/code/project

# Launch a pi TUI in Terminal.app and inject keystrokes
./pi-overlay-native --mode self-tui --dir ~/code/project

# TIOCSTI injection into an existing TTY
./pi-overlay-native --mode tty --tty /dev/ttys007

# AppleScript do-script mode, useful when TIOCSTI is unavailable
./pi-overlay-native --mode terminal --tty /dev/ttys007

# Show keys without sending them
./pi-overlay-native --mode dry
```

`tty` mode requires the overlay process to share the target terminal's controlling TTY. The pi extension achieves that by spawning the overlay without detaching.

## Notes

- The app and binary are **pi-overlay-native**. Internal identifiers intentionally
  keep the older `pi-overlay` name — `~/.config/pi-overlay`, the
  `PI_OVERLAY_*` environment variables, the `com.abmateen.pi-overlay` bundle
  ID, and `PiOverlayNotifier.app` — so existing profiles, scripts and macOS
  permissions keep working.
- The original Tk prototype is kept in `legacy/tk_overlay.py` for reference. The supported implementation is the Swift app.
- In `tty` mode, status and final-response text are sent over a pipe (stdin).
- The window frame (size and position) is saved under the `PiOverlayWindow`
  autosave name, so resizing sticks. While the Response panel is open, the
  textbox keeps its normal height and any extra window height goes to the
  panel; when it is collapsed, the textbox takes the full area.
- In `self` mode, status and final-response text come from pi's RPC event stream on stdout and are not stored in `/tmp`.
- The overlay still writes a local debug log to `/tmp/pi-overlay-native.log` and `/tmp/tty_overlay_events.log` in some builds. These files are not sent anywhere.

## License

MIT — see `LICENSE`. Third-party components shipped with the binary (currently
`markdown-it`) are listed in `THIRD-PARTY.md` with their own licence text.
