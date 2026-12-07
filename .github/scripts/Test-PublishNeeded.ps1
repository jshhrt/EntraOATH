<#
.SYNOPSIS
    Decides whether the module version should be published to the PowerShell Gallery.
.DESCRIPTION
    Publishing is needed only when the manifest's version is newer than the latest version on the
    Gallery, prereleases included (or the module isn't there yet), and psgallery.json has
    publishThisVersion = true.

    The version is ModuleVersion plus the optional PSData Prerelease label, ordered the way the
    Gallery orders them: 0.6.2 < 0.7.0-beta1 < 0.7.0-beta2 < 0.7.0. Labels for the same
    ModuleVersion compare as text, so use beta1..beta9 or zero-pad (beta01) past nine.

    Fails when psgallery.json and the manifest disagree on the version or prerelease label, when the
    label isn't a valid SemVer 1.0 label, when the manifest version is lower than the published one,
    or when the Gallery can't be queried, so a broken release setup never looks like a skipped
    publish.

    In GitHub Actions it writes publish=true|false, version=<x.y.z[-label]> and
    prerelease=true|false to $GITHUB_OUTPUT.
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

function ConvertTo-ReleaseVersion {
    # Splits '0.7.0-beta1' (or a version and a separate label) into a comparable object.
    param([Parameter(Mandatory)][string]$Version, [string]$Prerelease)
    $base, $label = $Version -split '-', 2
    if ($Prerelease) { $label = $Prerelease }
    [PSCustomObject]@{
        Version    = [version]$base
        Prerelease = if ($label) { $label.TrimStart('-') } else { '' }
    }
}

function Compare-ReleaseVersion {
    # Returns -1, 0 or 1. A stable version is newer than any prerelease of the same version.
    param($Left, $Right)
    $result = $Left.Version.CompareTo($Right.Version)
    if ($result -ne 0) { return [math]::Sign($result) }
    if ($Left.Prerelease -eq $Right.Prerelease) { return 0 }
    if (-not $Left.Prerelease) { return 1 }
    if (-not $Right.Prerelease) { return -1 }
    [math]::Sign([string]::Compare($Left.Prerelease, $Right.Prerelease, [StringComparison]::OrdinalIgnoreCase))
}

function Format-ReleaseVersion {
    param($Release)
    if ($Release.Prerelease) { "$($Release.Version)-$($Release.Prerelease)" } else { "$($Release.Version)" }
}

$moduleName = [System.IO.Path]::GetFileNameWithoutExtension($ManifestPath)
$manifest = Import-PowerShellDataFile -Path $ManifestPath
$manifestPrerelease = "$($manifest.PrivateData.PSData.Prerelease)"
$config = Get-Content -Path $ConfigPath -Raw | ConvertFrom-Json
$configVersion = [version]$config.publishSettings.version
$configPrerelease = "$($config.publishSettings.prerelease)"
$local = ConvertTo-ReleaseVersion -Version $manifest.ModuleVersion -Prerelease $manifestPrerelease
$localText = Format-ReleaseVersion $local

if ($configVersion -ne $local.Version) {
    throw "psgallery.json version ($configVersion) doesn't match $moduleName.psd1 ModuleVersion ($($local.Version)). Update both when bumping the version."
}
if ($configPrerelease -ne $manifestPrerelease) {
    throw "psgallery.json prerelease ('$configPrerelease') doesn't match $moduleName.psd1 PSData Prerelease ('$manifestPrerelease'). Set both to the same label, or remove both for a stable release."
}
if ($manifestPrerelease -and $manifestPrerelease -cnotmatch '^[0-9A-Za-z]+$') {
    throw "Prerelease label '$manifestPrerelease' isn't valid: use only letters and digits (for example beta1), with no leading hyphen, dots or plus signs."
}

$published = $null
try {
    $found = Find-Module -Name $moduleName -Repository $Repository -AllowPrerelease -ErrorAction Stop
    $published = ConvertTo-ReleaseVersion -Version "$($found.Version)"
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
        $published = $null
    }
    else {
        throw "Couldn't query $Repository for ${moduleName}: $_"
    }
}

$publishedText = if ($published) { Format-ReleaseVersion $published } else { 'not published' }
$comparison = if ($published) { Compare-ReleaseVersion $local $published } else { 1 }
if (-not $config.publishSettings.publishThisVersion) {
    $publish = $false
    $reason = "publishThisVersion is false in psgallery.json"
}
elseif ($comparison -gt 0) {
    $publish = $true
    $reason = "version $localText is newer than the Gallery ($publishedText)"
}
elseif ($comparison -eq 0) {
    $publish = $false
    $reason = "version $localText is already on the Gallery; bump the version to publish"
}
else {
    throw "Manifest version $localText is lower than the published version $publishedText."
}

$isPrerelease = [bool]$local.Prerelease
Write-Host "$moduleName local=$localText gallery=$publishedText publish=$publish ($reason)"
if ($env:GITHUB_OUTPUT) {
    "publish=$($publish.ToString().ToLowerInvariant())" | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
    "version=$localText" | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
    "prerelease=$($isPrerelease.ToString().ToLowerInvariant())" | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
}
if ($env:GITHUB_STEP_SUMMARY) {
    "**$moduleName $localText** - publish: **$publish** ($reason)" | Out-File -FilePath $env:GITHUB_STEP_SUMMARY -Append -Encoding utf8
}

[PSCustomObject]@{
    Module           = $moduleName
    LocalVersion     = $localText
    PublishedVersion = $publishedText
    Prerelease       = $isPrerelease
    Publish          = $publish
    Reason           = $reason
}
