# setup-bt

Installs a pinned, checksum-verified [`bt`](https://github.com/braintrustdata/bt) and puts it on `PATH`. It can also set up coding-agent tracing. After it runs, any Braintrust CI task is a `run: bt ...` step.

`setup-bt` is to `bt` what `actions/setup-node` is to Node. To run evals and comment on the PR, use [eval-action](https://github.com/braintrustdata/eval-action).

```yaml
- uses: braintrustdata/setup-bt@<sha> # v1
- run: bt eval evals/
  env:
    BRAINTRUST_API_KEY: ${{ secrets.BRAINTRUST_API_KEY }}
    BRAINTRUST_ORG_NAME: my-org
```

The action needs no API key. It doesn't log in and doesn't contact Braintrust.

## Use with eval-action

Use `setup-bt` to list the evaluators before running them. `eval-action` v3 installs its own `bt` to run the evals and post a score report on the pull request. [Eval Action v3.0.0](https://github.com/braintrustdata/eval-action/releases/tag/v3.0.0)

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
      - uses: braintrustdata/setup-bt@<sha> # v1
      - name: Check eval discovery
        run: bt eval --list --no-send-logs --no-input evals/
      - name: Run evals and report scores
        uses: braintrustdata/eval-action@e380ca2c4ac3a2226bd08789847d222ce53d7807 # v3.0.0
        with:
          api_key: ${{ secrets.BRAINTRUST_API_KEY }}
          runtime: node
          paths: evals/
```

## Inputs

| Input | Description |
|---|---|
| `version` | `bt` version, for example `0.36.0`. Defaults to the version pinned by this release of setup-bt. |
| `version-file` | File to read the version from: `.tool-versions` (`bt 0.36.0`) or a file containing only the version. |
| `checksum` | SHA-256 of the archive. Required only for versions missing from the built-in [checksum table](checksums.json). |
| `trace` | `claude` or `codex`. Sets up tracing for that agent. |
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

## Tracing

The wrappers run the agent under `bt trace run`. `bt trace run` sends every span before it exits and returns the agent's exit code, so you don't need a flush or cleanup step.

Set `BRAINTRUST_API_KEY` and `BRAINTRUST_ORG_NAME` on the agent step. Without the org name, `bt` fails with "organization choice required". For self-hosted deployments, also set `BRAINTRUST_API_URL`.

### Claude Code

When `path_to_claude_code_executable` is set, `claude-code-action` doesn't install Claude Code. Install it before the agent step:

```yaml
- name: Install Claude Code
  run: |
    curl -fsSL https://claude.ai/install.sh | bash
    echo "$HOME/.local/bin" >>"$GITHUB_PATH"
- uses: braintrustdata/setup-bt@<sha> # v1
  id: bt
  with:
    trace: claude
    project: docs-gap-analysis
    tags: ci
- uses: anthropics/claude-code-action@<sha> # v1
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
- uses: actions/setup-node@<sha>
  with: { node-version: 24 }
- run: npm install -g @openai/codex
- uses: braintrustdata/setup-bt@<sha> # v1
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

Call `bt` directly: `bt trace run <agent> -- <args>`. This works for `cursor`, `opencode`, `pi`, `muse`, and for `claude` or `codex` outside their actions.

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

## Security

- **Pinning.** Pin `setup-bt` by commit SHA. Each release pins one `bt` version and its checksums, and every download is checked against that table. Checksums published with a `bt` release only detect corruption, so the action doesn't rely on them.
- **No injection.** Input values are passed as env vars and stored as data files. They never become script text, so an attacker-controlled value such as a PR title can't run shell code.
- **Key scope.** Set `BRAINTRUST_API_KEY` only on the step that needs it. The agent's tools can read it, so use a key limited to the project and restrict Bash.
- **Untrusted PRs.** The action doesn't make it safe to run untrusted PR code with secrets. The usual `pull_request_target` rules still apply.

## Platforms

Installation works on Linux x64 (glibc and musl), Linux arm64, macOS x64 and arm64, and Windows x64 and arm64. Tracing wrappers support Linux and macOS only.

## Development

- `test/run-tests.sh` covers installs and input validation. It downloads the real `bt` releases.
- `test/e2e.sh` runs the real `bt` with real Claude Code and Codex, then reads the traces back from Braintrust. It needs agent credentials, Braintrust auth, `BRAINTRUST_ORG_NAME` and `SETUP_BT_TEST_PROJECT`.
- The `eval-action` CI job lists a fixture with the installed `bt`, runs it in local mode with `eval-action`, and checks the score report on pull requests.
- `scripts/update-checksums.sh <version>` adds a `bt` release to the table. It downloads every archive and checks each hash against the archive's `.sha256` file and GitHub's asset digest. The `Update bt` workflow runs it hourly and opens a PR.

CI needs one secret, `BRAINTRUST_API_KEY`, for a service account in the Braintrust CI org. Test traces go to [setup-bt-ci](https://www.braintrust.dev/app/Braintrust%20CI/p/setup-bt-ci). Claude Code and Codex reach their models through the [Braintrust gateway](https://docs.braintrust.dev/deploy/gateway.md), so that org needs Anthropic and OpenAI providers configured. Add an `UPDATE_BT_TOKEN` secret so update PRs trigger CI.

Releases are tagged `v1.x.y`, with a moving `v1` tag.
