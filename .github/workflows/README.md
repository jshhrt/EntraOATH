# GitHub Actions Workflow for OATHTokens Module

`publish.yml` lints and tests the module, and publishes it to the PowerShell Gallery when the version has been bumped.

## How it works

The workflow runs on pushes to `main` and on pull requests to `main` that change `OATHTokens/`, `Tests/Unit/`, `psgallery.json`, or the workflow and its scripts. It can also be run by hand (`workflow_dispatch`).

It has three jobs:

1. **Lint and test**: PSScriptAnalyzer (errors fail the build), module import, `Test-ModuleManifest`, and the Pester unit tests in `Tests/Unit`.
2. **Check whether the version was bumped**: runs `.github/scripts/Test-PublishNeeded.ps1`, which compares `ModuleVersion` in `OATHTokens/OATHTokens.psd1` with the latest version on the PowerShell Gallery.
3. **Publish**: never runs for pull requests, only after the tests pass, and only when the version check says to publish. Stable versions publish only from `main`. Prerelease versions publish from `main`, or from any branch when you run the workflow by hand.

The version is `ModuleVersion` plus the optional `Prerelease` label from the manifest's `PSData` (for example `0.7.0-beta1`). It's compared with the latest version on the Gallery, prereleases included, the way the Gallery orders them: `0.6.2` < `0.7.0-beta1` < `0.7.0-beta2` < `0.7.0`.

The version check decides:

| Situation | Result |
|---|---|
| Manifest version is newer than the Gallery (or the module isn't published yet), and `publishThisVersion` is `true` | Publish |
| Manifest version equals the Gallery version | Publish job is skipped; the run succeeds |
| `publishThisVersion` is `false` | Publish job is skipped; the run succeeds |
| `psgallery.json` `version` doesn't match the manifest | Run fails: update both |
| `psgallery.json` `prerelease` doesn't match the manifest's `Prerelease` | Run fails: update both |
| The prerelease label has anything other than letters and digits | Run fails |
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

## Publishing a prerelease

A prerelease (preview, beta) is published to the Gallery, but `Install-Module OATHTokens` and `Update-Module OATHTokens` ignore it. Users get it only with `-AllowPrerelease`.

1. Set the label in both places:
   - `OATHTokens/OATHTokens.psd1`: `Prerelease = 'beta1'` under `PrivateData.PSData`
   - `psgallery.json`: `"prerelease": "beta1"`

   Use letters and digits only (`beta1`, `preview2`, `rc1`), with no hyphen, dot or plus sign. Labels for the same version sort as text, so `beta10` sorts before `beta2`: stay under 10, or zero-pad (`beta01`).
2. Publish it, in either of these ways:
   - Merge or push to `main`.
   - Push the branch, then run the workflow by hand on that branch: GitHub > Actions > *Build, Test and Publish PowerShell Module* > *Run workflow*, and pick the branch. Or run `gh workflow run publish.yml --ref <branch>`.
3. For the next preview, bump the label (`beta2`). For the final release, remove the label from both files and publish from `main`. `0.7.0` counts as newer than `0.7.0-beta1`.

A prerelease and the final release of the same version install into the same folder (`OATHTokens/0.7.0`), so installing the final release overwrites the preview.

## Required secret

- `PSGALLERY_API_KEY`: a PowerShell Gallery API key with permission to push OATHTokens.

To add it: on the PowerShell Gallery, create an API key under your account settings. In the GitHub repository, go to Settings > Secrets and variables > Actions > New repository secret, name it `PSGALLERY_API_KEY`, and paste the key.

## Troubleshooting

- **"psgallery.json version (...) doesn't match ... ModuleVersion"**: bump both files to the same version.
- **"psgallery.json prerelease (...) doesn't match ... PSData Prerelease"**: set the same label in both files, or remove it from both.
- **"Manifest version ... is lower than the published version"**: the manifest version went backwards; set it above the Gallery version.
- **"Couldn't query PSGallery"**: the Gallery was unreachable; re-run the workflow.
- **"PowerShell Gallery API key not found in secrets"**: add the `PSGALLERY_API_KEY` secret.
