<#
.SYNOPSIS
    Imports OATH hardware tokens from various sources
.DESCRIPTION
    Imports OATH hardware tokens from CSV, JSON, or other source formats and adds them 
    to Microsoft Entra ID. Can also assign tokens to users during import.
.PARAMETER FilePath
    Path to the file containing token data (JSON or CSV)
.PARAMETER InputObject
    Token data passed as an object (alternative to FilePath): either an object shaped like the JSON
    file (with 'inventory' and/or 'assignments'), or an array of token objects
.PARAMETER Format
    The format of the input data. Options are JSON, CSV
.PARAMETER SchemaType
    Which lists to read from JSON (or InputObject) data:
    - Mixed (default): the 'inventory' tokens, with any assignTo, and the 'assignments' list
    - Inventory: only the 'inventory' tokens; the 'assignments' list is ignored
    - UserAssignments: only the 'assignments' list, for tokens that already exist. If the data has an
      'assignments' list, its 'inventory' tokens are not added.
.PARAMETER AssignToUsers
    When specified as $false, skips user assignment even if tokens have assignTo properties.
    Defaults to $true to process user assignments automatically. Tokens that also have
    activate = true are assigned and activated in one call, using their secret.
.PARAMETER Force
    Skips confirmation prompts
.PARAMETER Delimiter
    The delimiter character used in CSV files. Defaults to comma (,)
.EXAMPLE
    Import-OATHToken -FilePath "C:\Temp\tokens.json" -Format JSON
    
    Imports tokens from a JSON file using the default schema and assigns users automatically
.EXAMPLE
    Import-OATHToken -FilePath "C:\Temp\tokens.json" -Format JSON -AssignToUsers:$false
    
    Imports tokens from a JSON file but skips user assignments even if specified in the file
.EXAMPLE
    Import-OATHToken -FilePath "C:\Temp\tokens.csv" -Format CSV
    
    Imports tokens from a CSV file and assigns users automatically if specified
.EXAMPLE
    Import-OATHToken -FilePath "C:\Temp\tokens.csv" -Format CSV -Delimiter "`t"
    
    Imports tokens from a tab-delimited CSV file
.NOTES
    Requires Microsoft.Graph.Authentication and these permissions:
    - Policy.ReadWrite.AuthenticationMethod
    - UserAuthenticationMethod.ReadWrite.All (assigning and activating)
    - User.Read.All (user lookup)
#>

function Import-OATHToken {
    [CmdletBinding(DefaultParameterSetName = 'File', SupportsShouldProcess = $true)]
    param(
        [Parameter(ParameterSetName = 'File', Mandatory = $true)]
        [string]$FilePath,
        
        [Parameter(ParameterSetName = 'Object', Mandatory = $true)]
        [object]$InputObject,
        
        [Parameter()]
        [ValidateSet('JSON', 'CSV')]
        [string]$Format,
        
        [Parameter()]
        [ValidateSet('Inventory', 'UserAssignments', 'Mixed')]
        [string]$SchemaType = 'Mixed',
        
        [Parameter()]
        [bool]$AssignToUsers = $true,
        
        [Parameter()]
        [switch]$Force,
        
        [Parameter()]
        [string]$Delimiter = ','
    )
    
    begin {
        # -Force only skips the prompt; -WhatIf still previews without changing anything
        if ($Force -and -not $PSBoundParameters.ContainsKey('Confirm')) { $ConfirmPreference = 'None' }
        $skipProcessing = -not (Test-MgConnection)
        if ($skipProcessing) { return }
        
        # Function to determine format from file extension
        function Get-FormatFromExtension {
            param([string]$Path)
            $extension = [System.IO.Path]::GetExtension($Path).ToLower()
            switch ($extension) {
                '.json' { return 'JSON' }
                '.csv' { return 'CSV' }
                default { throw "Cannot determine format from file extension: $extension. Please specify -Format." }
            }
        }
        
        # Returns the first non-empty value among the given property names. Works for hashtables and
        # objects (PSObject.Properties doesn't see hashtable keys); names are case-insensitive.
        function Get-ItemField {
            param($Item, [string[]]$Names)
            foreach ($name in $Names) {
                $value = Get-OATHItemValue $Item $name
                if ($null -ne $value -and "$value" -ne '') { return $value }
            }
            return $null
        }

        # Converts CSV rows, hashtables or objects into token hashtables for Add-OATHToken
        function ConvertTo-TokenObjects {
            param(
                [Parameter(Mandatory = $true)]
                [object[]]$InputData,

                [Parameter()]
                [bool]$ProcessUserAssignments = $true
            )

            $tokens = [System.Collections.Generic.List[object]]::new()
            $counter = 0

            foreach ($item in $InputData) {
                $counter++
                if ($null -eq $item) { continue }

                # Rows from Export-OATHToken have Id, Status and LastUsed but no secret
                $isExportFormat = $null -ne (Get-OATHItemValue $item 'Id') -and
                                  $null -ne (Get-OATHItemValue $item 'Status') -and
                                  $null -ne (Get-OATHItemValue $item 'LastUsed')

                $serial = Get-ItemField $item 'serialNumber'
                if (-not $serial) {
                    Write-Error "Item #$counter is missing required 'serialNumber' property"
                    continue
                }
                $secret = Get-ItemField $item 'secretKey'
                if (-not $secret) {
                    $hint = if ($isExportFormat) { " Exports don't contain secrets; add a secretKey column." } else { '' }
                    Write-Error "Item #$counter ($serial) is missing required 'secretKey' property.$hint"
                    continue
                }

                $token = @{
                    serialNumber          = "$serial"
                    secretKey             = "$secret"
                    manufacturer          = $(if ($v = Get-ItemField $item 'manufacturer') { "$v" } else { 'Yubico' })
                    model                 = $(if ($v = Get-ItemField $item 'model') { "$v" } else { 'YubiKey' })
                    timeIntervalInSeconds = $(if ($v = Get-ItemField $item 'timeIntervalInSeconds', 'TimeInterval') { $v } else { 30 })
                    hashFunction          = $(if ($v = Get-ItemField $item 'hashFunction') { "$v" } else { 'hmacsha1' })
                }
                if ($v = Get-ItemField $item 'displayName') { $token['displayName'] = "$v" }
                if ($v = Get-ItemField $item 'secretFormat') { $token['secretFormat'] = "$v" }

                # Activate after assigning (needs the secret, which Graph never returns)
                $activateValue = "$(Get-OATHItemValue $item 'activate')".Trim().ToLowerInvariant()
                if ($activateValue -in 'true', 'yes', 'y', '1') {
                    $token['activate'] = $true
                }
                elseif ($activateValue -notin '', 'false', 'no', 'n', '0', 'off') {
                    Write-Warning "Token $serial`: activate value '$activateValue' isn't recognised (use true/false, yes/no or 1/0); the token won't be activated."
                }

                if ($ProcessUserAssignments) {
                    $userId = $null
                    $fromExport = $false
                    $assignTo = Get-OATHItemValue $item 'assignTo'
                    if ($assignTo -is [string] -and $assignTo.Trim()) {
                        # A CSV column can only hold the user ID or UPN itself
                        $userId = $assignTo
                    }
                    elseif ($null -ne $assignTo -and $assignTo -isnot [string]) {
                        $userId = Get-OATHItemValue $assignTo 'id'
                        if (-not $userId) {
                            Write-Warning "Token $serial`: assignTo must be a user ID or UPN, or an object with an 'id'"
                        }
                    }
                    elseif ($v = Get-ItemField $item 'userId') {
                        $userId = $v
                    }
                    elseif ($isExportFormat) {
                        # Exports carry the assignee's object ID (Graph doesn't return the UPN). The ID
                        # only means something in the tenant the export came from.
                        if ($v = Get-ItemField $item 'AssignedToUpn', 'AssignedToId') {
                            $userId = $v
                            $fromExport = $true
                            Write-Verbose "Token $serial`: restoring the exported assignment to $userId"
                        }
                    }

                    $userId = "$userId".Trim()
                    if ($userId) {
                        # Exported IDs are looked up too: an ID from another tenant would make Graph
                        # reject the whole create instead of leaving the token unassigned
                        if ($fromExport -or -not (Test-OATHTokenId -TokenId $userId -WarningAction SilentlyContinue)) {
                            try {
                                $resolvedUser = Get-MgUserByIdentifier -Identifier $userId
                                Write-Verbose "Resolved user identifier '$userId' to ID: $($resolvedUser.id)"
                                $userId = $resolvedUser.id
                            }
                            catch {
                                Write-Warning "Token $serial`: $_ The token will be added unassigned."
                                $userId = $null
                            }
                        }
                        if ($userId) {
                            $token['assignTo'] = @{ id = $userId }
                        }
                    }
                }

                $tokens.Add($token)
            }

            # The comma stops PowerShell unrolling a one-token list into the bare hashtable, whose
            # .Count is its number of keys
            return ,$tokens.ToArray()
        }

        # Validates the shape of JSON (or InputObject) data: an 'inventory' and/or 'assignments' list
        function Test-JsonSchema {
            param(
                [Parameter(Mandatory = $true)]
                [object]$JsonData,

                [Parameter(Mandatory = $true)]
                [ValidateSet('Inventory', 'UserAssignments', 'Mixed')]
                [string]$SchemaType
            )

            $hasInventory = $null -ne (Get-OATHItemValue $JsonData 'inventory')
            $hasAssignments = $null -ne (Get-OATHItemValue $JsonData 'assignments')

            switch ($SchemaType) {
                'Inventory' {
                    if (-not $hasInventory) {
                        Write-Error "The data does not contain an 'inventory' list."
                        return $false
                    }
                }
                default {
                    if (-not ($hasInventory -or $hasAssignments)) {
                        Write-Error "The data must contain an 'inventory' list (which may include 'assignTo' properties) or an 'assignments' list."
                        return $false
                    }
                }
            }
            return $true
        }

        function Import-TokenInventory {
            # Adds tokens, then assigns or assigns-and-activates the ones that ask for it
            param(
                [Parameter(Mandatory = $true)][object[]]$Tokens,
                [bool]$AssignToUsers = $true
            )

            # Only the first record for a serial is used: Add-OATHToken would skip the others, and they
            # must not then assign or activate the token created from the first one
            $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
            $unique = [System.Collections.Generic.List[object]]::new()
            foreach ($token in $Tokens) {
                $serial = "$($token.serialNumber)".Trim()
                if ($seen.Add($serial)) {
                    $unique.Add($token)
                }
                else {
                    Write-Warning "Token with serial number $serial appears more than once in the input; only the first record is used."
                }
            }
            $Tokens = @($unique)

            # Tokens that will be activated are created unassigned and then assigned and activated in one call.
            # Tokens that are only assigned are assigned as part of creation.
            $addRequests = foreach ($token in $Tokens) {
                $request = @{}
                foreach ($key in $token.Keys) {
                    if ($key -ne 'activate') { $request[$key] = $token[$key] }
                }
                if ($token.activate -and $token.assignTo) {
                    $request.Remove('assignTo')
                }
                $request
            }

            Write-Host "Adding $($Tokens.Count) tokens to inventory..." -ForegroundColor Cyan
            $added = @(Add-OATHToken -Tokens @($addRequests))
            if ($added.Count -eq 0) {
                Write-Warning "Failed to add any tokens."
                return
            }

            if ($AssignToUsers) {
                $eligible = 0
                $assigned = 0
                $activated = 0
                foreach ($token in $Tokens) {
                    if (-not ($token.assignTo -and $token.assignTo.id)) { continue }
                    $eligible++
                    $userId = $token.assignTo.id
                    $addedToken = $added | Where-Object { $_.serialNumber -ceq "$($token.serialNumber)".Trim() } | Select-Object -First 1
                    if (-not $addedToken) { continue }

                    if ($token.activate) {
                        # Same secret Add-OATHToken stored: Text verbatim, whitespace ignored for Base32/Hex
                        $secret = "$($token.secretKey)"
                        $format = Resolve-OATHSecretFormat -Secret $secret -Format "$($token.secretFormat)"
                        $result = Set-OATHTokenActive -TokenId $addedToken.id -UserId $userId -Secret $secret -SecretFormat $format -ErrorAction SilentlyContinue
                        if ($result.Success) {
                            $assigned++
                            $activated++
                        }
                        else {
                            Write-Warning "Token $($token.serialNumber) was added but not assigned and activated: $($result.Reason)"
                        }
                        continue
                    }

                    if ($addedToken.assignedTo.id -eq $userId -or $addedToken.status -eq 'assigned') {
                        $assigned++
                    }
                    elseif (Set-OATHTokenUser -TokenId $addedToken.id -UserId $userId -Force -ErrorAction SilentlyContinue -ErrorVariable assignError) {
                        $assigned++
                    }
                    else {
                        $why = if ($assignError) { ": $($assignError[-1])" } else { "." }
                        Write-Warning "Token $($token.serialNumber) was added but could not be assigned to $userId$why"
                    }
                }

                if ($eligible -gt 0) {
                    Write-Host "Assigned $assigned of $eligible tokens to users$(if ($activated) { " ($activated activated)" })." -ForegroundColor Green
                }
            }

            Write-Host "Successfully imported $($added.Count) of $($Tokens.Count) tokens." -ForegroundColor Green
            return $added
        }

        function Import-TokenAssignments {
            # Assigns existing tokens to users from an 'assignments' array; returns the number assigned
            param([Parameter(Mandatory = $true)][object[]]$Assignments)

            Write-Host "Processing $($Assignments.Count) token assignments..." -ForegroundColor Cyan
            $done = 0
            $failed = 0
            foreach ($assignment in $Assignments) {
                if (-not $assignment.userId -or -not $assignment.tokenId) {
                    Write-Warning "Assignment missing userId or tokenId."
                    $failed++
                    continue
                }
                if (-not (Test-OATHTokenId -TokenId $assignment.tokenId)) {
                    Write-Warning "Invalid token ID format in assignment: $($assignment.tokenId). Must be a valid GUID."
                    $failed++
                    continue
                }
                if (-not $PSCmdlet.ShouldProcess($assignment.tokenId, "Assign to user $($assignment.userId)")) {
                    continue
                }
                if (Set-OATHTokenUser -TokenId $assignment.tokenId -UserId $assignment.userId -Force -ErrorAction SilentlyContinue -ErrorVariable assignError) {
                    $done++
                }
                elseif (-not $WhatIfPreference) {
                    $why = if ($assignError) { ": $($assignError[-1])" } else { "." }
                    Write-Warning "Could not assign token $($assignment.tokenId) to $($assignment.userId)$why"
                    $failed++
                }
            }

            Write-Host "Assigned $done tokens to users ($failed failed)." -ForegroundColor Green
            return $done
        }
    }
    

    process {
        if ($skipProcessing) {
            return $false
        }

        try {
            $tokens = $null
            $assignments = $null
            $inputData = $null

            if ($PSCmdlet.ParameterSetName -eq 'File') {
                if (-not (Test-Path -Path $FilePath -PathType Leaf)) {
                    throw "File not found: $FilePath"
                }
                if (-not $Format) {
                    $Format = Get-FormatFromExtension -Path $FilePath
                }

                if ($Format -eq 'CSV') {
                    Write-Verbose "Loading CSV data from $FilePath with delimiter '$Delimiter'..."
                    $csvData = @(Import-Csv -Path $FilePath -Delimiter $Delimiter)
                    if ($csvData.Count -eq 0) {
                        Write-Warning "No rows found in CSV file."
                        return $false
                    }
                    $tokens = ConvertTo-TokenObjects -InputData $csvData -ProcessUserAssignments $AssignToUsers
                }
                else {
                    Write-Verbose "Loading JSON data from $FilePath..."
                    $inputData = Get-Content -Path $FilePath -Raw | ConvertFrom-Json
                }
            }
            elseif ($null -ne (Get-OATHItemValue $InputObject 'inventory') -or $null -ne (Get-OATHItemValue $InputObject 'assignments')) {
                # Same shape as a JSON file
                $inputData = $InputObject
            }
            else {
                $items = @($InputObject)
                $tokens = ConvertTo-TokenObjects -InputData $items -ProcessUserAssignments $AssignToUsers
            }

            if ($inputData) {
                if (-not (Test-JsonSchema -JsonData $inputData -SchemaType $SchemaType)) {
                    throw "Invalid JSON schema for type $SchemaType."
                }

                $processInventory = $true
                $processAssignments = $AssignToUsers
                $inventoryItems = Get-OATHItemValue $inputData 'inventory'
                $assignmentItems = Get-OATHItemValue $inputData 'assignments'
                if ($SchemaType -eq 'UserAssignments' -and $null -ne $assignmentItems) {
                    # Assignments for existing tokens take priority for this schema
                    $processInventory = $false
                    $processAssignments = $true
                }
                elseif ($SchemaType -eq 'Inventory') {
                    $processAssignments = $false
                }

                if ($processInventory -and $null -ne $inventoryItems) {
                    $tokens = ConvertTo-TokenObjects -InputData @($inventoryItems) -ProcessUserAssignments $AssignToUsers
                }
                if ($processAssignments -and $null -ne $assignmentItems) {
                    $assignments = @($assignmentItems)
                }
            }

            $addedTokens = @()
            if ($null -ne $tokens) {
                if ($tokens.Count -eq 0) {
                    Write-Warning "No valid tokens found to import."
                }
                elseif ($PSCmdlet.ShouldProcess("$($tokens.Count) tokens", "Import")) {
                    $addedTokens = @(Import-TokenInventory -Tokens $tokens -AssignToUsers $AssignToUsers)
                }
                else {
                    if (-not $WhatIfPreference) { Write-Warning "Import canceled by user." }
                    return $false
                }
            }

            $assignedCount = 0
            if ($assignments) {
                $assignedCount = Import-TokenAssignments -Assignments $assignments
            }

            if ($addedTokens.Count -gt 0) {
                return $addedTokens
            }
            return ($assignedCount -gt 0)
        }
        catch {
            Write-Error "Error importing tokens: $_"
            return $false
        }
    }
}

# Add aliases for backward compatibility - only if they don't already exist
if (-not (Get-Alias -Name 'Add-BulkHardwareOathTokens' -ErrorAction SilentlyContinue)) {
    New-Alias -Name 'Add-BulkHardwareOathTokens' -Value 'Import-OATHToken'
}
if (-not (Get-Alias -Name 'Add-BulkHardwareOathTokensToUsers' -ErrorAction SilentlyContinue)) {
    New-Alias -Name 'Add-BulkHardwareOathTokensToUsers' -Value 'Import-OATHToken'
}