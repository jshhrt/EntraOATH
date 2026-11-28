<#
.SYNOPSIS
    Assigns or unassigns OATH hardware tokens to users in Microsoft Entra ID
.DESCRIPTION
    Assigns an OATH hardware token to a user, or unassigns it from a user,
    in Microsoft Entra ID via the Microsoft Graph API.

    Assigning does not activate the token. Use Set-OATHTokenActive to activate it (which can also
    assign and activate in one step).
.PARAMETER TokenId
    The ID of the token to assign
.PARAMETER SerialNumber
    The serial number of the token. Must match exactly, including case.
.PARAMETER UserId
    The object ID or user principal name of the user to assign the token to
.PARAMETER Unassign
    Unassign the token from its current user instead of assigning it
.PARAMETER Force
    Suppress confirmation prompts
.PARAMETER ApiVersion
    The Microsoft Graph API version to use. Defaults to 'beta' (hardware OATH is not in v1.0).
.EXAMPLE
    Set-OATHTokenUser -TokenId "00000000-0000-0000-0000-000000000000" -UserId "user@contoso.com"

    Assigns the specified token to the user with the given UPN
.EXAMPLE
    Set-OATHTokenUser -SerialNumber "12345678" -UserId "00000000-0000-0000-0000-000000000000"

    Assigns the token with the specified serial number to the user with the given ID
.EXAMPLE
    Set-OATHTokenUser -TokenId "00000000-0000-0000-0000-000000000000" -Unassign

    Unassigns the specified token from its current user. The token returns to the inventory.
.NOTES
    Requires Microsoft.Graph.Authentication and these permissions:
    - Policy.ReadWrite.AuthenticationMethod (token lookup)
    - UserAuthenticationMethod.ReadWrite.All (assign/unassign)
    - User.Read.All (user lookup)
    Delegated sign-in also needs the Authentication Administrator role (Privileged Authentication
    Administrator when the target user is an admin). A user can have at most 5 OATH methods.

    Returns $true on success. On failure it writes one error and returns $false; with
    -ErrorAction Stop the error is thrown instead.
#>

function Set-OATHTokenUser {
    [CmdletBinding(DefaultParameterSetName = 'AssignById', SupportsShouldProcess = $true)]
    [OutputType([bool])]
    param(
        [Parameter(ParameterSetName = 'AssignById', Mandatory = $true, Position = 0, ValueFromPipelineByPropertyName = $true)]
        [Parameter(ParameterSetName = 'UnassignById', Mandatory = $true, Position = 0, ValueFromPipelineByPropertyName = $true)]
        [Alias('Id')]
        [string]$TokenId,

        [Parameter(ParameterSetName = 'AssignBySerial', Mandatory = $true)]
        [Parameter(ParameterSetName = 'UnassignBySerial', Mandatory = $true)]
        [string]$SerialNumber,

        [Parameter(ParameterSetName = 'AssignById', Mandatory = $true, Position = 1)]
        [Parameter(ParameterSetName = 'AssignBySerial', Mandatory = $true, Position = 1)]
        [string]$UserId,

        [Parameter(ParameterSetName = 'UnassignById', Mandatory = $true)]
        [Parameter(ParameterSetName = 'UnassignBySerial', Mandatory = $true)]
        [switch]$Unassign,

        [Parameter()]
        [string]$ApiVersion = 'beta',

        [Parameter()]
        [switch]$Force
    )

    begin {
        # -Force only skips the prompt; -WhatIf still previews without changing anything
        if ($Force -and -not $PSBoundParameters.ContainsKey('Confirm')) { $ConfirmPreference = 'None' }
        $skipProcessing = -not (Test-MgConnection)
    }

    process {
        if ($skipProcessing) {
            return $false
        }

        try {
            $lookup = if ($PSCmdlet.ParameterSetName -like '*ById') { @{ TokenId = $TokenId } } else { @{ SerialNumber = $SerialNumber } }
            $token = Resolve-OATHToken @lookup -ApiVersion $ApiVersion
            $TokenId = $token.Id

            $displayName = if ($token.DisplayName) { $token.DisplayName } else { $token.Id }
            $serialDisplay = if ($token.SerialNumber) { " (S/N: $($token.SerialNumber))" } else { "" }

            if ($Unassign) {
                if (-not $token.AssignedToId) {
                    Write-Warning "Token $displayName$serialDisplay is not assigned to any user. No action needed."
                    return $true
                }

                $assignedToName = if ($token.AssignedToName) { $token.AssignedToName } else { $token.AssignedToId }

                if (-not $PSCmdlet.ShouldProcess("Token $displayName$serialDisplay from user $assignedToName", "Unassign")) {
                    if (-not $WhatIfPreference) { Write-Warning "Unassignment canceled by user." }
                    return $false
                }

                $uri = "$(Get-OATHUserMethodsUri -UserId $token.AssignedToId -ApiVersion $ApiVersion)/$TokenId"
                try {
                    Invoke-MgGraphWithErrorHandling -Method DELETE -Uri $uri | Out-Null
                }
                catch {
                    throw "Failed to unassign token $displayName$serialDisplay`: $(Get-OATHGraphErrorMessage -ErrorRecord $_)"
                }

                Write-Host "Successfully unassigned token $displayName$serialDisplay from user $assignedToName" -ForegroundColor Green
                return $true
            }

            $user = Get-MgUserByIdentifier -Identifier $UserId -ApiVersion $ApiVersion
            $userName = if ($user.displayName) { $user.displayName } else { $user.userPrincipalName }

            if ($token.AssignedToId) {
                if ($token.AssignedToId -eq $user.id) {
                    Write-Host "Token $displayName$serialDisplay is already assigned to user $userName." -ForegroundColor Yellow
                    return $true
                }
                $assignedToName = if ($token.AssignedToName) { $token.AssignedToName } else { "Unknown User" }
                throw "Token $displayName$serialDisplay is already assigned to user $assignedToName ($($token.AssignedToId)). Unassign it first."
            }

            if (-not $PSCmdlet.ShouldProcess("Token $displayName$serialDisplay", "Assign to user $userName")) {
                if (-not $WhatIfPreference) { Write-Warning "Assignment canceled by user." }
                return $false
            }

            $body = @{ device = @{ id = $TokenId } }
            $response = $null
            try {
                $response = Invoke-MgGraphWithErrorHandling -Method POST -Uri (Get-OATHUserMethodsUri -UserId $user.id -ApiVersion $ApiVersion) -Body $body
            }
            catch {
                $failure = $_
                # The SDK re-sends a POST after a timeout, so an assignment that worked can come back as
                # an error. If the token is now assigned to this user, it worked.
                $now = $null
                try { $now = Resolve-OATHToken -TokenId $TokenId -ApiVersion $ApiVersion } catch { Write-Verbose "Re-check of token $TokenId failed: $_" }
                if (-not ($now -and $now.AssignedToId -eq $user.id)) {
                    throw "Failed to assign token $displayName$serialDisplay to user $userName`: $(Get-OATHGraphErrorMessage -ErrorRecord $failure)"
                }
                Write-Verbose "Graph reported an error ($(Get-OATHGraphErrorMessage -ErrorRecord $failure)), but the token is assigned to the user."
                $response = @{ device = @{ status = $now.Status } }
            }

            $newStatus = $response.device.status
            Write-Host "Assigned token $displayName$serialDisplay to user $userName ($($user.id))$(if ($newStatus) { ". Status: $newStatus" })" -ForegroundColor Green
            return $true
        }
        catch {
            # Every failure ends up here, so the error is written exactly once. With -ErrorAction Stop
            # this throws instead, and nothing is returned.
            Write-Error -Message "$_"
            return $false
        }
    }
}

# Add alias for backward compatibility - only if it doesn't already exist
if (-not (Get-Alias -Name 'Assign-HardwareOathToken' -ErrorAction SilentlyContinue)) {
    New-Alias -Name 'Assign-HardwareOathToken' -Value 'Set-OATHTokenUser'
}
