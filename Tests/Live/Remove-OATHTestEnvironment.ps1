<#
.SYNOPSIS
    Removes the live-test app registrations and keychain entries, and optionally the test users.
.DESCRIPTION
    Removes any test tokens first (manufacturer "OATHTest"), then deletes the OATHTokens-Test-* app
    registrations and their keychain entries. With -IncludeUsers it also deletes the test users listed in
    LiveTestSettings.psd1 and the settings file itself.
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [switch]$IncludeUsers,

    # Skip confirmation prompts
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$settings = Import-PowerShellDataFile -Path (Join-Path $PSScriptRoot 'LiveTestSettings.psd1')
Connect-MgGraph -TenantId $settings.TenantId -Scopes 'Policy.ReadWrite.AuthenticationMethod', 'UserAuthenticationMethod.ReadWrite.All', 'User.ReadWrite.All', 'Application.ReadWrite.All' -ContextScope CurrentUser -NoWelcome
$g = 'https://graph.microsoft.com/v1.0'

& (Join-Path $PSScriptRoot 'Clear-OATHTestData.ps1')

foreach ($name in 'Full', 'Inventory', 'Narrow') {
    $display = "OATHTokens-Test-$name"
    $apps = @((Invoke-MgGraphRequest -Method GET -Uri "$g/applications?`$filter=displayName eq '$display'").value)
    foreach ($app in $apps) {
        if ($Force -or $PSCmdlet.ShouldProcess($display, 'Delete app registration')) {
            Invoke-MgGraphRequest -Method DELETE -Uri "$g/applications/$($app.id)" | Out-Null
            Write-Host "Deleted app registration $display ($($app.appId))"
        }
    }
    foreach ($account in 'clientId', 'clientSecret') {
        & security delete-generic-password -s $display -a $account 2>$null | Out-Null
    }
}

if ($IncludeUsers) {
    foreach ($upn in $settings.User1, $settings.User2, $settings.UserQuote) {
        if (-not $upn) { continue }
        if ($Force -or $PSCmdlet.ShouldProcess($upn, 'Delete test user')) {
            try {
                Invoke-MgGraphRequest -Method DELETE -Uri "$g/users/$([uri]::EscapeDataString($upn))" | Out-Null
                Write-Host "Deleted user $upn"
            }
            catch {
                Write-Warning "Could not delete user $upn`: $_"
            }
        }
    }
    Remove-Item -Path (Join-Path $PSScriptRoot 'LiveTestSettings.psd1')
}
