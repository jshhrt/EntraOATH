# Pause until a key is pressed (module-level so tests can mock it)
function Wait-OATHMenuKey {
    Write-Host "Press any key to continue..." -ForegroundColor Yellow
    [void][System.Console]::ReadKey($true)
}

<#
.SYNOPSIS
    Displays the main OATH token management menu
.DESCRIPTION
    Presents a text-based menu interface for managing OATH tokens in Microsoft Entra ID.
    Provides options for listing, adding, removing, and managing tokens.
.PARAMETER DefaultAction
    The default action to perform if no menu selection is made. Valid values are Main, Get, Add, Remove.
.PARAMETER NonInteractive
    Run in non-interactive mode. Requires DefaultAction to be specified.
.EXAMPLE
    Show-OATHTokenMenu
    
    Displays the main menu and waits for user input.
.EXAMPLE
    Show-OATHTokenMenu -DefaultAction Get
    
    Opens the Get OATH menu directly.
.NOTES
    Requires Microsoft.Graph.Authentication and these permissions:
    - Policy.ReadWrite.AuthenticationMethod
    - UserAuthenticationMethod.ReadWrite.All (assigning and activating)
    - User.Read.All (user lookup)
#>

function Show-OATHTokenMenu {
    [CmdletBinding()]
    param(
        [Parameter()]
        [ValidateSet('Main', 'Get', 'Add', 'Remove')]
        [string]$DefaultAction = 'Main',
        
        [Parameter()]
        [switch]$NonInteractive
    )
    
    begin {
        $skipProcessing = -not (Test-MgConnection)
        if ($skipProcessing) { return }
        
        # Set console colors
        $script:headerColor = [System.ConsoleColor]::Cyan
        $script:promptColor = [System.ConsoleColor]::Yellow
        $script:successColor = [System.ConsoleColor]::Green
        $script:errorColor = [System.ConsoleColor]::Red
    }
    
    process {
        # Skip all processing if the connection check failed
        if ($skipProcessing) {
            return $null
        }
        # Prompt for a token ID or serial number and return parameters to splat into
        # Set-OATHTokenUser / Set-OATHTokenActive. Returns $null if nothing was entered.
        function Read-TokenIdentifier {
            param([string]$Prompt = "Enter token ID or serial number")

            $tokenInput = "$(Read-Host $Prompt)".Trim()
            if (-not $tokenInput) {
                Write-Host "No token ID or serial number entered." -ForegroundColor $errorColor
                return $null
            }

            # Treat input as a token ID only if it's a GUID. Serial numbers can contain hyphens, but
            # Entra limits them to 32 characters, so a hyphenated GUID (36) is never a serial number.
            if (Test-OATHTokenId -TokenId $tokenInput -WarningAction SilentlyContinue) {
                return @{ TokenId = $tokenInput }
            }
            return @{ SerialNumber = $tokenInput }
        }

        # Prompt until the answer is one of the allowed values (case-insensitive) or blank for the default.
        # Returns the allowed value as written in -Allowed.
        function Read-MenuChoice {
            param([string]$Prompt, [string[]]$Allowed, [string]$Default, [string]$DefaultLabel)

            if (-not $DefaultLabel) { $DefaultLabel = $Default }
            while ($true) {
                $answer = "$(Read-Host "$Prompt ($($Allowed -join ', '); blank for $DefaultLabel)")".Trim()
                if (-not $answer) { return $Default }
                $match = $Allowed | Where-Object { $_ -eq $answer } | Select-Object -First 1
                if ($match) { return $match }
                Write-Host "'$answer' isn't valid. Enter one of: $($Allowed -join ', ')." -ForegroundColor $errorColor
            }
        }

        # Prompt for a user ID or UPN. Returns $null if nothing was entered.
        function Read-UserIdentifier {
            $userInput = "$(Read-Host 'Enter user ID or UPN')".Trim()
            if (-not $userInput) {
                Write-Host "No user ID or UPN entered." -ForegroundColor $errorColor
                return $null
            }
            return $userInput
        }

        # Print one failure line, using the last error the cmdlet reported
        function Write-OperationFailure {
            param([string]$Message, $ErrorList)

            $detail = if ($ErrorList -and $ErrorList.Count -gt 0) { ": $($ErrorList[-1])" } else { "." }
            Write-Host "$Message$detail" -ForegroundColor $errorColor
        }


        # Show the outcome of Set-OATHTokenActive, which always returns a result object
        # (Success = $false on failure), so the object itself can't be tested for truth
        function Write-ActivationResult {
            param($Result, [string]$SuccessMessage)

            if ($Result -and $Result.Success) {
                if ($Result.AlreadyActivated) {
                    Write-Host "Token was already activated." -ForegroundColor $promptColor
                } else {
                    Write-Host $SuccessMessage -ForegroundColor $successColor
                }
            } else {
                $reason = if ($Result -and $Result.Reason) { ": $($Result.Reason)" } else { "." }
                Write-Host "Failed to activate token$reason" -ForegroundColor $errorColor
            }
        }

        # Main menu function
        function Show-MainMenu {
            Clear-Host
            Write-Host "===== OATH Token Management =====" -ForegroundColor $headerColor
            Write-Host "1) Get OATH" -ForegroundColor $promptColor
            Write-Host "2) Add OATH" -ForegroundColor $promptColor
            Write-Host "3) Remove OATH" -ForegroundColor $promptColor
            Write-Host "0) Exit" -ForegroundColor $promptColor
            Write-Host ""
            
            $choice = Read-Host "Enter your choice"
            switch ($choice) {
                "1" { Show-GetMenu }
                "2" { Show-AddMenu }
                "3" { Show-RemoveMenu }
                "0" { return }
                default { 
                    Write-Host "Invalid option. Please try again." -ForegroundColor $errorColor
                    Start-Sleep -Seconds 2
                    Show-MainMenu
                }
            }
        }
        
        # Get OATH menu
        function Show-GetMenu {
            Clear-Host
            Write-Host "===== Get OATH Menu =====" -ForegroundColor $headerColor
            Write-Host "1) List All" -ForegroundColor $promptColor
            Write-Host "2) List Available" -ForegroundColor $promptColor
            Write-Host "3) List Activated" -ForegroundColor $promptColor
            Write-Host "4) Export to CSV" -ForegroundColor $promptColor
            Write-Host "5) Find by Serial Number" -ForegroundColor $promptColor
            Write-Host "6) Find by User ID/UPN" -ForegroundColor $promptColor
            Write-Host "7) List Failed Activations" -ForegroundColor $promptColor
            Write-Host "0) Return to main menu" -ForegroundColor $promptColor
            Write-Host ""
            
            $choice = Read-Host "Enter your choice"
            switch ($choice) {
                "1" { 
                    Write-Host "Getting all tokens..." -ForegroundColor $headerColor
                    $tokens = Get-OATHToken
                    Write-Host "Found $($tokens.Count) tokens." -ForegroundColor $successColor
                    $tokens | Format-Table -AutoSize
                    Wait-OATHMenuKey
                    Show-GetMenu
                }
                "2" { 
                    Write-Host "Getting available tokens..." -ForegroundColor $headerColor
                    $tokens = Get-OATHToken -AvailableOnly
                    Write-Host "Found $($tokens.Count) available tokens." -ForegroundColor $successColor
                    $tokens | Format-Table -AutoSize
                    Wait-OATHMenuKey
                    Show-GetMenu
                }
                "3" { 
                    Write-Host "Getting activated tokens..." -ForegroundColor $headerColor
                    $tokens = Get-OATHToken -ActivatedOnly
                    Write-Host "Found $($tokens.Count) activated tokens." -ForegroundColor $successColor
                    $tokens | Format-Table -AutoSize
                    Wait-OATHMenuKey
                    Show-GetMenu
                }
                "4" {
                    $csvPath = Read-Host "Enter CSV file path (press Enter for default)"
                    if ([string]::IsNullOrWhiteSpace($csvPath)) {
                        $timestamp = Get-Date -Format 'yyyyMMdd_HHmmss'
                        $csvPath = Join-Path -Path $PWD -ChildPath "OATHTokens_$timestamp.csv"
                    }
                    
                    Write-Host "Exporting tokens to: $csvPath" -ForegroundColor $headerColor
                    $result = Export-OATHToken -FilePath $csvPath
                    if ($result) {
                        Write-Host "Tokens exported successfully." -ForegroundColor $successColor
                    } else {
                        Write-Host "Failed to export tokens." -ForegroundColor $errorColor
                    }
                    
                    Wait-OATHMenuKey
                    Show-GetMenu
                }
                "5" {
                    $serialNumber = Read-Host "Enter token serial number (can include wildcards)"
                    Write-Host "Searching for tokens with serial number: $serialNumber" -ForegroundColor $headerColor
                    $tokens = Get-OATHToken -SerialNumber $serialNumber
                    Write-Host "Found $($tokens.Count) matching tokens." -ForegroundColor $successColor
                    $tokens | Format-Table -AutoSize
                    Wait-OATHMenuKey
                    Show-GetMenu
                }
                "6" {
                    $userId = Read-UserIdentifier
                    if ($userId) {
                        Write-Host "Searching for tokens assigned to: $userId" -ForegroundColor $headerColor
                        $tokens = @(Get-OATHToken -UserId $userId -ErrorAction SilentlyContinue -ErrorVariable opErr)
                        if ($opErr) {
                            Write-OperationFailure -Message "Failed to get tokens" -ErrorList $opErr
                        } else {
                            Write-Host "Found $($tokens.Count) tokens assigned to this user." -ForegroundColor $successColor
                            $tokens | Format-Table -AutoSize
                        }
                    }
                    Wait-OATHMenuKey
                    Show-GetMenu
                }
                "7" {
                    Write-Host "Getting tokens whose activation failed..." -ForegroundColor $headerColor
                    $tokens = @(Get-OATHToken -FailedActivationOnly)
                    Write-Host "Found $($tokens.Count) tokens with a failed activation." -ForegroundColor $successColor
                    $tokens | Format-Table -AutoSize
                    Wait-OATHMenuKey
                    Show-GetMenu
                }
                "0" { Show-MainMenu }
                default { 
                    Write-Host "Invalid option. Please try again." -ForegroundColor $errorColor
                    Start-Sleep -Seconds 2
                    Show-GetMenu
                }
            }
        }
        
        # Add OATH menu
        function Show-AddMenu {
            Clear-Host
            Write-Host "===== Add OATH Menu =====" -ForegroundColor $headerColor
            Write-Host "1) Add OATH Token" -ForegroundColor $promptColor
            Write-Host "2) Assign OATH User" -ForegroundColor $promptColor
            Write-Host "3) Activate OATH Token" -ForegroundColor $promptColor
            Write-Host "4) Bulk Import OATH Tokens" -ForegroundColor $promptColor
            Write-Host "5) Activate with TOTP" -ForegroundColor $promptColor
            Write-Host "6) Deactivate OATH Token" -ForegroundColor $promptColor
            Write-Host "0) Return to main menu" -ForegroundColor $promptColor
            Write-Host ""
            
            $choice = Read-Host "Enter your choice"
            switch ($choice) {
                "1" { 
                    # Add token with optional user assignment
                    $serialNumber = Read-Host "Enter token serial number"
                    $secretKey = Read-Host "Enter secret key"
                    $secretFormat = Read-MenuChoice -Prompt "Enter secret format" -Allowed 'Base32', 'Hex', 'Text' -Default '' -DefaultLabel 'auto-detect'
                    $timeInterval = Read-MenuChoice -Prompt "Enter time interval in seconds" -Allowed '30', '60' -Default '30'
                    $hashFunction = Read-MenuChoice -Prompt "Enter hash function" -Allowed 'hmacsha1', 'hmacsha256' -Default 'hmacsha1'
                    $userId = "$(Read-Host "Enter user ID or UPN (optional, leave blank for no assignment)")".Trim()
                    
                    Write-Host "Adding token with serial number: $serialNumber" -ForegroundColor $headerColor
                    
                    $params = @{
                        SerialNumber          = $serialNumber
                        SecretKey             = $secretKey
                        TimeIntervalInSeconds = [int]$timeInterval
                        HashFunction          = $hashFunction
                    }
                    
                    # Blank format means auto-detect, as in Add-OATHToken
                    if ($secretFormat) { $params['SecretFormat'] = $secretFormat }

                    # Only include UserId if it was provided
                    if (-not [string]::IsNullOrWhiteSpace($userId)) {
                        $params['UserId'] = $userId
                        Write-Host "Token will be assigned to: $userId" -ForegroundColor $headerColor
                    }
                    
                    $opErr = $null
                    try {
                        $result = Add-OATHToken @params -ErrorAction SilentlyContinue -ErrorVariable opErr
                    } catch {
                        $result = $null
                        $opErr = @($_)
                    }
                    
                    if ($result) {
                        if ([string]::IsNullOrWhiteSpace($userId)) {
                            Write-Host "Token added successfully." -ForegroundColor $successColor
                        } else {
                            # Check if the token has the assignedTo property set
                            if ($result.assignedTo -or $result.userId) {
                                Write-Host "Token added and assigned successfully." -ForegroundColor $successColor
                            } else {
                                Write-Host "Token added but assignment may have failed." -ForegroundColor $errorColor
                            }
                        }
                    } else {
                        Write-OperationFailure -Message "Failed to add token" -ErrorList $opErr
                    }
                    
                    Wait-OATHMenuKey
                    Show-AddMenu
                }
                "2" {
                    # Assign existing token to user
                    try {
                        $tokenParam = Read-TokenIdentifier
                        $userId = if ($tokenParam) { Read-UserIdentifier }
                        if ($tokenParam -and $userId) {
                            Write-Host "Assigning token to user..." -ForegroundColor $headerColor
                            $result = Set-OATHTokenUser @tokenParam -UserId $userId -ErrorAction SilentlyContinue -ErrorVariable opErr

                            if ($result) {
                                Write-Host "Token assigned successfully." -ForegroundColor $successColor
                            } else {
                                Write-OperationFailure -Message "Failed to assign token" -ErrorList $opErr
                            }
                        }
                    } catch {
                        Write-Host "Failed to assign token: $_" -ForegroundColor $errorColor
                    }
                    
                    Wait-OATHMenuKey
                    Show-AddMenu
                }
                "3" {
                    # Activate token with verification code
                    try {
                        $tokenParam = Read-TokenIdentifier
                        $userId = if ($tokenParam) { Read-UserIdentifier }
                        if ($tokenParam -and $userId) {
                            $verificationCode = "$(Read-Host "Enter verification code")".Trim()

                            Write-Host "Activating token..." -ForegroundColor $headerColor
                            # The result object carries the failure reason, so don't also print the error record
                            $result = Set-OATHTokenActive @tokenParam -UserId $userId -VerificationCode $verificationCode -ErrorAction SilentlyContinue
                            Write-ActivationResult -Result $result -SuccessMessage "Token activated successfully."
                        }
                    } catch {
                        Write-Host "Failed to activate token: $_" -ForegroundColor $errorColor
                    }
                    
                    Wait-OATHMenuKey
                    Show-AddMenu
                }
                "4" {
                    # Bulk import tokens (can include both unassigned and assigned tokens)
                    $jsonPath = Read-Host "Enter JSON file path (press Enter for default tokens.json)"
                    
                    if ([string]::IsNullOrWhiteSpace($jsonPath)) {
                        $jsonPath = Join-Path -Path $PWD -ChildPath "tokens.json"
                    }
                    
                    if (-not (Test-Path -Path $jsonPath)) {
                        Write-Host "File not found: $jsonPath" -ForegroundColor $errorColor
                    } else {
                        Write-Host "Importing tokens from: $jsonPath" -ForegroundColor $headerColor
                        
                        # Ask if tokens should be assigned to users if they have assignTo properties
                        $assignToUsers = $true # Default is now true
                        $assignPrompt = Read-Host "Skip user assignments? (Y/N, default: N)"
                        if (-not [string]::IsNullOrWhiteSpace($assignPrompt) -and $assignPrompt.ToUpper() -eq 'Y') {
                            $assignToUsers = $false
                        }
                        
                        $result = Import-OATHToken -FilePath $jsonPath -Format JSON -AssignToUsers:$assignToUsers
                        
                        if ($result) {
                            Write-Host "Tokens imported successfully." -ForegroundColor $successColor
                        } else {
                            Write-Host "Failed to import tokens." -ForegroundColor $errorColor
                        }
                    }
                    
                    Wait-OATHMenuKey
                    Show-AddMenu
                }
                "5" {
                    # Activate token with TOTP
                    try {
                        $tokenParam = Read-TokenIdentifier
                        $userId = if ($tokenParam) { Read-UserIdentifier }
                        if ($tokenParam -and $userId) {
                            $secret = Read-Host "Enter token secret"
                            $secretFormat = Read-MenuChoice -Prompt "Enter secret format" -Allowed 'Base32', 'Hex', 'Text' -Default '' -DefaultLabel 'auto-detect'

                            Write-Host "Activating token with generated TOTP code..." -ForegroundColor $headerColor
                            $formatParam = if ($secretFormat) { @{ SecretFormat = $secretFormat } } else { @{} }
                            $result = Set-OATHTokenActive @tokenParam @formatParam -UserId $userId -Secret $secret -ErrorAction SilentlyContinue
                            Write-ActivationResult -Result $result -SuccessMessage "Token activated successfully with generated TOTP code."
                        }
                    } catch {
                        Write-Host "Failed to activate token: $_" -ForegroundColor $errorColor
                    }
                    
                    Wait-OATHMenuKey
                    Show-AddMenu
                }
                "6" {
                    # Deactivate token (stays assigned)
                    try {
                        $tokenParam = Read-TokenIdentifier -Prompt "Enter token ID or serial number to deactivate"
                        if ($tokenParam) {
                            Write-Host "Deactivating token..." -ForegroundColor $headerColor
                            $result = Disable-OATHToken @tokenParam -ErrorAction SilentlyContinue
                            if ($result.Success -and $result.AlreadyInactive) {
                                Write-Host "Token was not activated." -ForegroundColor $promptColor
                            } elseif ($result.Success) {
                                Write-Host "Token deactivated. It is still assigned to $($result.UserName)." -ForegroundColor $successColor
                            } else {
                                Write-Host "Failed to deactivate token: $($result.Reason)" -ForegroundColor $errorColor
                            }
                        }
                    } catch {
                        Write-Host "Failed to deactivate token: $_" -ForegroundColor $errorColor
                    }

                    Wait-OATHMenuKey
                    Show-AddMenu
                }
                "0" { Show-MainMenu }
                default { 
                    Write-Host "Invalid option. Please try again." -ForegroundColor $errorColor
                    Start-Sleep -Seconds 2
                    Show-AddMenu
                }
            }
        }
        
        # Remove OATH menu
        function Show-RemoveMenu {
            Clear-Host
            Write-Host "===== Remove OATH Menu =====" -ForegroundColor $headerColor
            Write-Host "1) Remove OATH" -ForegroundColor $promptColor
            Write-Host "2) Bulk Remove OATH" -ForegroundColor $promptColor
            Write-Host "3) Unassign OATH token" -ForegroundColor $promptColor
            Write-Host "0) Return to main menu" -ForegroundColor $promptColor
            Write-Host ""
            
            $choice = Read-Host "Enter your choice"
            switch ($choice) {
                "1" { 
                    # Remove single token
                    try {
                        $tokenParam = Read-TokenIdentifier
                        if ($tokenParam) {
                            $removeParams = @{}
                            $token = Resolve-OATHToken @tokenParam
                            $proceed = $true
                            if ($token.AssignedToId) {
                                $answer = Read-Host "Token is assigned to $($token.AssignedToName). Unassign it and remove it? (Y/N, default: N)"
                                if ("$answer".Trim().ToUpper() -eq 'Y') {
                                    # Already confirmed, so don't prompt a second time
                                    $removeParams['UnassignFirst'] = $true
                                    $removeParams['Force'] = $true
                                } else {
                                    $proceed = $false
                                    Write-Host "Token not removed." -ForegroundColor $promptColor
                                }
                            }

                            if ($proceed) {
                                Write-Host "Removing token..." -ForegroundColor $headerColor
                                $result = Remove-OATHToken -TokenId $token.Id @removeParams -ErrorAction SilentlyContinue -ErrorVariable opErr
                                if ($result) {
                                    Write-Host "Token removed successfully." -ForegroundColor $successColor
                                } else {
                                    Write-OperationFailure -Message "Failed to remove token" -ErrorList $opErr
                                }
                            }
                        }
                    } catch {
                        Write-Host "Failed to remove token: $_" -ForegroundColor $errorColor
                    }
                    
                    Wait-OATHMenuKey
                    Show-RemoveMenu
                }
                "2" {
                    # Bulk remove tokens
                    $jsonPath = Read-Host "Enter JSON file path with token IDs to remove (press Enter for default tokens_remove.json)"
                    
                    if ([string]::IsNullOrWhiteSpace($jsonPath)) {
                        $jsonPath = Join-Path -Path $PWD -ChildPath "tokens_remove.json"
                    }
                    
                    if (-not (Test-Path -Path $jsonPath)) {
                        Write-Host "File not found: $jsonPath" -ForegroundColor $errorColor
                    } else {
                        try {
                            $jsonContent = Get-Content -Path $jsonPath -Raw | ConvertFrom-Json
                            
                            if (-not $jsonContent.remove -or $jsonContent.remove.Count -eq 0) {
                                Write-Host "No token IDs found in the file. Expected 'remove' array property." -ForegroundColor $errorColor
                            } else {
                                $tokenIds = $jsonContent.remove
                                Write-Host "Removing $($tokenIds.Count) tokens..." -ForegroundColor $headerColor
                                
                                $removedCount = 0
                                $failedCount = 0
                                
                                foreach ($tokenId in $tokenIds) {
                                    $result = Remove-OATHToken -TokenId $tokenId -Force -ErrorAction SilentlyContinue -ErrorVariable opErr
                                    if (-not $result -and $opErr) {
                                        Write-Host "  $tokenId`: $($opErr[-1])" -ForegroundColor $errorColor
                                    }
                                    if ($result) {
                                        $removedCount++
                                    } else {
                                        $failedCount++
                                    }
                                }
                                
                                Write-Host "Bulk removal completed: $removedCount removed, $failedCount failed." -ForegroundColor $successColor
                            }
                        } catch {
                            Write-Host "Error processing JSON file: $_" -ForegroundColor $errorColor
                        }
                    }
                    
                    Wait-OATHMenuKey
                    Show-RemoveMenu
                }
                "3" {
                    # Unassign token
                    try {
                        $tokenParam = Read-TokenIdentifier -Prompt "Enter token ID or serial number to unassign"
                        if ($tokenParam) {
                            Write-Host "Unassigning token..." -ForegroundColor $headerColor
                            $result = Set-OATHTokenUser @tokenParam -Unassign -ErrorAction SilentlyContinue -ErrorVariable opErr

                            if ($result) {
                                Write-Host "Token unassigned successfully." -ForegroundColor $successColor
                            } else {
                                Write-OperationFailure -Message "Failed to unassign token" -ErrorList $opErr
                            }
                        }
                    } catch {
                        Write-Host "Failed to unassign token: $_" -ForegroundColor $errorColor
                    }
                    
                    Wait-OATHMenuKey
                    Show-RemoveMenu
                }
                "0" { Show-MainMenu }
                default { 
                    Write-Host "Invalid option. Please try again." -ForegroundColor $errorColor
                    Start-Sleep -Seconds 2
                    Show-RemoveMenu
                }
            }
        }
        
        # Start with the specified menu or the main menu by default
        switch ($DefaultAction) {
            'Get' { Show-GetMenu }
            'Add' { Show-AddMenu }
            'Remove' { Show-RemoveMenu }
            default { Show-MainMenu }
        }
    }
}

# Add alias for backward compatibility - only if it doesn't already exist
if (-not (Get-Alias -Name 'Show-HardwareOathTokenMenu' -ErrorAction SilentlyContinue)) {
    New-Alias -Name 'Show-HardwareOathTokenMenu' -Value 'Show-OATHTokenMenu'
}
