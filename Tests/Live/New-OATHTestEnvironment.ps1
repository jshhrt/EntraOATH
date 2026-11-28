<#
.SYNOPSIS
    Creates the live-test users and app registrations in a dev tenant and stores the app secrets in the macOS keychain.
.DESCRIPTION
    Creates three users with no roles (one with an apostrophe in its UPN) and three app registrations
    with application permissions, grants admin consent, adds a client secret valid for -SecretDays,
    stores it in the keychain (service "OATHTokens-Test-<Profile>"), and writes LiveTestSettings.psd1.

    Run it signed in as an administrator who can create users and app registrations and grant consent.
    Don't run it against a production tenant.
.EXAMPLE
    ./New-OATHTestEnvironment.ps1 -TenantId 00000000-0000-0000-0000-000000000000 -UserDomain contoso.com
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$TenantId,
    [Parameter(Mandatory = $true)][string]$UserDomain,
    [int]$SecretDays = 14
)

$ErrorActionPreference = 'Stop'
Connect-MgGraph -TenantId $TenantId -Scopes 'User.ReadWrite.All', 'Application.ReadWrite.All', 'AppRoleAssignment.ReadWrite.All' -ContextScope CurrentUser -NoWelcome
$g = 'https://graph.microsoft.com/v1.0'

function New-RandomPassword {
    $b = [byte[]]::new(24)
    [Security.Cryptography.RandomNumberGenerator]::Fill($b)
    'Aa1!' + [Convert]::ToBase64String($b)
}

$users = [ordered]@{
    User1     = @{ upn = "oath-t1@$UserDomain"; nick = 'oatht1'; name = 'OATH Test 1' }
    User2     = @{ upn = "oath-t2@$UserDomain"; nick = 'oatht2'; name = 'OATH Test 2' }
    UserQuote = @{ upn = "o'brien.oath@$UserDomain"; nick = 'obrienoath'; name = "OATH Test O'Brien" }
}
foreach ($key in $users.Keys) {
    $u = $users[$key]
    $existing = $null
    try { $existing = Invoke-MgGraphRequest -Method GET -Uri "$g/users/$([uri]::EscapeDataString($u.upn))?`$select=id" } catch { $existing = $null }
    if ($existing) { Write-Host "User exists: $($u.upn)"; continue }
    $body = @{
        accountEnabled = $true; displayName = $u.name; mailNickname = $u.nick; userPrincipalName = $u.upn
        passwordProfile = @{ forceChangePasswordNextSignIn = $true; password = (New-RandomPassword) }
    }
    $null = Invoke-MgGraphRequest -Method POST -Uri "$g/users" -Body ($body | ConvertTo-Json -Depth 5) -ContentType 'application/json'
    Write-Host "Created user: $($u.upn)"
}

$graphSp = (Invoke-MgGraphRequest -Method GET -Uri "$g/servicePrincipals?`$filter=appId eq '00000003-0000-0000-c000-000000000000'&`$select=id,appRoles").value[0]
$profiles = [ordered]@{
    Full      = @('Policy.ReadWrite.AuthenticationMethod', 'UserAuthenticationMethod.ReadWrite.All', 'User.Read.All')
    Inventory = @('Policy.ReadWrite.AuthenticationMethod', 'User.Read.All')
    Narrow    = @('Policy.ReadWrite.AuthenticationMethod', 'UserAuthMethod-HardwareOATH.ReadWrite.All', 'User.Read.All')
}
foreach ($name in $profiles.Keys) {
    $display = "OATHTokens-Test-$name"
    $roleIds = foreach ($value in $profiles[$name]) {
        $role = $graphSp.appRoles | Where-Object { $_.value -eq $value }
        if (-not $role) { throw "Graph app role not found: $value" }
        $role.id
    }

    $app = (Invoke-MgGraphRequest -Method GET -Uri "$g/applications?`$filter=displayName eq '$display'").value | Select-Object -First 1
    if (-not $app) {
        $body = @{
            displayName = $display; signInAudience = 'AzureADMyOrg'
            requiredResourceAccess = @(@{ resourceAppId = '00000003-0000-0000-c000-000000000000'; resourceAccess = @($roleIds | ForEach-Object { @{ id = $_; type = 'Role' } }) })
        }
        $app = Invoke-MgGraphRequest -Method POST -Uri "$g/applications" -Body ($body | ConvertTo-Json -Depth 6) -ContentType 'application/json'
    }
    $sp = (Invoke-MgGraphRequest -Method GET -Uri "$g/servicePrincipals?`$filter=appId eq '$($app.appId)'").value | Select-Object -First 1
    if (-not $sp) {
        $sp = Invoke-MgGraphRequest -Method POST -Uri "$g/servicePrincipals" -Body (@{ appId = $app.appId } | ConvertTo-Json) -ContentType 'application/json'
    }
    $granted = @((Invoke-MgGraphRequest -Method GET -Uri "$g/servicePrincipals/$($sp.id)/appRoleAssignments").value.appRoleId)
    foreach ($roleId in $roleIds) {
        if ($granted -notcontains $roleId) {
            $null = Invoke-MgGraphRequest -Method POST -Uri "$g/servicePrincipals/$($sp.id)/appRoleAssignments" -ContentType 'application/json' `
                -Body (@{ principalId = $sp.id; resourceId = $graphSp.id; appRoleId = $roleId } | ConvertTo-Json)
        }
    }
    $credential = Invoke-MgGraphRequest -Method POST -Uri "$g/applications/$($app.id)/addPassword" -ContentType 'application/json' `
        -Body (@{ passwordCredential = @{ displayName = 'live-tests'; endDateTime = (Get-Date).ToUniversalTime().AddDays($SecretDays).ToString('o') } } | ConvertTo-Json)
    & security add-generic-password -U -s $display -a clientId -w $app.appId | Out-Null
    & security add-generic-password -U -s $display -a clientSecret -w $credential.secretText | Out-Null
    Write-Host "App ready: $display ($($profiles[$name] -join ', ')); secret stored in the keychain"
}

$settings = @"
@{
    TenantId  = '$TenantId'
    User1     = '$($users.User1.upn)'
    User2     = '$($users.User2.upn)'
    UserQuote = "$($users.UserQuote.upn)"
}
"@
Set-Content -Path (Join-Path $PSScriptRoot 'LiveTestSettings.psd1') -Value $settings
Write-Host "Wrote LiveTestSettings.psd1. New app secrets can take a minute to start working."
