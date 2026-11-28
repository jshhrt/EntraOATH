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
    The schema type of the input data. Options are Inventory, UserAssignments, Mixed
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
        
        # Function to convert CSV or PSObject to token objects
        function ConvertTo-TokenObjects {
            param(
                [Parameter(Mandatory = $true)]
                [object[]]$InputData,
                
                [Parameter()]
                [bool]$ProcessUserAssignments = $true
            )
            
            $tokens = [System.Collections.Generic.List[object]]::new()
            $counter = 1
            
            foreach ($item in $InputData) {
                # Basic token properties
                $token = @{}
                
                # Try to detect if this is using export format
                $isExportFormat = $false
                if ($item.PSObject.Properties.Name -contains 'Id' -and 
                    $item.PSObject.Properties.Name -contains 'Status' -and
                    $item.PSObject.Properties.Name -contains 'LastUsed') {
                    $isExportFormat = $true
                }
                
                # Map properties from input
                if ($item.PSObject.Properties.Name -contains 'serialNumber' -or 
                    $item.PSObject.Properties.Name -contains 'SerialNumber') {
                    $token['serialNumber'] = if ($item.serialNumber) { $item.serialNumber } else { $item.SerialNumber }
                }
                elseif ($isExportFormat) {
                    $token['serialNumber'] = $item.SerialNumber
                }
                else {
                    Write-Error "Item #$counter is missing required 'serialNumber' property"
                    continue
                }
                
                if ($item.PSObject.Properties.Name -contains 'secretKey' -or 
                    $item.PSObject.Properties.Name -contains 'SecretKey') {
                    $token['secretKey'] = if ($item.secretKey) { $item.secretKey } else { $item.SecretKey }
                }
                # For export format, we need a secret key to be supplied (not in the export)
                elseif (-not $isExportFormat) {
                    Write-Error "Item #$counter is missing required 'secretKey' property"
                    continue
                }
                
                # Optional properties
                if ($item.PSObject.Properties.Name -contains 'manufacturer' -or 
                    $item.PSObject.Properties.Name -contains 'Manufacturer') {
                    $token['manufacturer'] = if ($item.manufacturer) { $item.manufacturer } else { $item.Manufacturer }
                }
                else {
                    $token['manufacturer'] = 'Yubico'
                }
                
                if ($item.PSObject.Properties.Name -contains 'model' -or 
                    $item.PSObject.Properties.Name -contains 'Model') {
                    $token['model'] = if ($item.model) { $item.model } else { $item.Model }
                }
                else {
                    $token['model'] = 'YubiKey'
                }
                
                if ($item.PSObject.Properties.Name -contains 'displayName' -or 
                    $item.PSObject.Properties.Name -contains 'DisplayName') {
                    $token['displayName'] = if ($item.displayName) { $item.displayName } else { $item.DisplayName }
                }
                
                if ($item.PSObject.Properties.Name -contains 'timeIntervalInSeconds' -or 
                    $item.PSObject.Properties.Name -contains 'TimeInterval') {
                    $token['timeIntervalInSeconds'] = if ($item.timeIntervalInSeconds) { [int]$item.timeIntervalInSeconds } else { [int]$item.TimeInterval }
                }
                else {
                    $token['timeIntervalInSeconds'] = 30
                }
                
                if ($item.PSObject.Properties.Name -contains 'hashFunction' -or 
                    $item.PSObject.Properties.Name -contains 'HashFunction') {
                    $token['hashFunction'] = if ($item.hashFunction) { $item.hashFunction } else { $item.HashFunction }
                }
                else {
                    $token['hashFunction'] = 'hmacsha1'
                }
                
                # Secret format
                if ($item.PSObject.Properties.Name -contains 'secretFormat' -or 
                    $item.PSObject.Properties.Name -contains 'SecretFormat') {
                    $token['secretFormat'] = if ($item.secretFormat) { $item.secretFormat } else { $item.SecretFormat }
                }
                
                # Activate after assigning (needs the secret, which Graph never returns)
                $activateValue = Get-OATHItemValue $item 'activate'
                if ($activateValue -and "$activateValue" -notin 'false', '0', 'no') {
                    $token['activate'] = $true
                }

                # User assignment
                if ($ProcessUserAssignments) {
                    $userId = $null
                    
                    if ($item.PSObject.Properties.Name -contains 'assignTo') {
                        if ($item.assignTo -and $item.assignTo.id) {
                            $userId = $item.assignTo.id
                        }
                        else {
                            Write-Warning "Token $($token.serialNumber): assignTo property has invalid format"
                        }
                    }
                    elseif ($item.PSObject.Properties.Name -contains 'AssignTo') {
                        if ($item.AssignTo -and $item.AssignTo.id) {
                            $userId = $item.AssignTo.id
                        }
                        else {
                            Write-Warning "Token $($token.serialNumber): AssignTo property has invalid format"
                        }
                    }
                    elseif ($item.PSObject.Properties.Name -contains 'userId' -or 
                           $item.PSObject.Properties.Name -contains 'UserId') {
                        $userId = if ($item.userId) { $item.userId } else { $item.UserId }
                    }
                    # Handle export format
                    elseif ($isExportFormat -and 
                           $item.PSObject.Properties.Name -contains 'AssignedToUpn' -and 
                           -not [string]::IsNullOrWhiteSpace($item.AssignedToUpn)) {
                        $userId = $item.AssignedToUpn
                    }
                    
                    # If userId is not empty, try to resolve it
                    if (-not [string]::IsNullOrWhiteSpace($userId)) {
                        # Check if it's not already a GUID
                        if (-not ($userId -match '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')) {
                            try {
                                # Resolve UPN to user ID
                                $resolvedUser = Get-MgUserByIdentifier -Identifier $userId
                                if ($resolvedUser) {
                                    Write-Verbose "Resolved user identifier '$userId' to ID: $($resolvedUser.id)"
                                    $userId = $resolvedUser.id
                                }
                                else {
                                    Write-Warning "Token $($token.serialNumber): Could not resolve user: $userId"
                                    $userId = $null
                                }
                            }
                            catch {
                                Write-Warning "Error resolving user $userId`: $_"
                                $userId = $null
                            }
                        }
                        
                        # Add the resolved user ID to the token
                        if (-not [string]::IsNullOrWhiteSpace($userId)) {
                            $token['assignTo'] = @{ id = $userId }
                        }
                    }
                }
                
                $tokens.Add($token)
                $counter++
            }
            
            return $tokens
        }
        
        # Function to validate JSON schema
        function Test-JsonSchema {
            param(
                [Parameter(Mandatory = $true)]
                [object]$JsonData,
                
                [Parameter(Mandatory = $true)]
                [ValidateSet('Inventory', 'UserAssignments', 'Mixed')]
                [string]$SchemaType
            )
            
            try {
                switch ($SchemaType) {
                    'Inventory' {
                        # Check for inventory array
                        if (-not ($JsonData.PSObject.Properties.Name -contains 'inventory')) {
                            Write-Error "JSON does not contain an 'inventory' array property."
                            return $false
                        }
                        
                        if ($JsonData.inventory -isnot [array]) {
                            Write-Error "The 'inventory' property is not an array."
                            return $false
                        }
                        
                        return $true
                    }
                    'UserAssignments' {
                        # Check for either inventory with assignTo or assignments array
                        $hasInventory = $JsonData.PSObject.Properties.Name -contains 'inventory' -and 
                                      $JsonData.inventory -is [array]
                        
                        $hasAssignments = $JsonData.PSObject.Properties.Name -contains 'assignments' -and 
                                        $JsonData.assignments -is [array]
                        
                        if (-not ($hasInventory -or $hasAssignments)) {
                            Write-Error "JSON must contain either an 'inventory' array with 'assignTo' properties or an 'assignments' array."
                            return $false
                        }
                        
                        return $true
                    }
                    'Mixed' {
                        # Most flexible schema - allow any valid combination
                        if ($JsonData.PSObject.Properties.Name -contains 'inventory' -and $JsonData.inventory -is [array]) {
                            return $true
                        }
                        elseif ($JsonData.PSObject.Properties.Name -contains 'assignments' -and $JsonData.assignments -is [array]) {
                            return $true
                        }
                        else {
                            Write-Error "JSON must contain either an 'inventory' array (which may include 'assignTo' properties) or an 'assignments' array."
                            return $false
                        }
                    }
                    default {
                        Write-Error "Unsupported schema type: $SchemaType"
                        return $false
                    }
                }
            }
            catch {
                Write-Error "Error validating JSON schema: $_"
                return $false
            }
        }

        function Import-TokenInventory {
            # Adds tokens, then assigns or assigns-and-activates the ones that ask for it
            param(
                [Parameter(Mandatory = $true)][object[]]$Tokens,
                [bool]$AssignToUsers = $true
            )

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
                        $secret = "$($token.secretKey)" -replace '\s', ''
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
                    elseif (Set-OATHTokenUser -TokenId $addedToken.id -UserId $userId -Force -ErrorAction SilentlyContinue) {
                        $assigned++
                    }
                    else {
                        Write-Warning "Token $($token.serialNumber) was added but could not be assigned to $userId."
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
                if (-not ($Force -or $PSCmdlet.ShouldProcess($assignment.tokenId, "Assign to user $($assignment.userId)"))) {
                    continue
                }
                if (Set-OATHTokenUser -TokenId $assignment.tokenId -UserId $assignment.userId -Force -ErrorAction SilentlyContinue) {
                    $done++
                }
                else {
                    Write-Warning "Could not assign token $($assignment.tokenId) to $($assignment.userId)."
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
            elseif ($InputObject.PSObject.Properties.Name -contains 'inventory' -or $InputObject.PSObject.Properties.Name -contains 'assignments') {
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
                if ($SchemaType -eq 'UserAssignments' -and $inputData.PSObject.Properties.Name -contains 'assignments') {
                    # Assignments for existing tokens take priority for this schema
                    $processInventory = $false
                    $processAssignments = $true
                }
                elseif ($SchemaType -eq 'Inventory') {
                    $processAssignments = $false
                }

                if ($processInventory -and $inputData.PSObject.Properties.Name -contains 'inventory') {
                    $tokens = ConvertTo-TokenObjects -InputData @($inputData.inventory) -ProcessUserAssignments $AssignToUsers
                }
                if ($processAssignments -and $inputData.PSObject.Properties.Name -contains 'assignments') {
                    $assignments = @($inputData.assignments)
                }
            }

            $addedTokens = @()
            if ($null -ne $tokens) {
                if ($tokens.Count -eq 0) {
                    Write-Warning "No valid tokens found to import."
                }
                elseif ($Force -or $PSCmdlet.ShouldProcess("$($tokens.Count) tokens", "Import")) {
                    $addedTokens = @(Import-TokenInventory -Tokens $tokens -AssignToUsers $AssignToUsers)
                }
                else {
                    Write-Warning "Import canceled by user."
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