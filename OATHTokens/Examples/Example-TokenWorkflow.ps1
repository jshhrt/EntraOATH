<#
.SYNOPSIS
    Example workflow for OATH token management
.DESCRIPTION
    Demonstrates adding a token, assigning and activating it for a user in one step,
    deactivating it, and cleaning up, using the OATHTokens module.
.NOTES
    This script is provided as an example of how to use the OATHTokens module
    for common token management tasks. It creates a demo token in your tenant.
#>

# Import the module - use a relative path for the example
$modulePath = Join-Path -Path $PSScriptRoot -ChildPath ".."
Import-Module -Name $modulePath -Force

# Connect to Microsoft Graph if not already connected
if (-not (Get-MgContext)) {
    Write-Host "Connecting to Microsoft Graph..." -ForegroundColor Yellow
    Connect-MgGraph -Scopes "Policy.ReadWrite.AuthenticationMethod", "UserAuthenticationMethod.ReadWrite.All", "User.Read.All"
}

Write-Host "=== OATH Token Management Example Workflow ===" -ForegroundColor Cyan

#region Step 1: Generate a unique serial number and a secret
Write-Host "`nStep 1: Generate a unique serial number and a secret" -ForegroundColor Green

$serialNumber = New-OATHTokenSerial -Prefix "DEMO-" -Format Alphanumeric -CheckExisting
Write-Host "Generated serial number: $serialNumber" -ForegroundColor Yellow

# 20 random bytes (160 bits), the usual size for an HMAC-SHA1 TOTP seed, as Base32
$secretBytes = [byte[]]::new(20)
[System.Security.Cryptography.RandomNumberGenerator]::Fill($secretBytes)
$secretHex = -join ($secretBytes | ForEach-Object { $_.ToString('x2') })
$base32Secret = (Convert-Base32 -InputString $secretHex -InputFormat Hex).TrimEnd('=')
Write-Host "Generated a random secret. Program it into your token or authenticator app before activating; keep it private." -ForegroundColor Yellow
#endregion

#region Step 2: Add the token to the inventory
Write-Host "`nStep 2: Add the token to the inventory" -ForegroundColor Green

$addedToken = Add-OATHToken -SerialNumber $serialNumber -SecretKey $base32Secret -Manufacturer "Example Corp" -Model "Demo Token" `
    -DisplayName "Demo Token ($serialNumber)" -TimeIntervalInSeconds 30 -HashFunction hmacsha1

if (-not $addedToken) {
    Write-Host "Failed to add token. Exiting example." -ForegroundColor Red
    return
}
$tokenId = @($addedToken)[0].id
Get-OATHToken -TokenId $tokenId | Format-List Id, SerialNumber, DisplayName, Status, TimeInterval, HashFunction
#endregion

#region Step 3: Assign and activate for a user in one step
Write-Host "`nStep 3: Assign and activate the token for a user" -ForegroundColor Green

$userIdentifier = "$(Read-Host "Enter the user's UPN or object ID, or press Enter to skip")".Trim()
if ($userIdentifier) {
    # The code is generated from the secret using the token's own time interval and hash function.
    # Because the token is not assigned yet, it is assigned and activated in a single Graph call.
    $activation = Set-OATHTokenActive -TokenId $tokenId -UserId $userIdentifier -Secret $base32Secret -DisplayName "Demo token" -ErrorAction SilentlyContinue

    if ($activation.Success) {
        Write-Host "Token assigned to $($activation.UserName) and activated." -ForegroundColor Green

        #region Step 4: Deactivate (the token stays assigned)
        $deactivate = Read-Host "Deactivate the token again? (Y/N)"
        if ($deactivate -eq 'Y') {
            $result = Disable-OATHToken -TokenId $tokenId -Force -ErrorAction SilentlyContinue
            if ($result.Success) {
                Write-Host "Token deactivated; status is now '$($result.Status)'." -ForegroundColor Green
            }
            else {
                Write-Host "Deactivation failed: $($result.Reason)" -ForegroundColor Red
            }
        }
        #endregion
    }
    else {
        Write-Host "Activation failed: $($activation.Reason)" -ForegroundColor Red
        Write-Host "You can retry later with:" -ForegroundColor Yellow
        Write-Host "  Set-OATHTokenActive -TokenId $tokenId -UserId $userIdentifier -VerificationCode <code shown on the token>" -ForegroundColor Cyan
    }
}
else {
    Write-Host "No user specified. Skipping assignment." -ForegroundColor Yellow
}
#endregion

#region Step 5: Check token status
Write-Host "`nStep 5: Check token status" -ForegroundColor Green

$updatedToken = Get-OATHToken -TokenId $tokenId
Write-Host "Current token status: $($updatedToken.Status)" -ForegroundColor Yellow
Write-Host "Assigned to: $($updatedToken.AssignedToName)" -ForegroundColor Yellow
Write-Host "Note: a newly activated token can take up to an hour to appear in the user's Security info." -ForegroundColor Yellow
#endregion

#region Step 6: Clean up
Write-Host "`nStep 6: Clean up" -ForegroundColor Green

$removeNow = Read-Host "Do you want to remove the demo token? (Y/N)"
if ($removeNow -eq "Y") {
    # Entra only deletes unassigned tokens; -UnassignFirst removes it from the user first
    $removeResult = Remove-OATHToken -TokenId $tokenId -UnassignFirst -Force

    if ($removeResult) {
        Write-Host "Successfully removed token." -ForegroundColor Green
    }
    else {
        Write-Host "Failed to remove token." -ForegroundColor Red
    }
}
else {
    Write-Host "Token will remain in the system with ID: $tokenId" -ForegroundColor Yellow
}
#endregion

Write-Host "`nExample workflow complete!" -ForegroundColor Cyan
