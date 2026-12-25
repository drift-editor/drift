# Drift Editor ![CI](https://github.com/drift-editor/drift/workflows/CI/badge.svg)

> **⚠️ Under active development.** Expect breaking changes and incomplete features.
>
> This project synthesizes ideas and code from **three previous editor explorations**, developed through collaborative vibe coding.

A lightweight IDE/text editor written in Nim, built on [uirelays](https://github.com/nim-lang/uirelays).

## Screenshots

**Current Editor**

![Drift Editor current UI](./Screenshot.png)

**Markdown Preview**

![Markdown live preview](./screenshots/markdown-preview.png)

**Side-by-Side Diff**

![Side-by-side diff view](./screenshots/diff-view.png)

**Phone Remote Access**

![Phone remote access](./screenshots/phone-remote.png)

## Features

- **Fast & Lightweight**: Minimal dependencies, quick startup
- **Syntax Highlighting**: Nim, C, C++, JavaScript, Python, Rust, Java, C#, XML/Plist, HTML, Markdown, Bash, JSON
- **File Explorer**: Sidebar directory tree with git status indicators
- **Split Editors**: Horizontal and vertical panes with independent tabs and synchronized file views
- **Git Integration**: Status panel, changed file list, diff viewer
- **Side-by-Side Diff**: Open changed files as tabs with "Previous / Current" panes
- **LSP Support**: Hover, go-to-definition, diagnostics (nimlangserver / nimsuggest)
- **Debugging**: DAP client with breakpoints, call stack, variables panel
- **AI Assistant**: Integrated chat panel via ACP (Agent Communication Protocol)
- **Terminal**: Built-in terminal panel at the bottom
- **Command Palette**: Quick access to commands and keyboard shortcuts
- **Theme System**: Dark themes with customizable color tokens
- **Markdown Preview**: Live GFM preview in current pane or to the side, with tables, task lists, code blocks, images and links
- **Sticky Scroll**: Floating parent-scope headers while scrolling
- **Notifications**: In-app toast notifications
- **Phone Remote Access**: QR-paired mobile web companion over chronos WebSocket with Markdown code/table rendering, thinking/tool/plan cards, tool permission approval, agent/model switching, and local project switching

## Architecture

```
src/
├── drift.nim              # Entry point
├── app/
│   ├── app.nim            # Main App object, event loop, render loop
│   ├── app_layout.nim     # Window layout computation
│   ├── app_commands.nim   # Command registry (Ctrl+Shift+P, Ctrl+W, etc.)
│   ├── event_router.nim   # Input event routing
│   └── ...
├── core/
│   ├── document.nim       # Text document model
│   ├── history.nim        # Undo/redo
│   ├── selection.nim      # Selection & multi-cursor
│   ├── config.nim         # TOML configuration
│   └── types.nim          # Domain types
├── editor/
│   ├── state.nim          # EditorState (cursor, scroll, viewport)
│   ├── color_highlight.nim # Syntax highlighting
│   ├── diff_engine.nim    # Myers diff + prefix/suffix fallback
│   ├── git_diff.nim       # Git diff markers
│   └── sticky_scroll.nim  # Sticky scope headers
├── services/
│   ├── lsp_thread.nim     # LSP worker thread (JSON-RPC over TCP)
│   ├── ai_thread.nim      # AI assistant thread (ACP over stdio)
│   ├── dap_thread.nim     # Debug adapter thread (DAP over TCP)
│   └── git.nim            # Git command wrapper
├── ui/
│   ├── diff_view.nim      # Side-by-side diff viewer
│   ├── tabs.nim           # Tab bar
│   ├── file_explorer.nim  # Sidebar file tree
│   ├── git_panel.nim      # Git status panel
│   ├── search_panel.nim   # Find/replace & workspace search
│   ├── ai_panel.nim       # AI chat panel
│   ├── debug_panel.nim    # Debug variables/scopes
│   ├── debug_sidebar.nim  # Debug controls + call stack
│   ├── command_palette.nim # Command picker
│   ├── theme.nim          # Theme system
│   └── ...
├── widgets/
│   └── widgets.nim        # Reusable UI primitives
└── utils/
    ├── file_watcher.nim   # Directory change monitoring
    └── text.nim           # Text utilities
```

See [notes/ARCHITECTURE.md](notes/ARCHITECTURE.md) for the full architecture overview.

## Tech Stack

- **Language**: Nim 2.2
- **GUI**: uirelays
- **Concurrency**: std/atomics + custom SPSC lock-free channels
- **Async I/O**: chronos (LSP/DAP network I/O)
- **Image Loading**: pixie

## Building

### Prerequisites
- Nim 2.2+
- [uirelays](https://github.com/nim-lang/uirelays)

### Build
```bash
# Debug build
nim c -o:drift src/drift.nim

# Release build
nim c -d:release -o:drift src/drift.nim
```

### Usage
```bash
# Open editor
./drift

# Open specific file
./drift myfile.nim

# Open directory
./drift /path/to/project

# Custom window size
./drift -w 1600 -h 900

# Open a workspace root and file, with the AI chat and bottom panel visible
./drift --folder . --ai --bottom-panel problems --line 80 src/app/app.nim

# Available startup panels:
#   --ai / --ai-panel               show AI chat
#   --sidebar explorer|search|git|debug|none
#   --bottom-panel problems|terminal|debug|none
#   --folder DIR (or --root DIR)    workspace root for the file tree
#   --line N / --col N              initial editor position
#   --theme NAME                    override theme for this run

# Automated capture on macOS: render, save a window screenshot, then exit
./drift --folder . --ai --bottom-panel problems --line 80 \
  --screenshot Screenshot.png --screenshot-delay 2000 src/app/app.nim
```

## Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| `Ctrl+O` | Open file |
| `Ctrl+Shift+O` | Open folder |
| `Ctrl+S` | Save |
| `Ctrl+W` | Close tab |
| `Ctrl+T` | New file |
| `Ctrl+Shift+P` | Command palette |
| `Ctrl+F` | Find |
| `Ctrl+H` | Replace |
| `Ctrl+Shift+F` | Find in workspace |
| `Ctrl+B` | Toggle sidebar |
| `Ctrl+G` | Go to line |
| `Ctrl+F2` | Split editor right |
| `Ctrl+Shift+F2` | Split editor down |
| `Ctrl+Alt+Left / Right` | Focus previous / next editor pane |
| `Ctrl+Alt+M` | Move active tab to next pane |
| `Ctrl+Alt+W` | Close active editor pane |
| `Ctrl+\`` | Toggle terminal |
| `F5` | Start debugging |
| `F9` | Toggle breakpoint |
| `Esc` | Close panel / overlay |

## AI Assistant

Drift includes an AI chat panel with two kinds of providers:

- **ACP agents** — external CLI tools that speak the Agent Communication Protocol over stdio. Supported agents include Kimi, Claude Code, OpenCode, Gemini, Codex, Cursor, plus a custom command option.
- **Built-in agent** — Drift's own OpenAI-compatible HTTP client. It talks directly to providers such as OpenAI, DeepSeek, Moonshot, Groq, and OpenRouter.

### Model selection

When the built-in agent is active, the toolbar above the AI input shows the current preset:

- **Auto** — route each prompt to the lightweight or heavyweight model based on prompt complexity.
- **Light** — always use the lightweight model.
- **Heavy** — always use the heavyweight model.

Click the preset button to open the model picker. The first item is `Auto`; models assigned to Light/Heavy display a badge. Selecting a model offers **Set as Light Model**, **Set as Heavy Model**, or **Set API Key**.

### Configuration

API keys and the base URL are stored in `~/.config/drift/config.json`:

```json
{
  "aiAgent": "builtin",
  "aiApiKey": "your-api-key",
  "aiBaseUrl": "https://api.example.com/v1",
  "aiBuiltinModelProvider": "deepseek",
  "aiBuiltinModel": "deepseek-v4-flash",
  "aiLightweightModelProvider": "deepseek",
  "aiLightweightModel": "deepseek-v4-flash",
  "aiHeavyweightModelProvider": "deepseek",
  "aiHeavyweightModel": "deepseek-v4-pro"
}
```

The base URL is only filled automatically when it is empty; changing the provider does not overwrite a custom URL.

## License

Dual-licensed under **AGPL-3.0** and **Commercial License**.

- Open source / personal / educational use: AGPL-3.0
- Commercial / proprietary / closed-source use: Commercial license required

See [LICENSE](LICENSE) and [LICENSE-AGPL](LICENSE-AGPL) for details.
