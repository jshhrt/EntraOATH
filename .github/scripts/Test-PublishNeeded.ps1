<#
.SYNOPSIS
    Decides whether the module version should be published to the PowerShell Gallery.
.DESCRIPTION
    Publishing is needed only when the manifest's ModuleVersion is newer than the latest version on
    the Gallery (or the module isn't there yet) and psgallery.json has publishThisVersion = true.

    Fails when psgallery.json and the manifest disagree on the version, when the manifest version is
    lower than the published one, or when the Gallery can't be queried, so a broken release setup
    never looks like a skipped publish.

    In GitHub Actions it writes publish=true|false and version=<x.y.z> to $GITHUB_OUTPUT.
.EXAMPLE
    ./.github/scripts/Test-PublishNeeded.ps1
#>
[CmdletBinding()]
param(
    [string]$ManifestPath = './OATHTokens/OATHTokens.psd1',
    [string]$ConfigPath = './psgallery.json',
    [string]$Repository = 'PSGallery'
)

$ErrorActionPreference = 'Stop'

$moduleName = [System.IO.Path]::GetFileNameWithoutExtension($ManifestPath)
$localVersion = [version](Import-PowerShellDataFile -Path $ManifestPath).ModuleVersion
$config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
$configVersion = [version]$config.publishSettings.version

if ($configVersion -ne $localVersion) {
    throw "psgallery.json version ($configVersion) doesn't match $moduleName.psd1 ModuleVersion ($localVersion). Update both when bumping the version."
}

$publishedVersion = $null
try {
    $publishedVersion = [version](Find-Module -Name $moduleName -Repository $Repository -ErrorAction Stop).Version
}
catch {
    if ($_.CategoryInfo.Category -eq 'ObjectNotFound' -or "$_" -match 'No match was found') {
        # PowerShellGet reports "No match was found" when the repository can't be reached, too.
        # Make sure the repository answers for a module that is certainly there before treating
        # the module as unpublished.
        try {
            $null = Find-Module -Name 'PowerShellGet' -Repository $Repository -ErrorAction Stop
        }
        catch {
            throw "Couldn't query $Repository (it didn't return PowerShellGet either): $_"
        }
        $publishedVersion = $null
    }
    else {
        throw "Couldn't query $Repository for ${moduleName}: $_"
    }
}

$publishedText = if ($publishedVersion) { "$publishedVersion" } else { 'not published' }
if (-not $config.publishSettings.publishThisVersion) {
    $publish = $false
    $reason = "publishThisVersion is false in psgallery.json"
}
elseif (-not $publishedVersion -or $localVersion -gt $publishedVersion) {
    $publish = $true
    $reason = "version $localVersion is newer than the Gallery ($publishedText)"
}
elseif ($localVersion -eq $publishedVersion) {
    $publish = $false
    $reason = "version $localVersion is already on the Gallery; bump the version to publish"
}
else {
    throw "Manifest version $localVersion is lower than the published version $publishedVersion."
}

Write-Host "$moduleName local=$localVersion gallery=$publishedText publish=$publish ($reason)"
if ($env:GITHUB_OUTPUT) {
    "publish=$($publish.ToString().ToLowerInvariant())" | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
    "version=$localVersion" | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
}
if ($env:GITHUB_STEP_SUMMARY) {
    "**$moduleName $localVersion** - publish: **$publish** ($reason)" | Out-File -FilePath $env:GITHUB_STEP_SUMMARY -Append -Encoding utf8
}

[PSCustomObject]@{
    Module           = $moduleName
    LocalVersion     = $localVersion
    PublishedVersion = $publishedVersion
    Publish          = $publish
    Reason           = $reason
}
