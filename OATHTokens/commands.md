# OATHTokens PowerShell Module - Command Reference

This document provides a comprehensive reference for all implemented commands in the OATHTokens module, including their parameters and usage examples.

Serial numbers are matched exactly and **case-sensitively** everywhere. Users are identified by object ID or user principal name (UPN). See the README for the permissions and roles each command needs.

## Table of Contents

- [Core Commands](#core-commands)
  - [Add-OATHToken](#add-oathtoken)
  - [Get-OATHToken](#get-oathtoken)
  - [Remove-OATHToken](#remove-oathtoken)
  - [Set-OATHTokenUser](#set-oathtokenuser)
  - [Set-OATHTokenActive](#set-oathtokenactive)
  - [Disable-OATHToken](#disable-oathtoken)
- [Import/Export Commands](#importexport-commands)
  - [Import-OATHToken](#import-oathtoken)
  - [Export-OATHToken](#export-oathtoken)
- [Utility Commands](#utility-commands)
  - [Get-TOTP](#get-totp)
  - [New-OATHTokenSerial](#new-oathtokenserial)
  - [ConvertTo-Base32](#convertto-base32)
  - [Show-OATHTokenMenu](#show-oathtokenmenu)

## Core Commands

### Add-OATHToken

Adds OATH tokens to Microsoft Entra ID. Several tokens are created with Graph's bulk create call in batches of 20; each token's success or failure is reported individually.

#### Syntax

```powershell
Add-OATHToken
  -SerialNumber <String>
  -SecretKey <String>
  [-SecretFormat <String>]
  [-Manufacturer <String>]
  [-Model <String>]
  [-DisplayName <String>]
  [-TimeIntervalInSeconds <Int32>]
  [-HashFunction <String>]
  [-UserId <String>]
  [<CommonParameters>]

Add-OATHToken -Tokens <Object[]> [<CommonParameters>]
Add-OATHToken -Token <Object> [<CommonParameters>]
```

#### Parameters

| Parameter | Type | Description | Required | Default |
|-----------|------|-------------|----------|---------|
| SerialNumber | String | The unique serial number of the token (at most 32 characters) | Yes | |
| SecretKey | String | The secret key for the token | Yes | |
| SecretFormat | String | Format of the secret key (Base32, Hex, Text). If omitted, upper-case Base32 is read as Base32, an even-length hex string as Hex, and lower-case Base32 as Base32. Text always needs `-SecretFormat Text`. | No | Detected |
| Manufacturer | String | Manufacturer of the token | No | "Yubico" |
| Model | String | Model of the token | No | "YubiKey" |
| DisplayName | String | Friendly name | No | "<Manufacturer> <Model> (<SerialNumber>)" |
| TimeIntervalInSeconds | Int32 | Code refresh interval: 30 or 60 | No | 30 |
| HashFunction | String | hmacsha1 or hmacsha256 | No | hmacsha1 |
| UserId | String | Object ID or UPN of a user to assign the token to on creation | No | |
| Tokens / Token | Object | Hashtables or objects (for example from Import-Csv) with serialNumber, secretKey and the optional properties above, plus optional secretFormat and assignTo (a user ID or UPN, or @{ id = '<user ID or UPN>' }). Pipeline input is accepted. | Yes (in that parameter set) | |

Returns the created tokens as returned by Graph. Duplicate serial numbers (case-sensitive) are skipped with a warning.

#### Examples

```powershell
# Add a token with a Base32 secret
Add-OATHToken -SerialNumber "12345678" -SecretKey "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

# Add a token with a hexadecimal secret (stored as Base32 HIEFZ7GUMGGGDXBDLQYA26TQYQ)
Add-OATHToken -SerialNumber "87654321" -SecretKey "3a085cfcd4618c61dc235c300d7a70c4" -SecretFormat Hex

# Add a token with a text secret
Add-OATHToken -SerialNumber "11223344" -SecretKey "MySecretPassword123" -SecretFormat Text

# Add a 60-second SHA256 token with manufacturer and model details
Add-OATHToken -SerialNumber "YK-12345" -SecretKey "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567" -Manufacturer "Yubico" -Model "YubiKey 5 NFC" -TimeIntervalInSeconds 60 -HashFunction hmacsha256

# Add tokens from a CSV file with serialNumber and secretKey columns
Import-Csv tokens.csv | Add-OATHToken
```

### Get-OATHToken

Retrieves OATH tokens from Microsoft Entra ID with various filtering options. Exact serial numbers, statuses, users and trailing-`*` prefixes are filtered by Graph; other wildcard patterns are matched locally.

#### Syntax

```powershell
Get-OATHToken [-IncludeAll] [<CommonParameters>]
Get-OATHToken -TokenId <String> [<CommonParameters>]
Get-OATHToken -SerialNumber <String> [<CommonParameters>]
Get-OATHToken -UserId <String> [-Methods] [<CommonParameters>]
Get-OATHToken [-Status <String>] [-AvailableOnly] [-AssignedOnly] [-ActivatedOnly] [-FailedActivationOnly] [<CommonParameters>]
```

#### Parameters

| Parameter | Type | Description | Required | Default |
|-----------|------|-------------|----------|---------|
| TokenId | String | ID of a specific token to retrieve | No | |
| SerialNumber | String | Filter by serial number (case-sensitive; supports * ? [] wildcards) | No | |
| UserId | String | Filter by assigned user (object ID or UPN) | No | |
| Methods | Switch | With -UserId, read the user's hardware OATH methods instead of the inventory | No | False |
| Status | String | available, assigned, activated or failedActivation | No | |
| AvailableOnly | Switch | Return only unassigned tokens | No | False |
| AssignedOnly | Switch | Return only assigned, not yet activated tokens | No | False |
| ActivatedOnly | Switch | Return only activated tokens | No | False |
| FailedActivationOnly | Switch | Return only tokens whose last activation failed | No | False |

#### Examples

```powershell
# Get all tokens
Get-OATHToken

# Get a specific token by ID
Get-OATHToken -TokenId "00000000-0000-0000-0000-000000000000"

# Get tokens by serial number pattern
Get-OATHToken -SerialNumber "YK*"

# Get tokens assigned to a specific user
Get-OATHToken -UserId "user@example.com"

# Get all unassigned tokens
Get-OATHToken -AvailableOnly

# Get tokens whose activation failed (for example a mistyped code)
Get-OATHToken -Status failedActivation
```

### Remove-OATHToken

Removes OATH tokens from Microsoft Entra ID. Entra only deletes unassigned tokens, so an assigned token is refused unless `-UnassignFirst` is given.

#### Syntax

```powershell
Remove-OATHToken -TokenId <String> [-UnassignFirst] [-Force] [<CommonParameters>]
Remove-OATHToken -SerialNumber <String> [-UnassignFirst] [-Force] [<CommonParameters>]
```

#### Parameters

| Parameter | Type | Description | Required | Default |
|-----------|------|-------------|----------|---------|
| TokenId | String | ID of the token to remove (pipeline input from Get-OATHToken) | Yes (or SerialNumber) | |
| SerialNumber | String | Serial number of the token to remove | Yes (or TokenId) | |
| UnassignFirst | Switch | Unassign the token from its user, then remove it | No | False |
| Force | Switch | Skip confirmation prompt | No | False |

#### Examples

```powershell
# Remove a token with confirmation
Remove-OATHToken -TokenId "00000000-0000-0000-0000-000000000000"

# Unassign a token from its user and remove it, without confirmation
Remove-OATHToken -SerialNumber "12345678" -UnassignFirst -Force

# Remove all unassigned test tokens
Get-OATHToken -SerialNumber "TEST*" | Remove-OATHToken -Force
```

### Set-OATHTokenUser

Assigns or unassigns an OATH token to/from a user. Assigning doesn't activate the token. Returns `$true`, or writes one error and returns `$false` (with `-ErrorAction Stop`, the error is thrown).

#### Syntax

```powershell
Set-OATHTokenUser -TokenId <String> -UserId <String> [-Force] [<CommonParameters>]
Set-OATHTokenUser -SerialNumber <String> -UserId <String> [-Force] [<CommonParameters>]
Set-OATHTokenUser -TokenId <String> -Unassign [-Force] [<CommonParameters>]
Set-OATHTokenUser -SerialNumber <String> -Unassign [-Force] [<CommonParameters>]
```

#### Parameters

| Parameter | Type | Description | Required | Default |
|-----------|------|-------------|----------|---------|
| TokenId | String | ID of the token to assign/unassign | Yes (or SerialNumber) | |
| SerialNumber | String | Serial number of the token | Yes (or TokenId) | |
| UserId | String | Object ID or UPN of the user | Yes (for assignment) | |
| Unassign | Switch | Unassign the token from its current user | No | False |
| Force | Switch | Skip confirmation prompt | No | False |

A token that is already assigned to a different user is refused. A user can have at most 5 OATH methods; assigning a sixth fails with a clear message.

#### Examples

```powershell
# Assign a token to a user by UPN
Set-OATHTokenUser -TokenId "00000000-0000-0000-0000-000000000000" -UserId "user@example.com"

# Assign a token to a user by object ID, using the token's serial number
Set-OATHTokenUser -SerialNumber "12345678" -UserId "11111111-2222-3333-4444-555555555555"

# Unassign a token from its current user
Set-OATHTokenUser -TokenId "00000000-0000-0000-0000-000000000000" -Unassign

# Unassign all of a user's tokens
Get-OATHToken -UserId "user@contoso.com" | ForEach-Object { Set-OATHTokenUser -TokenId $_.Id -Unassign -Force }
```

### Set-OATHTokenActive

Activates an OATH token using a verification code, or the token's secret. If the token is unassigned it is assigned to the user and activated in one call; a token assigned to another user is refused.

Returns a result object with `Success`, `Reason` (on failure), `AlreadyActivated`, `Assigned` (true when it was assigned in the same call), `TokenId`, `SerialNumber`, `UserId`, `UserName` and `Status`. With `-ErrorAction Stop`, a failure is thrown instead of returned.

#### Syntax

```powershell
Set-OATHTokenActive
  (-TokenId <String> | -SerialNumber <String>)
  -UserId <String>
  -VerificationCode <String>
  [-DisplayName <String>]
  [<CommonParameters>]

Set-OATHTokenActive
  (-TokenId <String> | -SerialNumber <String>)
  -UserId <String>
  -Secret <String>
  [-SecretFormat <String>]
  [-DisplayName <String>]
  [<CommonParameters>]
```

#### Parameters

| Parameter | Type | Description | Required | Default |
|-----------|------|-------------|----------|---------|
| TokenId | String | ID of the token to activate (pipeline input by property name) | Yes (or SerialNumber) | |
| SerialNumber | String | Serial number of the token; must match exactly one token, including case | Yes (or TokenId) | |
| UserId | String | Object ID or UPN of the user | Yes | |
| VerificationCode | String | Current 6-digit code from the token | Yes (or Secret) | |
| Secret | String | Secret key; the code is generated with the token's time interval (30/60s) and hash function (SHA1/SHA256) | Yes (or VerificationCode) | |
| SecretFormat | String | Format of the secret key (Base32, Hex, Text). If omitted, upper-case Base32 is read as Base32, an even-length hex string as Hex, and lower-case Base32 as Base32. Text always needs `-SecretFormat Text`. | No | Detected |
| DisplayName | String | Name shown in the user's Security info. Applied only when the token is assigned and activated in one call | No | |

A rejected code leaves the token in the `failedActivation` status; run the command again with a new code. To deactivate an activated token, use `Disable-OATHToken`.

#### Examples

```powershell
# Activate a token with a manual verification code
Set-OATHTokenActive -TokenId "00000000-0000-0000-0000-000000000000" -UserId "user@example.com" -VerificationCode "123456"

# Activate a token using its secret key (generates the code)
Set-OATHTokenActive -TokenId "00000000-0000-0000-0000-000000000000" -UserId "user@example.com" -Secret "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

# Activate a token using a hexadecimal secret
Set-OATHTokenActive -TokenId "00000000-0000-0000-0000-000000000000" -UserId "user@example.com" -Secret "3a085cfcd4618c61dc235c300d7a70c4" -SecretFormat Hex

# Assign and activate an unassigned token by serial number, in one call
Set-OATHTokenActive -SerialNumber "12345678" -UserId "user@example.com" -VerificationCode "123456" -DisplayName "Work token"
```

### Disable-OATHToken

Deactivates an activated token. The token stays assigned to the user (status `assigned`) and can be activated again with `Set-OATHTokenActive`. Returns a result object like `Set-OATHTokenActive` (with `-ErrorAction Stop`, a failure is thrown instead).

#### Syntax

```powershell
Disable-OATHToken -TokenId <String> [-UserId <String>] [-Force] [<CommonParameters>]
Disable-OATHToken -SerialNumber <String> [-UserId <String>] [-Force] [<CommonParameters>]
```

#### Parameters

| Parameter | Type | Description | Required | Default |
|-----------|------|-------------|----------|---------|
| TokenId | String | ID of the token (pipeline input by property name) | Yes (or SerialNumber) | |
| SerialNumber | String | Serial number of the token | Yes (or TokenId) | |
| UserId | String | Optional check that the token is assigned to this user | No | |
| Force | Switch | Skip confirmation prompt | No | False |

#### Examples

```powershell
# Deactivate a token by serial number
Disable-OATHToken -SerialNumber "12345678"

# Deactivate all of a user's activated tokens
Get-OATHToken -UserId "user@example.com" | Where-Object Status -eq 'activated' | Disable-OATHToken -Force
```

## Import/Export Commands

### Import-OATHToken

Imports OATH tokens from a JSON or CSV file, or from objects. Tokens are added in bulk; tokens with `assignTo` are assigned to their user, and tokens that also have `activate = true` are assigned and activated in one call using their secret.

#### Syntax

```powershell
Import-OATHToken
  -FilePath <String>
  [-Format <String>]
  [-SchemaType <String>]
  [-AssignToUsers <Boolean>]
  [-Delimiter <String>]
  [-Force]
  [<CommonParameters>]

Import-OATHToken -InputObject <Object> [-SchemaType <String>] [-AssignToUsers <Boolean>] [-Force] [<CommonParameters>]
```

#### Parameters

| Parameter | Type | Description | Required | Default |
|-----------|------|-------------|----------|---------|
| FilePath | String | Path to the import file | Yes (or InputObject) | |
| InputObject | Object | An object shaped like the JSON file (inventory/assignments), or an array of tokens | Yes (or FilePath) | |
| Format | String | Format of the file (JSON, CSV) | No | From the file extension |
| SchemaType | String | Which lists to read. Mixed: 'inventory' (with any assignTo) and 'assignments'. Inventory: only 'inventory', without its 'assignments'. UserAssignments: only 'assignments' for existing tokens, so 'inventory' is skipped when an 'assignments' list is present. | No | Mixed |
| AssignToUsers | Boolean | Assign tokens to users during import; pass $false to skip | No | $true |
| Delimiter | String | Delimiter for CSV files | No | , |
| Force | Switch | Skip confirmation prompts | No | False |

#### Examples

```powershell
# Import tokens from a JSON file
Import-OATHToken -FilePath "tokens.json"

# Import tokens from a CSV file
Import-OATHToken -FilePath "tokens.csv" -Format CSV

# Import tokens and assignments from a JSON file
Import-OATHToken -FilePath "tokens_users.json"

# Only assign existing tokens from the file's 'assignments' list
Import-OATHToken -FilePath "tokens_users.json" -SchemaType UserAssignments

# Import tokens but skip the user assignments in the file
Import-OATHToken -FilePath "tokens_users.json" -AssignToUsers $false

# Import tokens from objects
Import-OATHToken -InputObject @(@{ serialNumber = "TK-1"; secretKey = "JBSWY3DPEHPK3PXP"; assignTo = @{ id = "user@example.com" }; activate = $true })

# Import from a CSV with a tab delimiter
Import-OATHToken -FilePath "tokens.csv" -Format CSV -Delimiter "`t"
```

### Export-OATHToken

Exports OATH tokens to a file.

#### Syntax

```powershell
Export-OATHToken 
  -FilePath <String> 
  [-Format <String>] 
  [-IncludeUsers] 
  [-IncludeSecrets] 
  [-Delimiter <Char>] 
  [<CommonParameters>]
```

#### Parameters

| Parameter | Type | Description | Required | Default |
|-----------|------|-------------|----------|---------|
| FilePath | String | Path to the export file | Yes | |
| Format | String | Format of the file (JSON, CSV) | No | CSV |
| IncludeUsers | Switch | Include user assignment information | No | False |
| IncludeSecrets | Switch | Include token secrets (if available) | No | False |
| Delimiter | Char | Delimiter for CSV files | No | , |

#### Examples

```powershell
# Export all tokens to a CSV file
Export-OATHToken -FilePath "tokens.csv"

# Export all tokens to a JSON file
Export-OATHToken -FilePath "tokens.json" -Format JSON

# Export tokens with user information
Export-OATHToken -FilePath "tokens_users.csv" -IncludeUsers

# Export tokens with secrets (if available)
Export-OATHToken -FilePath "tokens_with_secrets.json" -Format JSON -IncludeSecrets

# Export to a CSV with a tab delimiter
Export-OATHToken -FilePath "tokens.csv" -Delimiter "`t"
```

## Utility Commands

### Get-TOTP

Generates TOTP (Time-based One-Time Password) codes.

#### Syntax

```powershell
Get-TOTP 
  -Secret <String> 
  [-InputFormat <String>] 
  [-TimeStep <Int32>] 
  [-Digits <Int32>] 
  [-TimeOffset <Int32>] 
  [<CommonParameters>]
```

#### Parameters

| Parameter | Type | Description | Required | Default |
|-----------|------|-------------|----------|---------|
| Secret | String | The secret key for TOTP generation | Yes | |
| InputFormat | String | Format of the secret (Base32, Hex, Text) | No | Base32 |
| TimeStep | Int32 | Time interval in seconds | No | 30 |
| Digits | Int32 | Number of digits in the code | No | 6 |
| TimeOffset | Int32 | Time offset in seconds | No | 0 |

#### Examples

```powershell
# Generate a TOTP code from a Base32 secret
Get-TOTP -Secret "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

# Generate a TOTP code from a hexadecimal secret
Get-TOTP -Secret "3a085cfcd4618c61dc235c300d7a70c4" -InputFormat Hex

# Generate a TOTP code from a text secret
Get-TOTP -Secret "MySecretPassword123" -InputFormat Text

# Generate an 8-digit TOTP code
Get-TOTP -Secret "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567" -Digits 8
```

### New-OATHTokenSerial

Generates unique token serial numbers.

#### Syntax

```powershell
New-OATHTokenSerial 
  [-Prefix <String>] 
  [-Format <String>] 
  [-Length <Int32>] 
  [-Count <Int32>] 
  [-CheckExisting] 
  [<CommonParameters>]
```

#### Parameters

| Parameter | Type | Description | Required | Default |
|-----------|------|-------------|----------|---------|
| Prefix | String | Prefix for the serial number | No | "" |
| Format | String | Format of the serial (Numeric, Alphanumeric, Hex) | No | Numeric |
| Length | Int32 | Length of the random part | No | 8 |
| Count | Int32 | Number of serials to generate | No | 1 |
| CheckExisting | Switch | Check against existing serials | No | False |

#### Examples

```powershell
# Generate a numeric serial number
New-OATHTokenSerial

# Generate a serial number with a prefix
New-OATHTokenSerial -Prefix "YK-"

# Generate an alphanumeric serial number
New-OATHTokenSerial -Format Alphanumeric

# Generate a serial number with custom length
New-OATHTokenSerial -Length 12

# Generate multiple serial numbers
New-OATHTokenSerial -Count 5

# Generate a serial number checking for duplicates
New-OATHTokenSerial -CheckExisting
```

### Convert-Base32

Converts a string to Base32 encoding.

#### Syntax

```powershell
Convert-Base32 
  -InputString <String> 
  [-InputFormat <String>] 
  [-NoValidation] 
  [<CommonParameters>]
```

#### Parameters

| Parameter | Type | Description | Required | Default |
|-----------|------|-------------|----------|---------|
| InputString | String | Text string to convert | Yes | |
| InputFormat | String | Format of the input string (Base32, Hex, Text) | No | Hex |
| NoValidation | Switch | Skip validation of the input string | No | False |

#### Examples

```powershell
# Convert a text string to Base32
Convert-Base32 -InputString "MySecretPassword123" -InputFormat Text

# Convert a hexadecimal string to Base32 (returns HIEFZ7GUMGGGDXBDLQYA26TQYQ======)
Convert-Base32 -InputString "3a085cfcd4618c61dc235c300d7a70c4"

# Convert an already Base32-encoded string
Convert-Base32 -InputString "JBSWY3DPEB3W64TMMQ======" -InputFormat Base32
```

And the bulk token processing example should be:

```powershell
# Generate multiple tokens and export to CSV
$tokens = @()
for ($i = 1; $i -le 10; $i++) {
    $serialNumber = New-OATHTokenSerial -Prefix "BULK-" -CheckExisting
    $secret = Convert-Base32 -InputString ([Guid]::NewGuid().ToString()) -InputFormat Text
    $token = Add-OATHToken -SerialNumber $serialNumber -SecretKey $secret
    $tokens += [PSCustomObject]@{
        TokenId = $token.id
        SerialNumber = $serialNumber
        SecretKey = $secret
    }
}

# Export the tokens to a file
$tokens | Export-Csv -Path "bulk_tokens.csv" -NoTypeInformation

```

### Show-OATHTokenMenu

Displays the interactive OATH token management menu.

#### Syntax

```powershell
Show-OATHTokenMenu [<CommonParameters>]
```

#### Examples

```powershell
# Launch the interactive menu
Show-OATHTokenMenu
```

## Advanced Usage Examples

### Automating Token Setup

```powershell
# Generate a unique serial number
$serialNumber = New-OATHTokenSerial -Prefix "YK-" -Format Alphanumeric -CheckExisting

# Generate a random 160-bit secret as Base32
$bytes = [byte[]]::new(20)
[System.Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
$base32Secret = Convert-Base32 -InputString (-join ($bytes | ForEach-Object { $_.ToString('x2') })) -InputFormat Hex

# Add the token, then assign and activate it in one call
$token = Add-OATHToken -SerialNumber $serialNumber -SecretKey $base32Secret
$result = Set-OATHTokenActive -TokenId $token.id -UserId "user@example.com" -Secret $base32Secret
if (-not $result.Success) { Write-Warning $result.Reason }
```

### Bulk Token Processing

```powershell
# Generate multiple tokens and export to CSV
$tokens = @()
for ($i = 1; $i -le 10; $i++) {
    $serialNumber = New-OATHTokenSerial -Prefix "BULK-" -CheckExisting
    $secret = Convert-Base32 -InputString ([Guid]::NewGuid().ToString()) -InputFormat Text
    $token = Add-OATHToken -SerialNumber $serialNumber -SecretKey $secret
    $tokens += [PSCustomObject]@{
        TokenId = $token.id
        SerialNumber = $serialNumber
        SecretKey = $secret
    }
}

# Export the tokens to a file
$tokens | Export-Csv -Path "bulk_tokens.csv" -NoTypeInformation
```