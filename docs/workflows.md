# Workflows

A workflow is a folder with a `workflow.json` and the scripts it runs. Latch loads every folder in `~/Library/Application Support/Latch/Workflows` and reloads when one changes.

```
dispatch/
  workflow.json
  icon.png          optional, shown on its rows
  search.py
  create.py
```

## workflow.json

```json
{
  "id": "dispatch",
  "name": "Dispatch",
  "description": "Find and create tickets.",
  "secrets": [{"key": "DISPATCH_TOKEN", "label": "API token"}],
  "variables": {"DISPATCH_URL": ""},
  "nodes": [
    {"id": "search", "type": "scriptFilter", "keyword": "dispatch", "title": "Search Dispatch", "script": "search.py"},
    {"id": "open", "type": "openURL", "url": "{var:url}"},
    {"id": "copy", "type": "copy"}
  ],
  "connections": [
    {"from": "search", "to": "open"},
    {"from": "search", "to": "copy", "modifier": "cmd"}
  ]
}
```

- `id`: letters, digits, `.`, `-` and `_`. It names the workflow's settings, secrets and data folder.
- `secrets`: values Latch asks for in Settings and keeps in your Keychain. Scripts get them as environment variables. They are never written into the folder, so exporting a workflow can't leak them.
- `variables`: settings with defaults, which you can change in Settings. Scripts get them as environment variables, and templates as `{var:name}`.

## Nodes

| Type | Does | Fields |
|---|---|---|
| `keyword` | A row for its keyword. Return runs what it connects to. | `keyword`, `title`, `subtitle`, `argument`: `none` (default), `optional` or `required` |
| `scriptFilter` | Typing its keyword and a space runs `script` on each pause in typing, and shows the rows it prints. | `keyword`, `title`, `subtitle`, `script`, `placeholder` |
| `form` | Fields in the panel. ⌘↩ submits; each value becomes a variable named after the field. | `title`, `fields` |
| `script` | Runs `script`. What it prints is passed on. | `script` |
| `openURL` | Opens a URL. | `url` |
| `copy` | Copies text. | `text` (default `{query}`) |
| `paste` | Pastes into the app you were using. Needs Accessibility. | `text` |
| `notify` | Shows a message at the top of the screen. | `title`, `text` |
| `largeType` | Shows text in large type. | `text` |

Templates use `{query}` for what the previous node passed on and `{var:name}` for a variable. In a URL, values are percent-encoded unless the placeholder is the whole URL.

Form fields: `{"name", "label", "type": "text" | "multiline" | "picker", "required", "placeholder", "default", "options", "optionsScript"}`. `options` is a list of strings or `{"title", "value"}`. `optionsScript` prints the same as JSON, or one option a line, and is cached for five minutes.

## Connections

`{"from", "to", "modifier"}`. Out of an input, a connection with no `modifier` runs on Return, and `cmd`, `alt`, `ctrl` or `shift` run when that key is held with Return. Out of any other node, every connection runs, in order. A node runs at most once each time.

## Scripts

Latch picks the interpreter by extension: `.py` python3, `.js` node, `.php` php, `.rb` ruby, `.pl` perl, `.sh` bash, `.zsh` zsh. Anything else runs directly if executable, or with zsh. It uses the `PATH` from your login shell. Scripts must stay inside the workflow's folder, symlinks included.

Each script gets:

- the query as its first argument, and in `LATCH_QUERY`;
- every variable and secret as an environment variable;
- `{"query": ..., "variables": {...}}` on stdin;
- `LATCH_WORKFLOW_DIR`, and `LATCH_WORKFLOW_DATA`, a folder to keep its own data in.

It runs in the workflow's folder and is stopped after 10 seconds. A non-zero exit shows the last line it wrote to stderr.

A **script filter** prints Alfred's Script Filter JSON, so existing Alfred scripts work:

```json
{"variables": {}, "items": [
  {"uid": "PIX-624", "title": "Fix login redirect", "subtitle": "In progress", "arg": "PIX-624",
   "valid": true, "autocomplete": "dispatch PIX-624", "icon": {"path": "icon.png"},
   "variables": {"url": "https://example.test/tasks/PIX-624"},
   "mods": {"cmd": {"arg": "PIX-624", "subtitle": "Copy the key"}}}
]}
```

Holding a modifier shows that modifier's subtitle. Rows with `"valid": false` don't run; Return or Tab types their `autocomplete` instead. Latch learns which rows you pick by `uid`.

A **script** prints plain text to pass on, or `{"arg": "...", "variables": {...}}` to set variables too.
