<#
.SYNOPSIS
    Activates an OATH hardware token for a user
.DESCRIPTION
    Activates an OATH hardware token for a user in Microsoft Entra ID via the Microsoft Graph API.
    Activation requires the current verification code shown by the token, or the token's secret so
    the code can be generated.

    If the token is not assigned yet, it is assigned to the user and activated in one call.
    If it is assigned to a different user, activation is refused.
.PARAMETER TokenId
    The ID of the token to activate. Specify either -TokenId or -SerialNumber.
.PARAMETER SerialNumber
    The serial number of the token to activate. Must match exactly one token, including case.
.PARAMETER UserId
    The object ID or user principal name of the user
.PARAMETER VerificationCode
    The current 6-digit code from the token
.PARAMETER Secret
    The token's secret key, used to generate the code instead of -VerificationCode. The code is
    generated with the token's own time interval (30 or 60 seconds) and hash function (SHA1 or SHA256).
.PARAMETER SecretFormat
    The format of -Secret (Base32, Hex, or Text). If omitted, the format is detected the same way
    Add-OATHToken detects it, so the same secret and format always produce a matching code.
.PARAMETER DisplayName
    Optional friendly name for the token, shown to the user in Security info. Entra only applies it
    when the token is assigned and activated in one call (the token was unassigned); it is ignored
    when activating a token that is already assigned.
.PARAMETER ApiVersion
    The Microsoft Graph API version to use. Defaults to 'beta' (hardware OATH is not in v1.0).
.EXAMPLE
    Set-OATHTokenActive -TokenId "00000000-0000-0000-0000-000000000000" -UserId "user@contoso.com" -VerificationCode "123456"

    Activates the token for the user, assigning it first if needed
.EXAMPLE
    Set-OATHTokenActive -TokenId "00000000-0000-0000-0000-000000000000" -UserId "user@contoso.com" -Secret "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

    Activates the token by generating the current code from its secret
.EXAMPLE
    Set-OATHTokenActive -SerialNumber "12345678" -UserId "user@contoso.com" -VerificationCode "123456"

    Activates the token with the given serial number for the user
.NOTES
    Requires Microsoft.Graph.Authentication and these permissions:
    - Policy.ReadWrite.AuthenticationMethod (token lookup)
    - UserAuthenticationMethod.ReadWrite.All (activate / assign and activate)
    - User.Read.All (user lookup)
    Delegated sign-in also needs the Authentication Administrator role (Privileged Authentication
    Administrator when the target user is an admin).

    Returns a result object; check its Success property (and Reason on failure). A failure also
    writes one error. With -ErrorAction Stop that error is thrown instead, so no result object is
    returned; catch it to read the reason.
#>

function Set-OATHTokenActive {
    [CmdletBinding(DefaultParameterSetName = 'CodeById', SupportsShouldProcess = $true)]
    [OutputType([PSCustomObject])]
    param(
        # TokenId is positional only when activating by ID, so "-SerialNumber SN user code" still binds
        # the user and code positionally, as in 0.6.1
        [Parameter(ParameterSetName = 'CodeById', Mandatory = $true, Position = 0, ValueFromPipelineByPropertyName = $true)]
        [Parameter(ParameterSetName = 'SecretById', Mandatory = $true, Position = 0, ValueFromPipelineByPropertyName = $true)]
        [Alias('Id')]
        [string]$TokenId,

        [Parameter(ParameterSetName = 'CodeBySerial', Mandatory = $true)]
        [Parameter(ParameterSetName = 'SecretBySerial', Mandatory = $true)]
        [string]$SerialNumber,

        [Parameter(Mandatory = $true, Position = 1)]
        [string]$UserId,

        [Parameter(ParameterSetName = 'CodeById', Mandatory = $true, Position = 2)]
        [Parameter(ParameterSetName = 'CodeBySerial', Mandatory = $true, Position = 2)]
        [string]$VerificationCode,

        [Parameter(ParameterSetName = 'SecretById', Mandatory = $true)]
        [Parameter(ParameterSetName = 'SecretBySerial', Mandatory = $true)]
        [string]$Secret,

        [Parameter(ParameterSetName = 'SecretById')]
        [Parameter(ParameterSetName = 'SecretBySerial')]
        [ValidateSet('Base32', 'Hex', 'Text')]
        [string]$SecretFormat,

        [Parameter()]
        [string]$DisplayName,

        [Parameter()]
        [string]$ApiVersion = 'beta'
    )

    begin {
        $skipProcessing = -not (Test-MgConnection)
    }

    process {
        $bySerial = $PSCmdlet.ParameterSetName -like '*BySerial'
        $requestedSerial = if ($bySerial) { "$SerialNumber".Trim() } else { $null }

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

        # Reset per pipeline item so a failure never reports a previous item's token or user
        $token = $null
        $user = $null

        try {
            $byId = -not $bySerial
            if ($byId -and [string]::IsNullOrWhiteSpace($TokenId)) {
                throw "Specify either -TokenId or -SerialNumber."
            }

            if ($PSCmdlet.ParameterSetName -like 'Code*' -and -not (Test-OATHVerificationCode -VerificationCode $VerificationCode)) {
                throw "Invalid verification code format. Must be a 6-digit number."
            }

            $user = Get-MgUserByIdentifier -Identifier $UserId -ApiVersion $ApiVersion
            $userName = if ($user.displayName) { $user.displayName } else { $user.userPrincipalName }

            $lookup = if ($byId) { @{ TokenId = $TokenId } } else { @{ SerialNumber = $SerialNumber } }
            $token = Resolve-OATHToken @lookup -ApiVersion $ApiVersion

            $tokenName = if ($token.DisplayName) { $token.DisplayName } else { $token.Id }
            $serialDisplay = if ($token.SerialNumber) { " (S/N: $($token.SerialNumber))" } else { "" }

            if ($token.AssignedToId -and $token.AssignedToId -ne $user.id) {
                $owner = if ($token.AssignedToName) { "$($token.AssignedToName) ($($token.AssignedToId))" } else { $token.AssignedToId }
                throw "Token $tokenName$serialDisplay is assigned to a different user ($owner). Unassign it first."
            }

            if ($token.Status -eq 'activated') {
                Write-Host "Token $tokenName$serialDisplay is already activated for user $userName." -ForegroundColor Yellow
                Write-Host "To deactivate it, run: Disable-OATHToken -TokenId $($token.Id)" -ForegroundColor Yellow
                return [PSCustomObject]@{
                    Success          = $true
                    AlreadyActivated = $true
                    TokenId          = $token.Id
                    SerialNumber     = $token.SerialNumber
                    UserId           = $user.id
                    UserName         = $userName
                    Status           = $token.Status
                }
            }

            # Unassigned tokens (including a failed assign-and-activate) are assigned and activated in one call
            $assignFirst = -not $token.AssignedToId

            if ($PSCmdlet.ParameterSetName -like 'Secret*') {
                $interval = if ($token.TimeInterval) { [int]$token.TimeInterval } else { 30 }
                $hash = if ($token.HashFunction) { $token.HashFunction } else { 'hmacsha1' }
                $format = Resolve-OATHSecretFormat -Secret $Secret -Format $SecretFormat
                $VerificationCode = New-OATHVerificationCode -Secret $Secret -SecretFormat $format -TimeInterval $interval -HashFunction $hash
                Write-Verbose "Generated a verification code from the secret ($interval-second step, $hash)."
            }

            $methodsUri = Get-OATHUserMethodsUri -UserId $user.id -ApiVersion $ApiVersion
            $body = @{ verificationCode = $VerificationCode }
            if ($DisplayName) { $body.displayName = $DisplayName }

            if ($assignFirst -and $bySerial) {
                $uri = "$methodsUri/assignAndActivateBySerialNumber"
                $body.serialNumber = $token.SerialNumber
                $action = "Assign and activate"
            }
            elseif ($assignFirst) {
                $uri = "$methodsUri/assignAndActivate"
                $body.device = @{ id = $token.Id }
                $action = "Assign and activate"
            }
            else {
                $uri = "$methodsUri/$($token.Id)/activate"
                $action = "Activate"
            }

            if (-not $PSCmdlet.ShouldProcess("Token $tokenName$serialDisplay for user $userName", $action)) {
                Write-Warning "Activation canceled by user."
                return [PSCustomObject]@{
                    Success      = $false
                    Reason       = "Canceled by user"
                    TokenId      = $token.Id
                    SerialNumber = $token.SerialNumber
                    UserId       = $user.id
                    UserName     = $userName
                    Status       = $token.Status
                }
            }

            Write-Verbose "$action token $($token.Id) for user $($user.id)"
            try {
                Invoke-MgGraphWithErrorHandling -Method POST -Uri $uri -Body $body | Out-Null
            }
            catch {
                $failure = $_
                # The SDK re-sends a POST after a timeout, so an activation that worked can come back as
                # an error. If the token is now activated for this user, it worked.
                $now = $null
                try { $now = Resolve-OATHToken -TokenId $token.Id -ApiVersion $ApiVersion } catch { Write-Verbose "Re-check of token $($token.Id) failed: $_" }
                if (-not ($now -and $now.Status -eq 'activated' -and $now.AssignedToId -eq $user.id)) {
                    throw (Get-OATHGraphErrorMessage -ErrorRecord $failure)
                }
                Write-Verbose "Graph reported an error ($(Get-OATHGraphErrorMessage -ErrorRecord $failure)), but the token is activated for the user."
            }

            $verb = if ($assignFirst) { "assigned and activated" } else { "activated" }
            Write-Host "Successfully $verb token $tokenName$serialDisplay for user $userName" -ForegroundColor Green

            return [PSCustomObject]@{
                Success          = $true
                AlreadyActivated = $false
                Assigned         = $assignFirst
                TokenId          = $token.Id
                SerialNumber     = $token.SerialNumber
                UserId           = $user.id
                UserName         = $userName
                Status           = 'activated'
            }
        }
        catch {
            $reason = "$_"
            $result = [PSCustomObject]@{
                Success      = $false
                Reason       = $reason
                TokenId      = if ($token) { $token.Id } elseif ($TokenId) { $TokenId } else { $null }
                SerialNumber = if ($token) { $token.SerialNumber } else { $requestedSerial }
                UserId       = if ($user) { $user.id } else { $UserId }
                Status       = if ($token) { $token.Status } else { $null }
            }
            Write-Error "Failed to activate token: $reason"
            return $result
        }
    }
}

# Add alias for backward compatibility - only if it doesn't already exist
if (-not (Get-Alias -Name 'Activate-HardwareOathToken' -ErrorAction SilentlyContinue)) {
    New-Alias -Name 'Activate-HardwareOathToken' -Value 'Set-OATHTokenActive'
}
