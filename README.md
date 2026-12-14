# setup-bt

Installs a pinned, checksum-verified [`bt`](https://github.com/braintrustdata/bt) and adds it to `PATH` in GitHub Actions. It can also set up coding-agent tracing.

To run evals and comment on the PR, use [eval-action](https://github.com/braintrustdata/eval-action), which is designed to work directly with `setup-bt`.

```yaml
- uses: braintrustdata/setup-bt@v1
- run: bt eval evals/
  env:
    BRAINTRUST_API_KEY: ${{ secrets.BRAINTRUST_API_KEY }}
    BRAINTRUST_ORG_NAME: my-org
```

The action needs no API key. It doesn't log in and doesn't contact Braintrust.

## Inputs

| Input | Description |
|---|---|
| `version` | `bt` version, for example `0.36.0`. Defaults to the version pinned by this release of setup-bt. |
| `version-file` | File to read the version from: `.tool-versions` (`bt 0.36.0`) or a file containing only the version. |
| `checksum` | SHA-256 of the archive. Required only for versions missing from the built-in [checksum table](checksums.json). |
| `trace` | `claude` on Linux, macOS, or Windows. `codex` on Linux or macOS. |
| `project` | Braintrust project for traces. |
| `root-name` | Root span name. `bt` 0.36.0 and earlier ignore it. |
| `tags` | Root span tags, separated by commas or newlines. |
| `metadata` | JSON object merged into root span metadata. |
| `parent` | A Braintrust SDK `span.export()` value. Agent traces nest under that span. |

## Outputs

| Output | Description |
|---|---|
| `bt-path` | Absolute path to `bt`. |
| `version` | Installed `bt` version. |
| `claude-executable` | With `trace: claude`, a wrapper for `claude-code-action`. |
| `codex-shim` | With `trace: codex`, the `codex` shim placed at the front of `PATH`. |

## Use with eval-action

Pass the `bt-path` output from `setup-bt` to `eval-action`'s `bt_path` input. `eval-action` uses that checksum-verified executable to run evals and post a score report on the pull request. [Eval Action v3.1.0](https://github.com/braintrustdata/eval-action/releases/tag/v3.1.0)

This example assumes a Node project with a package lockfile, `braintrust` and `tsx` installed by `npm ci`, and eval files in `evals/`. Set `BRAINTRUST_API_KEY` as a repository secret with permission to create experiments in the eval projects. The job skips fork and Dependabot pull requests, which lack access to the secret.

```yaml
name: Braintrust evals
on: pull_request

permissions:
  contents: read
  pull-requests: write

jobs:
  eval:
    if: >-
      github.event.pull_request.head.repo.full_name == github.repository &&
      github.event.pull_request.user.login != 'dependabot[bot]'
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
        with:
          fetch-depth: 0
          persist-credentials: false
      - uses: actions/setup-node@v7
        with:
          node-version: 24
      - run: npm ci
      - uses: braintrustdata/setup-bt@v1
        id: bt
      - name: Run evals and report scores
        uses: braintrustdata/eval-action@9ee9a57607c164a5158af0aad1659388d0eeaf23 # v3.1.0
        with:
          bt_path: ${{ steps.bt.outputs.bt-path }}
          api_key: ${{ secrets.BRAINTRUST_API_KEY }}
          runtime: node
          paths: evals/
```

## Tracing

The wrappers run the agent under `bt trace run`. `bt trace run` sends every span before it exits and returns the agent's exit code, so you don't need a flush or cleanup step.

Set `BRAINTRUST_API_KEY` and `BRAINTRUST_ORG_NAME` on the agent step. Without the org name, `bt` fails with "organization choice required". For self-hosted deployments, also set `BRAINTRUST_API_URL`.

### Claude Code

Configure the Claude GitHub App and grant the workflow `id-token: write` for the authentication shown here. [Claude Code Action setup](https://github.com/anthropics/claude-code-action/blob/main/docs/setup.md)

Install Claude Code before supplying a wrapper through `path_to_claude_code_executable`. On Windows, use `npm install -g @anthropic-ai/claude-code` for the install step below.

```yaml
- name: Install Claude Code
  shell: bash
  run: |
    curl -fsSL https://claude.ai/install.sh | bash
    echo "$HOME/.local/bin" >>"$GITHUB_PATH"
- uses: braintrustdata/setup-bt@v1
  id: bt
  with:
    trace: claude
    project: docs-gap-analysis
    tags: ci
- uses: anthropics/claude-code-action@d305b0f28abc435c6c13fb5a49abec683fbfc74f # v1.0.296
  env:
    BRAINTRUST_API_KEY: ${{ secrets.BRAINTRUST_API_KEY }}
    BRAINTRUST_ORG_NAME: my-org
  with:
    anthropic_api_key: ${{ secrets.ANTHROPIC_API_KEY }}
    path_to_claude_code_executable: ${{ steps.bt.outputs.claude-executable }}
```

### Codex

With `trace: codex`, `setup-bt` puts a `codex` shim at the front of `PATH`, so any later step that runs `codex` is traced. Run `setup-bt` **after** any step that adds Codex's directory to `PATH`, such as `actions/setup-node`. Directories added later take precedence, so the shim would be skipped.

```yaml
- uses: actions/setup-node@v7
  with: { node-version: 24 }
- run: npm install -g @openai/codex
- uses: braintrustdata/setup-bt@v1
  with: { trace: codex, project: my-project }
- run: codex exec "..."
  env:
    BRAINTRUST_API_KEY: ${{ secrets.BRAINTRUST_API_KEY }}
    BRAINTRUST_ORG_NAME: my-org
    OPENAI_API_KEY: ${{ secrets.OPENAI_API_KEY }}
```

You can also skip `trace` and run `bt trace run codex -- exec "..."` yourself.

`openai/codex-action` is not supported. It runs its own `actions/setup-node`, which puts Node's directory back in front of the shim, so Codex runs untraced. It has no input for the Codex executable path.

### Other agents

Call `bt` directly: `bt trace run <agent> -- <args>`. This works for `cursor`, `opencode`, `pi`, `muse`, `antigravity`, `grok`, and for `claude` or `codex` outside their actions.

### Per-step settings

The wrappers read their settings from data files written by the action. These env vars on a step override the action's inputs:

| Env var | Overrides |
|---|---|
| `BRAINTRUST_DEFAULT_PROJECT` | `project` |
| `BRAINTRUST_TAGS` | `tags` |
| `BRAINTRUST_ADDITIONAL_METADATA` | `metadata` |
| `BRAINTRUST_ROOT_SPAN_NAME` | `root-name` |
| `SETUP_BT_PARENT` | `parent` |
| `CLAUDE_BIN` / `CODEX_BIN` | Which agent executable to run. By default, the first match on `PATH` that isn't a setup-bt wrapper. |

## Platforms

Installation works on Linux x64 (glibc and musl), Linux arm64, macOS x64 and arm64, and Windows x64 and arm64.

On Windows, the Claude Code wrapper uses a native launcher backed by Git Bash. GitHub-hosted Windows runners include Git Bash and Windows PowerShell. For self-hosted runners, make `bash`, `cygpath`, and `powershell.exe` available to the action. Codex tracing requires Linux or macOS because the hooks from `bt trace run codex` currently fail on Windows.
