# claude-code-switch.el

Run [Claude Code](https://claude.com/claude-code) on the Claude subscription
*or* on an Anthropic-compatible endpoint (DeepSeek, z.ai, a proxy), per session,
from [claude-code-ide.el](https://github.com/manzaltu/claude-code-ide.el).

The CLI reads its provider from `ANTHROPIC_*` environment variables, fixed for
the life of the process: there is no in-session switch. So each session needs the
right launcher, and `claude-code-ide` has nowhere to ask which one. This package
adds the asking.

| Command | What changes |
|---|---|
| `claude-code-ide` | Asks which provider to start (the default is the one the directory last used). |
| `claude-code-ide-continue` | No question: it attaches to the newest conversation and keeps *its* provider. |
| `claude-code-ide-resume` | One list of the directory's sessions from **all** providers, then *Continue with X* or *Switch to Y*. |
| `claude-code-switch-list-all-sessions` | The same list for every project **below** the current directory (`C-u`: below `~`), with each session's path; opens a file of the picked project, then resumes the session beside it. Sessions started below `~/.claude/` are hidden (`claude-code-switch-ignored-directories`). Completion category `claude-code-switch-session`, for `vertico-multiform` and embark. |

The resume list reads Claude Code's own transcripts, so it includes sessions
started outside Emacs:

```
[cl] 2026-11-08 16:57  Recentf files missing from consult-buffer   de8c4ba4
[ds] 2026-11-08 15:32  Doom window display popup integration       b6b5eb0c
[ds] 2026-10-14 15:50  Malformed Claude Code settings.json         39699dbb
```

The picked session is opened with `claude -r <id>`, so Claude Code's own picker
never appears after yours.

## Setup

1. Give each provider a launcher: a script that sets (or unsets) the
   `ANTHROPIC_*` variables and execs `claude`. For example `~/.local/bin/claude-ds`:

   ```sh
   #!/usr/bin/env bash
   set -a; source "$HOME/.config/claude/deepseek.env"; set +a
   exec claude "$@"
   ```

   and `~/.local/bin/claude-cl`, which drops the overrides so the CLI falls back to
   its own login:

   ```sh
   #!/usr/bin/env bash
   unset ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY ANTHROPIC_MODEL
   exec claude "$@"
   ```

2. Enable the mode:

   ```elisp
   (use-package claude-code-switch
     :after claude-code-ide
     :config (claude-code-switch-mode 1))
   ```

3. Tell it about your providers if they are not the defaults above:

   ```elisp
   (setq claude-code-switch-providers
         '(("claude"   :command "claude-cl" :model-prefix "claude" :tag "cl")
           ("deepseek" :command "claude-ds" :model-prefix "deepseek" :tag "ds")))
   ```

   `:model-prefix` is how a past transcript is attributed to a provider: the last
   `"model"` it names is matched against the prefixes.

Requires Emacs 29.1 and claude-code-ide.el 0.3.0.

## Things to know

- **Resuming under the other provider** replays a transcript that names the other
  provider's models. It is offered, but whether the CLI accepts it has not been
  verified for any provider pair.
- **Copied projects.** Claude Code finds a session only from the directory whose
  slug names the transcript's folder. A transcript whose recorded directory has
  another slug is a copy; the all-projects list drops it when the original exists,
  and otherwise marks it `(moved)` and asks where to resume it from.
- The resume advice and `claude-code-switch-list-all-sessions` call `claude-code-ide--start-session`, a private function of
  claude-code-ide.el. An upstream rename breaks it loudly, not silently.
- Only the end of each transcript (`claude-code-switch-tail-bytes`, 256 KiB) is searched for its model and title,
  so listing stays fast with multi-megabyte sessions.
- Not to be confused with `ccm`/[claude-code-switch](https://github.com/foreveryh/claude-code-switch),
  a shell tool that rewrites your environment. This package is Emacs-only and
  switches per session, not per shell.

## Tests

```sh
emacs -Q --batch -L . -L /path/to/claude-code-ide.el -l claude-code-switch-test.el \
      -f ert-run-tests-batch-and-exit
```

## License

GPL-3.0-or-later.
