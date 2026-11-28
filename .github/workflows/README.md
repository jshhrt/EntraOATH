# GitHub Actions Workflow for OATHTokens Module

`publish.yml` lints and tests the module, and publishes it to the PowerShell Gallery when the version has been bumped.

## How it works

The workflow runs on pushes to `main` and on pull requests to `main` that change `OATHTokens/`, `Tests/Unit/`, `psgallery.json`, or the workflow and its scripts. It can also be run by hand (`workflow_dispatch`).

It has three jobs:

1. **Lint and test**: PSScriptAnalyzer (errors fail the build), module import, `Test-ModuleManifest`, and the Pester unit tests in `Tests/Unit`.
2. **Check whether the version was bumped**: runs `.github/scripts/Test-PublishNeeded.ps1`, which compares `ModuleVersion` in `OATHTokens/OATHTokens.psd1` with the latest version on the PowerShell Gallery.
3. **Publish**: runs only on `main` (never for pull requests), only after the tests pass, and only when the version check says to publish.

The version check decides:

| Situation | Result |
|---|---|
| Manifest version is newer than the Gallery (or the module isn't published yet), and `publishThisVersion` is `true` | Publish |
| Manifest version equals the Gallery version | Publish job is skipped; the run succeeds |
| `publishThisVersion` is `false` | Publish job is skipped; the run succeeds |
| `psgallery.json` `version` doesn't match the manifest | Run fails: update both |
| Manifest version is lower than the Gallery version | Run fails |
| The Gallery can't be queried | Run fails, rather than guessing |

So pushing changes without bumping the version is fine: the tests run and nothing is published.

You can run the check locally from the repository root:

```powershell
./.github/scripts/Test-PublishNeeded.ps1
```

## Publishing a new version

1. Set the new version in both `OATHTokens/OATHTokens.psd1` (`ModuleVersion`, and `ReleaseNotes`) and `psgallery.json` (`version`, `releaseNotes`). Keep `publishThisVersion` set to `true`. Update the version in the `OATHTokens.psm1` header and add a `CHANGELOG.md` entry.
2. Merge or push to `main`.
3. The workflow tests the module and publishes the new version.

To hold back a release while still bumping the version, set `publishThisVersion` to `false`.

## Required secret

- `PSGALLERY_API_KEY`: a PowerShell Gallery API key with permission to push OATHTokens.

To add it: on the PowerShell Gallery, create an API key under your account settings. In the GitHub repository, go to Settings > Secrets and variables > Actions > New repository secret, name it `PSGALLERY_API_KEY`, and paste the key.

## Troubleshooting

- **"psgallery.json version (...) doesn't match ... ModuleVersion"**: bump both files to the same version.
- **"Manifest version ... is lower than the published version"**: the manifest version went backwards; set it above the Gallery version.
- **"Couldn't query PSGallery"**: the Gallery was unreachable; re-run the workflow.
- **"PowerShell Gallery API key not found in secrets"**: add the `PSGALLERY_API_KEY` secret.
