## Development

- `test/run-tests.sh` covers installs and input validation. It downloads the real `bt` releases.
- `test/e2e.sh` runs the real `bt` with real Claude Code and Codex, then reads the traces back from Braintrust. It needs agent credentials, Braintrust auth, `BRAINTRUST_ORG_NAME` and `SETUP_BT_TEST_PROJECT`.
- The `eval-action` CI job passes the installed `bt` to `eval-action`, runs a fixture in local mode, and checks the score report on pull requests.
- `scripts/update-checksums.sh <version>` adds a `bt` release to the table. It downloads every archive and checks each hash against the archive's `.sha256` file and GitHub's asset digest. The `Update bt` workflow runs it hourly and opens a PR.

CI needs one secret, `BRAINTRUST_API_KEY`, for a service account in the Braintrust CI org. Test traces go to [setup-bt-ci](https://www.braintrust.dev/app/Braintrust%20CI/p/setup-bt-ci). Claude Code and Codex reach their models through the [Braintrust gateway](https://docs.braintrust.dev/deploy/gateway.md), so that org needs Anthropic and OpenAI providers configured. Add an `UPDATE_BT_TOKEN` secret so update PRs trigger CI.

Releases are tagged `v1.x.y`, with a moving `v1` tag.

