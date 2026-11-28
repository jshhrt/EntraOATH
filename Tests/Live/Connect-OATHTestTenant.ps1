<#
.SYNOPSIS
    Connects Microsoft Graph to the OATHTokens live-test tenant using a test app registration.
.DESCRIPTION
    Reads the app's client ID and secret from the macOS keychain (service "OATHTokens-Test-<Profile>",
    accounts "clientId" and "clientSecret") and the tenant ID from LiveTestSettings.psd1.

    Profiles:
      Full      - Policy.ReadWrite.AuthenticationMethod, UserAuthenticationMethod.ReadWrite.All, User.Read.All
      Inventory - Policy.ReadWrite.AuthenticationMethod, User.Read.All (per-user calls should get 403)
      Narrow    - Policy.ReadWrite.AuthenticationMethod, UserAuthMethod-HardwareOATH.ReadWrite.All, User.Read.All
      Delegated - your own signed-in account (run Connect-MgGraph -ContextScope CurrentUser once first);
                  the account needs the Authentication Policy Administrator and Authentication Administrator roles
#>
[CmdletBinding()]
param(
    [ValidateSet('Full', 'Inventory', 'Narrow', 'Delegated')]
    [string]$AppProfile = 'Full'
)

$settingsPath = Join-Path $PSScriptRoot 'LiveTestSettings.psd1'
if (-not (Test-Path $settingsPath)) {
    throw "Missing $settingsPath. Copy LiveTestSettings.example.psd1 and fill it in."
}
$settings = Import-PowerShellDataFile -Path $settingsPath

function Get-KeychainValue([string]$Service, [string]$Account) {
    $value = & security find-generic-password -s $Service -a $Account -w 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $value) {
        throw "Keychain entry not found: service '$Service', account '$Account'."
    }
    return $value
}

if ($AppProfile -eq 'Delegated') {
    Connect-MgGraph -TenantId $settings.TenantId -ContextScope CurrentUser -NoWelcome -ErrorAction Stop `
        -Scopes 'Policy.ReadWrite.AuthenticationMethod', 'UserAuthenticationMethod.ReadWrite.All', 'User.Read.All'
    return $settings
}

$service = "OATHTokens-Test-$AppProfile"
$clientId = Get-KeychainValue $service 'clientId'
$secure = ConvertTo-SecureString (Get-KeychainValue $service 'clientSecret') -AsPlainText -Force
$credential = [System.Management.Automation.PSCredential]::new($clientId, $secure)

Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null
Connect-MgGraph -TenantId $settings.TenantId -ClientSecretCredential $credential -NoWelcome -ErrorAction Stop
$context = Get-MgContext
Write-Verbose "Connected as app $($context.ClientId) ($($context.AuthType)); roles: $($context.Scopes -join ', ')"
return $settings
