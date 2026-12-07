# OATH Token Management for Microsoft Entra ID

A PowerShell module for managing hardware OATH tokens in Microsoft Entra ID (formerly Azure AD) through the Microsoft Graph API.

[Manage OATH Tokens in Entra](https://learn.microsoft.com/en-us/entra/identity/authentication/how-to-mfa-manage-oath-tokens#scenario-admin-creates-token-that-users-self-assign-and-activate)

> [!WARNING]
> **Version 0.7.0 contains breaking changes.** Read the [0.7.0 changelog](CHANGELOG.md#070---2026-11-28) before upgrading, and check any scripts that use the module.
>
> - **User lookup:** users must be given by object ID or user principal name. Display names and email addresses are no longer accepted.
> - **Removing tokens:** `Remove-OATHToken` refuses tokens that are assigned to a user. Add `-UnassignFirst` to unassign and remove them in one step.
> - **Activating tokens:** `Set-OATHTokenActive` now assigns an unassigned token to the user and activates it, instead of failing. It still refuses a token assigned to someone else. Its parameter sets have changed.
> - **Serial numbers:** serial numbers are matched exactly and case-sensitively. A serial that matches more than one token is an error, where earlier versions used the first match.
> - **Secrets:** hex and text secrets are now always converted to Base32. Earlier versions stored some of these secrets unconverted, which is the wrong secret. Tokens added that way won't accept codes from the physical token. Re-add them with 0.7.0.
> - **Permissions:** assigning and activating tokens needs `UserAuthenticationMethod.ReadWrite.All` (or `UserAuthMethod-HardwareOATH.ReadWrite.All`) and `User.Read.All`. See [Required permissions](#required-permissions).
>
> 0.7.0 is in preview as `0.7.0-beta1`. `Install-Module OATHTokens` keeps installing 0.6.2 until 0.7.0 is final. To try the preview: `Install-Module OATHTokens -AllowPrerelease`
>
> To stay on the previous version: `Install-Module OATHTokens -RequiredVersion 0.6.2`

## Overview

The module manages OATH-TOTP hardware tokens (such as YubiKeys) in Microsoft Entra ID. You can use the individual cmdlets in scripts, or the interactive menu.

## Features

- **Token lifecycle**
  - Add tokens one at a time or in bulk (30- or 60-second, SHA1 or SHA256)
  - Assign tokens to users by object ID or UPN
  - Activate tokens with a verification code or the token's secret, assigning them in the same step if needed
  - Deactivate tokens without unassigning them
  - Unassign tokens from users
  - Remove tokens

- **Inventory**
  - List tokens, filtered by status (including failed activations), serial number, or user
  - Export tokens to CSV or JSON

- **Bulk operations**
  - Import tokens from JSON or CSV
  - Assign tokens to users during import
  - Remove tokens in bulk

- **TOTP**
  - Generate TOTP codes (RFC 6238)
  - Activate a token from its secret without entering a code

- **Secret formats**
  - Base32
  - Hexadecimal
  - Plain text

## Prerequisites

- PowerShell 7.0 or newer
- Microsoft Graph PowerShell SDK module Microsoft.Graph.Authentication (2.26.1 or newer)
- A Microsoft Entra ID tenant in the global cloud. Hardware OATH management through Graph is in preview, is only in the Graph `beta` endpoint, and isn't available in national clouds (US Government, China).

### Required permissions

| Task | Graph permission | Entra role (delegated sign-in) |
|---|---|---|
| List tokens | `Policy.Read.All` or `Policy.ReadWrite.AuthenticationMethod` | Global Reader or Authentication Policy Administrator |
| Add, update, delete tokens | `Policy.ReadWrite.AuthenticationMethod` | Authentication Policy Administrator |
| Assign, activate, deactivate, unassign | `UserAuthenticationMethod.ReadWrite.All` or the narrower `UserAuthMethod-HardwareOATH.ReadWrite.All` | Authentication Administrator (Privileged Authentication Administrator if the user is an admin) |
| Look up users | `User.Read.All` | - |

Connect with:

```powershell
Connect-MgGraph -Scopes "Policy.ReadWrite.AuthenticationMethod","UserAuthenticationMethod.ReadWrite.All","User.Read.All"
```

`UserAuthMethod-HardwareOATH.ReadWrite.All` was tested as an application permission and covers every per-user action the module performs. The module warns once per connection if a permission is missing.

### Limits and behaviour to know

- A user can have at most 5 OATH methods (hardware tokens and authenticator apps combined).
- Serial numbers are at most 32 characters, and serial numbers and secrets must be unique in the tenant. Serial matching is exact and **case-sensitive**: `abc123` and `ABC123` are different tokens.
- Secrets are Base32 (the module converts hex and text), at most 128 characters, and write-only: Graph never returns them.
- Entra only deletes unassigned tokens. `Remove-OATHToken` refuses assigned tokens unless you pass `-UnassignFirst`.
- A wrong activation code leaves the token in the `failedActivation` status; activate again with a new code.
- Activation codes are accepted within ±1 day of drift for 30-second tokens and ±2 days for 60-second tokens.
- Inventory reads can lag a few seconds behind changes. A newly activated token can take up to an hour to appear in the user's Security info and work for sign-in.

## Installation

### Option 1: Install from PowerShell Gallery (Recommended)

```powershell
Install-Module -Name OATHTokens -Scope CurrentUser
```

To install the 0.7.0 preview (`0.7.0-beta1`) instead of the current stable version:

```powershell
Install-Module -Name OATHTokens -Scope CurrentUser -AllowPrerelease
```

### Option 2: Manual Installation

1. Clone this repository or download the ZIP file
2. Copy the module folder to one of your PowerShell module directories:

```powershell
# Find your PSModulePath
$env:PSModulePath -split ';'

# Copy the module (replace PATH_TO_MODULE with the actual path)
Copy-Item -Path "PATH_TO_MODULE\OATHTokens" -Destination "$HOME\Documents\PowerShell\Modules\" -Recurse
```

## Quick Start

1. Import the module:
   ```powershell
   Import-Module OATHTokens
   ```

2. Connect to Microsoft Graph:
   ```powershell
   Connect-MgGraph -Scopes "Policy.ReadWrite.AuthenticationMethod","UserAuthenticationMethod.ReadWrite.All","User.Read.All"
   ```

3. Start the interactive menu:
   ```powershell
   Show-OATHTokenMenu
   ```

4. Or use individual commands:
   ```powershell
   # List all tokens
   Get-OATHToken
   
   # Add a token
   Add-OATHToken -SerialNumber "12345678" -SecretKey "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
   
   # Assign a token to a user and activate it in one step
   Set-OATHTokenActive -SerialNumber "12345678" -UserId "user@example.com" -VerificationCode "123456"
   ```

## Module Structure

- **Public**: Exported cmdlets
  - **Add**, **Get**, **Remove**: Token management
  - **Set**: Assignment and activation
  - **Import**, **Export**: Bulk import and export
  - **UI**: Interactive menu
  - **Utility**: TOTP, Base32 conversion, and serial number generation

- **Private**: Internal helpers
  - Base32 conversion
  - Graph API requests
  - Validation

## Core Commands

| Command | Description |
|---------|-------------|
| `Add-OATHToken` | Adds OATH tokens to Entra ID |
| `Get-OATHToken` | Retrieves OATH tokens with filtering options |
| `Remove-OATHToken` | Removes OATH tokens from Entra ID |
| `Set-OATHTokenUser` | Assigns or unassigns tokens to/from users |
| `Set-OATHTokenActive` | Activates a token with a verification code or its secret, assigning it first if needed |
| `Disable-OATHToken` | Deactivates a token; it stays assigned |
| `Import-OATHToken` | Imports tokens from JSON or CSV files |
| `Export-OATHToken` | Exports tokens to various formats |
| `Show-OATHTokenMenu` | Displays the interactive management menu |
| `Get-TOTP` | Generates TOTP codes from secrets |
| `New-OATHTokenSerial` | Generates unique token serial numbers |

## JSON File Examples

### Token Inventory JSON

```json
{
  "inventory": [
    {
      "serialNumber": "YK-12345",
      "secretKey": "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567",
      "manufacturer": "Yubico",
      "model": "YubiKey 5"
    },
    {
      "serialNumber": "YK-67890",
      "secretKey": "3a085cfcd4618c61dc235c300d7a70c4",
      "secretFormat": "hex",
      "manufacturer": "Yubico",
      "model": "YubiKey 5 NFC"
    },
    {
      "serialNumber": "YK-ABCDE",
      "secretKey": "MySecretPassword123",
      "secretFormat": "text",
      "displayName": "My Special YubiKey"
    }
  ]
}
```

### Token Assignment JSON

```json
{
  "inventory": [
    {
      "serialNumber": "YK-12345",
      "secretKey": "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567",
      "assignTo": {
        "id": "user@example.com"
      }
    }
  ],
  "assignments": [
    {
      "tokenId": "00000000-0000-0000-0000-000000000000",
      "userId": "user@example.com"
    },
    {
      "tokenId": "11111111-1111-1111-1111-111111111111",
      "userId": "80d2efac-c489-49d5-b074-df2ed4dde02d"
    }
  ]
}
```

### Mixed Schema Example

```json
{
  "inventory": [
    {
      "serialNumber": "YK-30001",
      "secretKey": "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
    },
    {
      "serialNumber": "YK-30002",
      "secretKey": "48656c6c6f20576f726c6422",
      "secretFormat": "hex",
      "assignTo": {
        "id": "user@example.com"
      }
    }
  ],
  "assignments": [
    {
      "tokenId": "00000000-0000-0000-0000-000000000000",
      "userId": "00000000-0000-0000-0000-000000000001"
    }
  ]
}
```

## Common Tasks

### Adding a Token

```powershell
# Add a token with a Base32 secret
Add-OATHToken -SerialNumber "12345678" -SecretKey "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

# Add a token with a hexadecimal secret (stored as Base32 HIEFZ7GUMGGGDXBDLQYA26TQYQ)
Add-OATHToken -SerialNumber "87654321" -SecretKey "3a085cfcd4618c61dc235c300d7a70c4" -SecretFormat Hex

# Add a 60-second SHA256 token
Add-OATHToken -SerialNumber "TK-0001" -SecretKey "JBSWY3DPEHPK3PXP" -TimeIntervalInSeconds 60 -HashFunction hmacsha256

# Add a token with a text secret
Add-OATHToken -SerialNumber "11223344" -SecretKey "MySecretPassword123" -SecretFormat Text

# Add a token and assign to user directly
Add-OATHToken -SerialNumber "12345678" -SecretKey "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567" -UserId "user@example.com"
```

### Finding Tokens

```powershell
# Get all tokens
Get-OATHToken

# Get available (unassigned) tokens
Get-OATHToken -AvailableOnly

# Get activated tokens
Get-OATHToken -ActivatedOnly

# Find tokens by serial number (case-sensitive; supports wildcards)
Get-OATHToken -SerialNumber "YK*"

# Find tokens whose activation failed
Get-OATHToken -Status failedActivation

# Find tokens by user
Get-OATHToken -UserId "user@example.com"

# Read a user's tokens from their authentication methods (needs only per-user permissions)
Get-OATHToken -UserId "user@example.com" -Methods
```

### Assigning Tokens

```powershell
# Assign by token ID
Set-OATHTokenUser -TokenId "00000000-0000-0000-0000-000000000000" -UserId "user@example.com"

# Assign by serial number
Set-OATHTokenUser -SerialNumber "12345678" -UserId "user@example.com"

# Unassign a token
Set-OATHTokenUser -TokenId "00000000-0000-0000-0000-000000000000" -Unassign
```

### Activating and Deactivating Tokens

If the token isn't assigned yet, `Set-OATHTokenActive` assigns it to the user and activates it in one call. It refuses a token assigned to someone else.

```powershell
# Activate with a verification code
Set-OATHTokenActive -TokenId "00000000-0000-0000-0000-000000000000" -UserId "user@example.com" -VerificationCode "123456"

# Activate by serial number, with a display name shown in the user's Security info
Set-OATHTokenActive -SerialNumber "12345678" -UserId "user@example.com" -VerificationCode "123456" -DisplayName "Work token"

# Activate with a secret key (generates the code using the token's time interval and hash function)
Set-OATHTokenActive -TokenId "00000000-0000-0000-0000-000000000000" -UserId "user@example.com" -Secret "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

# Deactivate a token; it stays assigned to the user
Disable-OATHToken -SerialNumber "12345678"
```

`Set-OATHTokenActive` and `Disable-OATHToken` return a result object. Check its `Success` property (and `Reason` on failure). With `-ErrorAction Stop`, a failure is thrown as an error instead, so wrap the call in `try`/`catch` to read the reason.

### Removing Tokens

```powershell
# Remove an unassigned token
Remove-OATHToken -SerialNumber "12345678"

# Unassign the token from its user first, then remove it
Remove-OATHToken -SerialNumber "12345678" -UnassignFirst
```

### Bulk Operations

```powershell
# Import tokens from JSON
Import-OATHToken -FilePath "tokens.json" -Format JSON

# Import tokens and assign them to users (the default Mixed schema reads both 'inventory' and 'assignments')
Import-OATHToken -FilePath "tokens_users.json" -Format JSON

# Only assign existing tokens from the file's 'assignments' list; its 'inventory' tokens are not added
Import-OATHToken -FilePath "tokens_users.json" -Format JSON -SchemaType UserAssignments

# Import tokens from objects (an inventory object, or an array of tokens)
Import-OATHToken -InputObject $tokens

# Export tokens to CSV
Export-OATHToken -FilePath "tokens.csv"

# Export tokens to JSON
Export-OATHToken -FilePath "tokens.json" -Format JSON
```

### Generating TOTP Codes

```powershell
# Generate a TOTP code from a Base32 secret
Get-TOTP -Secret "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

# Generate a TOTP code from a hexadecimal secret
Get-TOTP -Secret "3a085cfcd4618c61dc235c300d7a70c4" -InputFormat Hex

# Generate a TOTP code from a text secret
Get-TOTP -Secret "MySecretPassword123" -InputFormat Text
```

## Interactive Menu

Run `Show-OATHTokenMenu` to open the menu.

### Main Menu
- **Get OATH**: Lists and exports tokens
- **Add OATH**: Adds, assigns, and activates tokens
- **Remove OATH**: Removes and unassigns tokens

### Get OATH Menu
- List All
- List Available
- List Activated
- Export to CSV
- Find by Serial Number
- Find by User ID/UPN
- List Failed Activations

### Add OATH Menu
- Add OATH Token
- Assign OATH User (by token ID or serial number)
- Activate OATH Token by token ID or serial number
- Bulk Import OATH Tokens
- Activate with TOTP by token ID or serial number
- Deactivate OATH Token

### Remove OATH Menu
- Remove OATH (asks before unassigning an assigned token)
- Bulk Remove OATH
- Unassign OATH token (by token ID or serial number)

## Advanced Scenarios

### Automating Token Setup

This script creates a token and assigns and activates it for a user in one step:

```powershell
# Generate a unique serial number
$serialNumber = New-OATHTokenSerial -Prefix "YK-" -Format Alphanumeric -CheckExisting

# Generate a random 160-bit secret and convert it to Base32
$bytes = [byte[]]::new(20)
[System.Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
$base32Secret = Convert-Base32 -InputString (-join ($bytes | ForEach-Object { $_.ToString('x2') })) -InputFormat Hex

# Add the token, then assign and activate it
$token = Add-OATHToken -SerialNumber $serialNumber -SecretKey $base32Secret
$result = Set-OATHTokenActive -TokenId $token.id -UserId "user@example.com" -Secret $base32Secret

if (-not $result.Success) { Write-Warning $result.Reason }
```

Keep the secret somewhere safe if you need it later (for example to program the token); Graph never returns it.

## Troubleshooting

### Common Issues

- **Not connected to Microsoft Graph**: run `Connect-MgGraph -Scopes "Policy.ReadWrite.AuthenticationMethod","UserAuthenticationMethod.ReadWrite.All","User.Read.All"`
- **Access denied (403)**: the account or app is missing a permission or role from the table in [Required permissions](#required-permissions)
- **Token not found**: check the token ID or serial number with `Get-OATHToken`. Serial numbers are case-sensitive.
- **User not found**: use the user's object ID or user principal name; display names aren't accepted
- **The user already has the maximum of 5 OATH methods**: remove one of the user's tokens or authenticator apps first
- **Entra rejected the verification code**: the code was wrong or expired, or the token's time interval or hash function doesn't match the device. The token is now `failedActivation`; try again with a new code.
- **Cannot delete an assigned token**: unassign it first, or use `Remove-OATHToken -UnassignFirst`

To check your Graph connection and permissions:

```powershell
Get-MgContext
(Get-MgContext).Scopes
```

Add `-Verbose` to any command for more detail. Secrets and verification codes are never written to the verbose stream.

```powershell
Set-OATHTokenUser -TokenId $id -UserId $user -Verbose
```

## Contributing

Pull requests are welcome.

### Publishing

The module is published to the PowerShell Gallery by a GitHub Actions workflow, configured in `psgallery.json`.

To publish a new version:

1. Set the same new version in `OATHTokens.psd1` (`ModuleVersion`) and `psgallery.json` (`version`), update the release notes, and keep `publishThisVersion` set to `true`.
2. Push or merge to `main`.
3. The workflow lints the module, runs the unit tests, and then publishes, but only if the manifest version is newer than the version on the PowerShell Gallery. Pushes that don't bump the version run the tests and skip publishing. A mismatch between the two files fails the run.

### Tests

```powershell
# Offline unit tests (run in CI)
Invoke-Pester ./Tests/Unit

# Live tests against a dev tenant (macOS: app secrets are kept in the keychain)
./Tests/Live/New-OATHTestEnvironment.ps1 -TenantId <tenant-id> -UserDomain <verified-domain>
Invoke-Pester ./Tests/Live -Tag Live

# Run the core and menu tests as your own signed-in account instead of the test app
$env:OATH_TEST_PROFILE = 'Delegated'; Invoke-Pester ./Tests/Live/OATHTokens.Live.Tests.ps1, ./Tests/Live/Menu.Live.Tests.ps1

# Remove the test apps and keychain entries (add -IncludeUsers to delete the test users too)
./Tests/Live/Remove-OATHTestEnvironment.ps1
```

The live tests create and delete tokens with the manufacturer `OATHTest`, and assign them to the test users you configure. Don't point them at a production tenant.

See `.github/workflows/README.md` for details.

## License

MIT. See [LICENSE](LICENSE).

## Acknowledgments

- The TOTP implementation is based on RFC 6238
- Credits to: https://gist.github.com/jonfriesen/234c7471c3e3199f97d5#file-totp-ps1

