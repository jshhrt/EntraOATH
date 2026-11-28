<#
.SYNOPSIS
    Deactivates an OATH hardware token without unassigning it
.DESCRIPTION
    Deactivates an activated OATH hardware token in Microsoft Entra ID. The token stays assigned to
    the user (status returns to 'assigned') and can no longer be used to sign in until it is
    activated again with Set-OATHTokenActive.

    To remove the token from the user entirely, use Set-OATHTokenUser -Unassign instead.
.PARAMETER TokenId
    The ID of the token to deactivate. Accepts pipeline input from Get-OATHToken.
.PARAMETER SerialNumber
    The serial number of the token to deactivate. Must match exactly, including case.
.PARAMETER UserId
    Optional object ID or UPN of the user the token is assigned to. If given, it must match the
    token's current assignment.
.PARAMETER Force
    Suppress confirmation prompts
.PARAMETER ApiVersion
    The Microsoft Graph API version to use. Defaults to 'beta' (hardware OATH is not in v1.0).
.EXAMPLE
    Disable-OATHToken -TokenId "00000000-0000-0000-0000-000000000000"

    Deactivates the token, leaving it assigned to its user
.EXAMPLE
    Get-OATHToken -UserId user@contoso.com | Where-Object Status -eq 'activated' | Disable-OATHToken -Force

    Deactivates all of a user's activated tokens without prompting
.NOTES
    Requires Microsoft.Graph.Authentication and these permissions:
    - Policy.ReadWrite.AuthenticationMethod (token lookup)
    - UserAuthenticationMethod.ReadWrite.All (deactivate)
    Delegated sign-in also needs the Authentication Administrator role (Privileged Authentication
    Administrator when the target user is an admin).

    Returns a result object; check its Success property (and Reason on failure). A failure also
    writes one error. With -ErrorAction Stop that error is thrown instead, so no result object is
    returned; catch it to read the reason.
#>

function Disable-OATHToken {
    [CmdletBinding(DefaultParameterSetName = 'ById', SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(ParameterSetName = 'ById', Mandatory = $true, Position = 0, ValueFromPipelineByPropertyName = $true)]
        [Alias('Id')]
        [string]$TokenId,

        [Parameter(ParameterSetName = 'BySerial', Mandatory = $true)]
        [string]$SerialNumber,

        [Parameter()]
        [string]$UserId,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [string]$ApiVersion = 'beta'
    )

    begin {
        # -Force only skips the prompt; -WhatIf still previews without changing anything
        if ($Force -and -not $PSBoundParameters.ContainsKey('Confirm')) { $ConfirmPreference = 'None' }
        $skipProcessing = -not (Test-MgConnection)
    }

    process {
        $requestedSerial = if ($PSCmdlet.ParameterSetName -eq 'BySerial') { "$SerialNumber".Trim() } else { $null }

        if ($skipProcessing) {
            return [PSCustomObject]@{
                Success      = $false
                Reason       = "Not connected to Microsoft Graph"
                TokenId      = if ($TokenId) { $TokenId } else { $null }
                SerialNumber = $requestedSerial
                UserId       = $UserId
                Status       = $null
            }
        }

        $token = $null
        try {
            $lookup = if ($PSCmdlet.ParameterSetName -eq 'ById') { @{ TokenId = $TokenId } } else { @{ SerialNumber = $SerialNumber } }
            $token = Resolve-OATHToken @lookup -ApiVersion $ApiVersion

            $tokenName = if ($token.DisplayName) { $token.DisplayName } else { $token.Id }
            $serialDisplay = if ($token.SerialNumber) { " (S/N: $($token.SerialNumber))" } else { "" }

            if (-not $token.AssignedToId) {
                throw "Token $tokenName$serialDisplay is not assigned to any user."
            }

            if ($UserId) {
                $user = Get-MgUserByIdentifier -Identifier $UserId -ApiVersion $ApiVersion
                if ($user.id -ne $token.AssignedToId) {
                    throw "Token $tokenName$serialDisplay is assigned to $($token.AssignedToName) ($($token.AssignedToId)), not to $UserId."
                }
            }

            $userName = if ($token.AssignedToName) { $token.AssignedToName } else { $token.AssignedToId }

            if ($token.Status -ne 'activated') {
                Write-Host "Token $tokenName$serialDisplay is not activated (status: $($token.Status)). No action needed." -ForegroundColor Yellow
                return [PSCustomObject]@{
                    Success         = $true
                    AlreadyInactive = $true
                    TokenId         = $token.Id
                    SerialNumber    = $token.SerialNumber
                    UserId          = $token.AssignedToId
                    UserName        = $userName
                    Status          = $token.Status
                }
            }

            if (-not $PSCmdlet.ShouldProcess("Token $tokenName$serialDisplay for user $userName", "Deactivate")) {
                if (-not $WhatIfPreference) { Write-Warning "Deactivation canceled by user." }
                return [PSCustomObject]@{
                    Success      = $false
                    Reason       = $(if ($WhatIfPreference) { "WhatIf: no change made" } else { "Canceled by user" })
                    TokenId      = $token.Id
                    SerialNumber = $token.SerialNumber
                    UserId       = $token.AssignedToId
                    UserName     = $userName
                    Status       = $token.Status
                }
            }

            $uri = "$(Get-OATHUserMethodsUri -UserId $token.AssignedToId -ApiVersion $ApiVersion)/$($token.Id)/deactivate"
            try {
                Invoke-MgGraphWithErrorHandling -Method POST -Uri $uri | Out-Null
            }
            catch {
                throw (Get-OATHGraphErrorMessage -ErrorRecord $_)
            }

            Write-Host "Deactivated token $tokenName$serialDisplay for user $userName. It remains assigned." -ForegroundColor Green
            return [PSCustomObject]@{
                Success         = $true
                AlreadyInactive = $false
                TokenId         = $token.Id
                SerialNumber    = $token.SerialNumber
                UserId          = $token.AssignedToId
                UserName        = $userName
                Status          = 'assigned'
            }
        }
        catch {
            $reason = "$_"
            Write-Error "Failed to deactivate token: $reason"
            return [PSCustomObject]@{
                Success      = $false
                Reason       = $reason
                TokenId      = if ($token) { $token.Id } elseif ($TokenId) { $TokenId } else { $null }
                SerialNumber = if ($token) { $token.SerialNumber } else { $requestedSerial }
                UserId       = if ($token) { $token.AssignedToId } else { $UserId }
                Status       = if ($token) { $token.Status } else { $null }
            }
        }
    }
}
