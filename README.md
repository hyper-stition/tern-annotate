# Annotate for Tern

Comment on a snapshot of any Tern block (an agent's reply, a file, a web page, a terminal), then send the edit comments to an agent on demand or in batches. Questions go to Carly and her answer is saved in the comment's thread. To-dos become cards on a Markdown board.

**0.2.0 targets Tern 0.9.58.** This remains a Luau window plugin, not a sidecar. Built-in feature request: <https://github.com/stencil-hq/tern-sdk/issues/51>.

## Why

Agents produce a lot of text, and sometimes I just want to edit a few things: a paragraph that is wrong, a claim which needs a source, or a sentence that's outside my preferences. The usual loop is to retype a new prompt that quotes the passage. Annotate lets me read, leave anchored comments (edit / question / note / to-do) as I go, and send them as one batch, without losing my place or producing yet another document in the folder.

## Install

```sh
tern plugin install github.com/hyper-stition/tern-annotate
```

For a local checkout, use `tern plugin link .` instead. Run `tern plugin reload annotate` to reload just this plugin. Commands are available when the plugin loads; no startup timer or window interaction is required.

## Use

| Command | Chord | Does |
| --- | --- | --- |
| Annotate this block… | `ctrl+alt+a` | Opens (or refreshes) the review of the focused block, docked beside it |
| Annotate copied text… | `ctrl+alt+y` | Uses the focused block’s selection when available, otherwise prompts for pasted text |
| Open annotation review… | | Reopens a review (they persist) |
| Send pending annotation comments | | Sends the open edit comments to an agent |
| Copy annotations as Markdown… | | Exports a review |
| Delete an annotation review… | | Removes a review and its files |
| Add to-do… | `ctrl+alt+n` | Adds a card to the to-do board |
| Open general to-do (floating) | `ctrl+alt+b` | Floats the board |

In a review panel, click a paragraph to comment on it, or right-click it for *Request edit / Ask question / Add note / Add todo*. Click a comment to reply, resolve, send it, make it a to-do, or delete it. The panel's buttons cycle the send mode (manual, immediately, batched), refresh the review from its source, page through long sources, and copy Markdown.

Comment text is one line (Tern's prompt is single-line); use replies for more.

The panel labels the capture method. Agent chats prefer the native transcript, then the rendered surface, then terminal scrollback. Local files use the live document, including unsaved edits. Remote files use the pane’s bounded buffer, never a matching path on the window machine. Pages prefer DOM text. If unavailable, Annotate may **fetch the URL again** or read a local `file:///` page on the local host; static HTML does not run scripts. Use copied text for hidden or script-only pages. Empty captures leave existing reviews intact.

Snapshots take up to 60,000 UTF-8 bytes of source text; copied passages take 20,000. The panel previews long passages and recent replies. Copy MD includes complete comment threads. Refresh uses quotes, roles and surrounding text to distinguish repeats. Ambiguous or missing passages are detached, excluded from Send, and listed after the attached paragraphs. A changed quote is not evidence that an agent made an edit.

## Sending and recovery

- Manual sends use an idle agent in the source session. Automatic sends require a known target. Batch mode checks once a minute for three pending edits or two minutes of inactivity. A prompt contains at most 32 whole edits and 96,000 bytes; remaining edits stay open.
- `open` edits are drafts. `queued` records the intent to send before calling Tern. `sent` means Tern accepted the request. `applied` means the target reported a completed turn, **not** that the changes were independently verified. Review the result. Failed sends require a manual retry. If a reload interrupted submission, check the agent before retrying an `uncertain` edit. Tern does not provide a transaction spanning the agent and review store.
- To-dos use the local `~/general-todo.md` board. Set `general_board` in the plugin’s `kv.json` to override it. Remote sessions can save to-do comments; open the review locally to file them. Leave the `annotation-…` card tag in place for retry detection. If the board read is truncated and the tag is not visible, filing stops rather than risk a duplicate.
- The old `ctrl+alt+g` and `ctrl+alt+t` bindings conflict with Tern presets. Use the new chords or the command palette.

## Data

Reviews are stored **on the window machine**, including snapshots from remote hosts. `<state>/plugin-data/annotate/kv.json` indexes the current metadata and snapshot slots in `artifacts/`. A submitted comment is saved immediately; navigation does not rewrite the snapshot. An unsubmitted prompt is not saved. Reviews stay until explicitly deleted. Avoid editing the same review simultaneously in multiple windows: Tern KV has no compare-and-swap.

Back up the data folder before upgrading. Older reviews remain accessible in *Open annotation review…*. Refresh a legacy review from its original local session to associate it with the host and session before sending. Old plugin versions do not understand the new slot index.

## Development

With Node 18+, Tern 0.9.58, Luau CLI 0.750 and luau-lsp 1.71.0 on `PATH`:

```sh
node tests/check.mjs
node tests/check.mjs --bench
```

The first command checks the SHA-256 pin of `tern plugin types`, runs the Luau regressions and analyzes the plugin against the generated API. The runner documents the definition-file workarounds for this SDK. The benchmark compares against Git revision `26e50be` by default (pass another revision after `--bench`). It measures Luau work, not disk, rendering, network or model latency.

## License

MIT.
