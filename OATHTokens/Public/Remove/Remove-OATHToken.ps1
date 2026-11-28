<#
.SYNOPSIS
    Removes OATH hardware tokens from Microsoft Entra ID
.DESCRIPTION
    Deletes one or more OATH hardware tokens from the Microsoft Entra ID inventory via the
    Microsoft Graph API.

    Entra only deletes unassigned tokens. An assigned token is refused unless -UnassignFirst is
    given, in which case it is unassigned from its user and then deleted.
.PARAMETER TokenId
    The ID of the token to remove. Accepts pipeline input from Get-OATHToken.
.PARAMETER SerialNumber
    The serial number of the token to remove. Must match exactly, including case.
.PARAMETER UnassignFirst
    If the token is assigned, unassign it from its user before deleting it. The user loses the
    token as a sign-in method.
.PARAMETER Force
    Suppress confirmation prompts
.PARAMETER ApiVersion
    The Microsoft Graph API version to use. Defaults to 'beta' (hardware OATH is not in v1.0).
.EXAMPLE
    Remove-OATHToken -TokenId "00000000-0000-0000-0000-000000000000"

    Removes the token with the specified ID after confirmation
.EXAMPLE
    Remove-OATHToken -SerialNumber "12345678" -UnassignFirst -Force

    Unassigns the token from its user if needed, then removes it, without confirmation
.EXAMPLE
    Get-OATHToken -AvailableOnly | Remove-OATHToken -Force

    Removes all available (unassigned) tokens without confirmation
.NOTES
    Requires Microsoft.Graph.Authentication and these permissions:
    - Policy.ReadWrite.AuthenticationMethod
    - UserAuthenticationMethod.ReadWrite.All (only with -UnassignFirst)
#>

function Remove-OATHToken {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High', DefaultParameterSetName = 'ById')]
    [OutputType([bool])]
    param(
        [Parameter(ParameterSetName = 'ById', Mandatory = $true, Position = 0, ValueFromPipelineByPropertyName = $true)]
        [Alias('Id')]
        [string]$TokenId,

        [Parameter(ParameterSetName = 'BySerial', Mandatory = $true)]
        [string]$SerialNumber,

        [Parameter()]
        [switch]$UnassignFirst,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [string]$ApiVersion = 'beta'
    )

    begin {
        # -Force only skips the prompt; -WhatIf still previews without changing anything
        if ($Force -and -not $PSBoundParameters.ContainsKey('Confirm')) { $ConfirmPreference = 'None' }
        $skipProcessing = -not (Test-MgConnection)

        $successCount = 0
        $failedCount = 0
        $processedCount = 0
    }

    process {
        if ($skipProcessing) {
            return $false
        }

        $processedCount++

        try {
            $lookup = if ($PSCmdlet.ParameterSetName -eq 'ById') { @{ TokenId = $TokenId } } else { @{ SerialNumber = $SerialNumber } }
            $token = Resolve-OATHToken @lookup -ApiVersion $ApiVersion

            $displayName = if ($token.DisplayName) { $token.DisplayName } else { $token.Id }
            $serialDisplay = if ($token.SerialNumber) { " (S/N: $($token.SerialNumber))" } else { "" }
            $deviceUri = "$(Get-OATHDevicesUri -ApiVersion $ApiVersion)/$($token.Id)"

            $isAssigned = [bool]$token.AssignedToId
            if ($isAssigned -and -not $UnassignFirst) {
                $owner = if ($token.AssignedToName) { "$($token.AssignedToName) ($($token.AssignedToId))" } else { $token.AssignedToId }
                throw "Token $displayName$serialDisplay is assigned to user $owner. Entra only deletes unassigned tokens; unassign it first or use -UnassignFirst."
            }

            $action = if ($isAssigned) { "Unassign from $($token.AssignedToName) and remove" } else { "Remove" }
            if (-not $PSCmdlet.ShouldProcess("Token $displayName$serialDisplay", $action)) {
                if (-not $WhatIfPreference) { Write-Warning "Removal of token $displayName$serialDisplay was canceled by user." }
                return $false
            }

            if ($isAssigned) {
                Write-Warning "Unassigning token $displayName$serialDisplay from $($token.AssignedToName); the user can no longer sign in with it."
                $methodUri = "$(Get-OATHUserMethodsUri -UserId $token.AssignedToId -ApiVersion $ApiVersion)/$($token.Id)"
                try {
                    Invoke-MgGraphWithErrorHandling -Method DELETE -Uri $methodUri | Out-Null
                }
                catch {
                    throw "Failed to unassign token $displayName$serialDisplay before removal: $(Get-OATHGraphErrorMessage -ErrorRecord $_)"
                }
            }

            try {
                Invoke-MgGraphWithErrorHandling -Method DELETE -Uri $deviceUri | Out-Null
            }
            catch {
                $state = if ($isAssigned) { " It was already unassigned from $($token.AssignedToName) and is now an available token; run Remove-OATHToken again to delete it." } else { "" }
                throw "Failed to remove token $displayName$serialDisplay`: $(Get-OATHGraphErrorMessage -ErrorRecord $_)$state"
            }

            Write-Host "Successfully removed token: $displayName$serialDisplay" -ForegroundColor Green
            $successCount++
            return $true
        }
        catch {
            $failedCount++
            Write-Error "$_"
            return $false
        }
    }

    end {
        # Only show a summary when several tokens were piped in
        if ($processedCount -gt 1) {
            Write-Host "`nToken Removal Summary:" -ForegroundColor Cyan
            Write-Host "  Total Processed: $processedCount" -ForegroundColor White
            Write-Host "  Successfully Removed: $successCount" -ForegroundColor Green
            Write-Host "  Failed: $failedCount" -ForegroundColor Red
        }
    }
}

# Add alias for backward compatibility - only if it doesn't already exist
if (-not (Get-Alias -Name 'Remove-HardwareOathToken' -ErrorAction SilentlyContinue)) {
    New-Alias -Name 'Remove-HardwareOathToken' -Value 'Remove-OATHToken'
}
