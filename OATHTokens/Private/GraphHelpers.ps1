<#
.SYNOPSIS
    Helper functions for interacting with Microsoft Graph API
.DESCRIPTION
    Internal utility functions for handling Microsoft Graph API requests,
    connections, and error handling for OATH token management.
.NOTES
    These functions are not exported by the module and are for internal use only.
#>

# Each entry lists the permissions that satisfy one requirement. Any one of them is enough.
$Script:OATHPermissionRequirements = @(
    [PSCustomObject]@{
        Purpose = 'manage the hardware OATH token inventory'
        Scopes  = @('Policy.ReadWrite.AuthenticationMethod')
    }
    [PSCustomObject]@{
        Purpose = 'assign, activate, deactivate and unassign tokens for users'
        Scopes  = @('UserAuthenticationMethod.ReadWrite.All', 'UserAuthMethod-HardwareOATH.ReadWrite.All')
    }
    [PSCustomObject]@{
        Purpose = 'look up users'
        Scopes  = @('User.Read.All', 'User.ReadBasic.All', 'User.ReadWrite.All', 'Directory.Read.All', 'Directory.ReadWrite.All')
    }
)

$Script:OATHRecommendedScopes = @(
    'Policy.ReadWrite.AuthenticationMethod',
    'UserAuthenticationMethod.ReadWrite.All',
    'User.Read.All'
)

function Test-MgConnection {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    try {
        $context = Get-MgContext -ErrorAction Stop

        if (-not $context) {
            Write-Warning "Not connected to Microsoft Graph. Run: Connect-MgGraph -Scopes '$($Script:OATHRecommendedScopes -join "','")'"
            return $false
        }

        $grantedScopes = @($context.Scopes)
        $missing = foreach ($requirement in $Script:OATHPermissionRequirements) {
            $satisfied = $requirement.Scopes | Where-Object { $grantedScopes -contains $_ }
            if (-not $satisfied) { $requirement }
        }

        # Warn once per connection rather than on every call
        $warningKey = "$($context.TenantId)|$($context.Account)|$($context.ClientId)|$($grantedScopes -join ',')"
        if ($missing -and $Script:OATHScopeWarningKey -ne $warningKey) {
            $Script:OATHScopeWarningKey = $warningKey
            foreach ($requirement in $missing) {
                Write-Warning "Missing Microsoft Graph permission to $($requirement.Purpose): needs $($requirement.Scopes -join ' or ')."
            }
            if ($context.AuthType -ne 'AppOnly') {
                Write-Warning "Reconnect with: Connect-MgGraph -Scopes '$($Script:OATHRecommendedScopes -join "','")'"
                Write-Warning "Delegated sign-in also needs the Authentication Policy Administrator role (inventory) and the Authentication Administrator role (per-user actions; Privileged Authentication Administrator for admin users)."
            }
            # Still return true: the connection works, and Graph reports any permission errors itself
        }

        return $true
    }
    catch {
        Write-Warning "Error checking Microsoft Graph connection: $_"
        Write-Warning "Please run Connect-MgGraph to connect to Microsoft Graph."
        return $false
    }
}

function ConvertTo-ODataLiteral {
    <#
    .SYNOPSIS
        Quotes a value for use in an OData $filter, doubling any single quotes.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Value
    )

    return "'" + ($Value -replace "'", "''") + "'"
}

function New-GraphRequestException {
    # Builds an ErrorRecord that keeps the Graph error details in Exception.Data
    param(
        [int]$StatusCode,
        [string]$ErrorCode,
        [string]$GraphMessage,
        [string]$RequestId,
        [string]$Method,
        [string]$Uri
    )

    $text = if ($GraphMessage) { $GraphMessage } else { "HTTP $StatusCode" }
    $codeText = if ($ErrorCode) { " (ErrorCode: $ErrorCode)" } else { '' }
    $exception = [System.Exception]::new("Graph API request failed: $text$codeText")
    $exception.Data['StatusCode'] = $StatusCode
    $exception.Data['ErrorCode'] = $ErrorCode
    $exception.Data['GraphMessage'] = $GraphMessage
    $exception.Data['RequestId'] = $RequestId
    $exception.Data['Method'] = $Method
    $exception.Data['Uri'] = $Uri

    $category = switch ($StatusCode) {
        400 { [System.Management.Automation.ErrorCategory]::InvalidArgument }
        401 { [System.Management.Automation.ErrorCategory]::AuthenticationError }
        403 { [System.Management.Automation.ErrorCategory]::PermissionDenied }
        404 { [System.Management.Automation.ErrorCategory]::ObjectNotFound }
        409 { [System.Management.Automation.ErrorCategory]::ResourceExists }
        default { [System.Management.Automation.ErrorCategory]::InvalidOperation }
    }

    $errorId = if ($ErrorCode) { "Graph.$ErrorCode" } else { "Graph.Http$StatusCode" }
    return [System.Management.Automation.ErrorRecord]::new($exception, $errorId, $category, $Uri)
}

function Get-GraphErrorDetail {
    # Extracts code/message/requestId from a Graph error response body (hashtable, PSObject or JSON string)
    param($Response)

    $detail = @{ ErrorCode = $null; GraphMessage = $null; RequestId = $null }
    if ($null -eq $Response) { return $detail }

    $body = $Response
    if ($body -is [string]) {
        try { $body = $body | ConvertFrom-Json -AsHashtable -ErrorAction Stop } catch { $detail.GraphMessage = $Response; return $detail }
    }

    $graphError = $body.error
    if ($graphError) {
        $detail.ErrorCode = $graphError.code
        $detail.GraphMessage = $graphError.message
        if ($graphError.innerError) {
            $detail.RequestId = $graphError.innerError.'request-id'
            if (-not $detail.RequestId) { $detail.RequestId = $graphError.innerError.requestId }
        }

        # Some messages use non-breaking spaces (U+202F) between words; normalise so matching works
        if ($detail.GraphMessage) {
            $detail.GraphMessage = ($detail.GraphMessage -replace '\s+', ' ').Trim()
        }

        # Some per-user authentication endpoints wrap a second JSON error inside the message
        if ($detail.GraphMessage -and $detail.GraphMessage.TrimStart().StartsWith('{')) {
            try {
                $inner = $detail.GraphMessage | ConvertFrom-Json -AsHashtable -ErrorAction Stop
                if ($inner.Message) { $detail.GraphMessage = $inner.Message }
                if ($inner.ErrorCode -and (-not $detail.ErrorCode -or $detail.ErrorCode -eq 'UnknownError')) { $detail.ErrorCode = $inner.ErrorCode }
            }
            catch {
                Write-Verbose "Could not parse nested Graph error message."
            }
        }
    }

    return $detail
}

function Invoke-OATHGraphRawRequest {
    # Thin wrapper over Invoke-MgGraphRequest that never throws on HTTP errors and returns status,
    # headers and body. Retries are left to Invoke-MgGraphWithErrorHandling, which knows which
    # requests are safe to send again, so the SDK's own retry handler is switched off for the call.
    param(
        [string]$Method,
        [string]$Uri,
        [string]$Body,
        [string]$ContentType,
        [hashtable]$Headers
    )

    $statusCode = $null
    $responseHeaders = $null
    $params = @{
        Method                  = $Method
        Uri                     = $Uri
        SkipHttpErrorCheck      = $true
        StatusCodeVariable      = 'statusCode'
        ResponseHeadersVariable = 'responseHeaders'
        ErrorAction             = 'Stop'
    }
    if ($Body) {
        $params['Body'] = $Body
        $params['ContentType'] = $ContentType
    }
    if ($Headers) {
        $params['Headers'] = $Headers
    }

    # The SDK re-sends any request (including POST and PATCH) on 429/503/504. A create that was
    # applied but answered with a timeout would then come back as a duplicate. The setting is
    # per session and not saved, and is restored straight after the call.
    $savedMaxRetry = $null
    try {
        $context = Get-MgRequestContext -ErrorAction Stop
        if ($context -and $context.MaxRetry -gt 0) {
            $savedMaxRetry = [int]$context.MaxRetry
            Set-MgRequestContext -MaxRetry 0 -ErrorAction Stop | Out-Null
        }
    }
    catch {
        Write-Verbose "Could not turn off the Graph SDK's retry handler: $_"
    }

    try {
        $responseBody = Invoke-MgGraphRequest @params
    }
    catch {
        $record = $_
        # An error page that isn't JSON (typically HTML from a gateway on 502/504). The SDK throws
        # before setting the status code variable, so the status is unknown.
        if ($record.FullyQualifiedErrorId -like 'InvokeGraphContentTypeException*') {
            return [PSCustomObject]@{
                StatusCode = $null
                Headers    = $null
                Body       = $null
                NonJson    = $true
            }
        }

        # If the SDK's retry handler could not be switched off, it throws after its own retries;
        # recover the status code and error body from its ApiException
        $apiException = $record.Exception
        if ($apiException -is [System.AggregateException]) { $apiException = $apiException.InnerExceptions | Select-Object -Last 1 }
        $apiStatus = 0
        if ($apiException -and $apiException.PSObject.Properties['ResponseStatusCode'] -and [int]::TryParse("$($apiException.ResponseStatusCode)", [ref]$apiStatus) -and $apiStatus -ge 400) {
            $text = "$($apiException.Message)"
            $jsonStart = $text.IndexOf('{')
            return [PSCustomObject]@{
                StatusCode = $apiStatus
                Headers    = $null
                Body       = if ($jsonStart -ge 0) { $text.Substring($jsonStart) } else { $null }
                NonJson    = $false
                SdkRetried = $true
            }
        }
        throw
    }
    finally {
        if ($null -ne $savedMaxRetry) {
            try { Set-MgRequestContext -MaxRetry $savedMaxRetry -ErrorAction Stop | Out-Null } catch { Write-Verbose "Could not restore the Graph SDK's MaxRetry: $_" }
        }
    }

    return [PSCustomObject]@{
        StatusCode = $statusCode
        Headers    = $responseHeaders
        Body       = $responseBody
        NonJson    = $false
    }
}

function Invoke-MgGraphWithErrorHandling {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Uri,

        [Parameter()]
        [string]$Method = "GET",

        [Parameter()]
        [object]$Body,

        [Parameter()]
        [string]$ContentType = "application/json",

        [Parameter()]
        [hashtable]$Headers,

        [Parameter()]
        [int]$MaxRetries = 3,

        [Parameter()]
        [int]$RetryDelaySeconds = 2
    )

    # GET, PUT and DELETE can be sent again safely. POST and PATCH (create, assign, activate) may have
    # been applied even when the answer was a timeout or server error, so they are only retried when
    # Graph says it didn't process the request (429 throttling, 503 unavailable). Callers that create
    # tokens check what exists after an ambiguous failure.
    $idempotent = $Method.ToUpperInvariant() -in 'GET', 'HEAD', 'PUT', 'DELETE'
    $retryableStatusCodes = if ($idempotent) { @(408, 429, 500, 502, 503, 504) } else { @(429, 503) }
    $attempt = 0

    $requestBody = $null
    if ($null -ne $Body -and "$Body" -ne '') {
        $requestBody = if ($Body -is [string]) { $Body } else { $Body | ConvertTo-Json -Depth 10 -Compress }
    }

    while ($true) {
        $attempt++

        # Network and authentication failures still throw here
        $result = Invoke-OATHGraphRawRequest -Method $Method -Uri $Uri -Body $requestBody -ContentType $ContentType -Headers $Headers
        $response = $result.Body
        $responseHeaders = $result.Headers

        if ($result.NonJson) {
            if ($idempotent -and $attempt -le $MaxRetries) {
                $delay = $RetryDelaySeconds * [Math]::Pow(2, $attempt - 1)
                Write-Warning "Graph returned a non-JSON error page (usually a gateway error). Retrying in $delay seconds (attempt $attempt of $MaxRetries)."
                Start-Sleep -Seconds $delay
                continue
            }
            $exception = [System.Exception]::new("Graph returned a non-JSON error page (usually a gateway timeout or error). The $Method request may or may not have been applied.")
            $exception.Data['StatusCode'] = 0
            $exception.Data['ErrorCode'] = 'nonJsonResponse'
            $exception.Data['Ambiguous'] = $true
            $exception.Data['Method'] = $Method
            $exception.Data['Uri'] = $Uri
            throw [System.Management.Automation.ErrorRecord]::new($exception, 'Graph.NonJsonResponse', [System.Management.Automation.ErrorCategory]::InvalidResult, $Uri)
        }

        $status = [int]$result.StatusCode
        if ($status -lt 400) {
            return $response
        }

        # A DELETE that timed out may already have been applied; its retry then finds nothing to delete
        if ($status -eq 404 -and $attempt -gt 1 -and $Method -eq 'DELETE') {
            Write-Verbose "DELETE returned 404 after a retry; the earlier attempt deleted it."
            return $null
        }

        $detail = Get-GraphErrorDetail -Response $response

        if (-not $result.SdkRetried -and $retryableStatusCodes -contains $status -and $attempt -le $MaxRetries) {
            # Prefer the server's Retry-After (seconds); otherwise back off exponentially
            $delay = $RetryDelaySeconds * [Math]::Pow(2, $attempt - 1)
            $retryAfter = $null
            if ($responseHeaders) {
                $retryAfter = $responseHeaders['Retry-After']
                if ($retryAfter -is [System.Collections.IEnumerable] -and $retryAfter -isnot [string]) { $retryAfter = @($retryAfter)[0] }
            }
            $retryAfterSeconds = 0
            if ($retryAfter -and [int]::TryParse("$retryAfter", [ref]$retryAfterSeconds) -and $retryAfterSeconds -gt 0) {
                $delay = [Math]::Min($retryAfterSeconds, 120)
            }
            Write-Warning "Graph request failed with $status. Retrying in $delay seconds (attempt $attempt of $MaxRetries)."
            Start-Sleep -Seconds $delay
            continue
        }

        $errorRecord = New-GraphRequestException -StatusCode $status -ErrorCode $detail.ErrorCode -GraphMessage $detail.GraphMessage `
            -RequestId $detail.RequestId -Method $Method -Uri $Uri
        # 408 and 5xx on a create/assign leave it unknown whether Graph applied the change
        $errorRecord.Exception.Data['Ambiguous'] = ($status -eq 408 -or $status -ge 500)
        $errorRecord.Exception.Data['Retried'] = ($attempt -gt 1 -or [bool]$result.SdkRetried)
        throw $errorRecord
    }
}

function Invoke-MgGraphPagedRequest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Uri
    )

    $results = [System.Collections.Generic.List[object]]::new()
    $nextUri = $Uri

    # Follow @odata.nextLink until Graph stops returning one
    while ($nextUri) {
        $response = Invoke-MgGraphWithErrorHandling -Uri $nextUri
        if ($response.value) {
            $results.AddRange(@($response.value))
        }
        $nextUri = $response.'@odata.nextLink'
    }

    return ,$results.ToArray()
}

function Get-OATHGraphErrorMessage {
    <#
    .SYNOPSIS
        Turns a Graph error from Invoke-MgGraphWithErrorHandling into an actionable message.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    $data = $ErrorRecord.Exception.Data
    $status = $data['StatusCode']
    $code = $data['ErrorCode']
    $message = $data['GraphMessage']

    if (-not $status) {
        return $ErrorRecord.Exception.Message
    }

    if ($code -eq 'oathTokenNotUnique') {
        return "A token with this serial number or secret key already exists. Serial numbers and secret keys must be unique in the tenant."
    }
    if ($message -match 'More than 5 values are not supported') {
        return "The user already has the maximum of 5 OATH methods (hardware tokens and authenticator apps combined). Remove one before assigning another."
    }
    if ($message -match 'Cannot delete an assigned hardware OATH token') {
        return "The token is assigned to a user, and Entra only deletes unassigned tokens. Unassign it first (Set-OATHTokenUser -Unassign), or use Remove-OATHToken -UnassignFirst."
    }
    if ($message -match 'Cannot update properties on an assigned') {
        return "Token properties can only be changed while the token is unassigned."
    }
    if ($message -match 'attempting to activate this token') {
        return "Entra rejected the verification code. It may be wrong or expired, or the token's time interval or hash function may not match the device. The token is now in failedActivation; try again with a new code."
    }
    if ($message -and -not $message.EndsWith('.')) { $message = "$message." }
    if ($status -eq 403) {
        return "Access denied (403): $message Per-user actions need UserAuthenticationMethod.ReadWrite.All and inventory changes need Policy.ReadWrite.AuthenticationMethod. With delegated sign-in, the account also needs the Authentication Administrator or Authentication Policy Administrator role."
    }
    if ($status -eq 401) {
        return "Not authorised (401): $message Reconnect with Connect-MgGraph."
    }
    if ($message) {
        return "$($message.TrimEnd('.')) (HTTP $status$(if ($code) { ", $code" }))"
    }
    return $ErrorRecord.Exception.Message
}

function Get-MgUserByIdentifier {
    <#
    .SYNOPSIS
        Resolves a user by object ID or user principal name. Throws if the user is not found.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true)]
        [AllowEmptyString()]
        [string]$Identifier,

        [Parameter()]
        [string]$ApiVersion = "beta"
    )

    process {
        $value = "$Identifier".Trim()
        if (-not $value) {
            throw "User identifier cannot be empty. Use the user's object ID or user principal name."
        }

        $segment = ConvertTo-UserPathSegment -Identifier $value
        $endpoint = "https://graph.microsoft.com/$ApiVersion/users$segment`?`$select=id,userPrincipalName,displayName,userType"

        try {
            return Invoke-MgGraphWithErrorHandling -Uri $endpoint
        }
        catch {
            if ($_.Exception.Data['StatusCode'] -eq 404) {
                throw "User not found: $value. Use the user's object ID or user principal name."
            }
            throw "Error looking up user $value`: $(Get-OATHGraphErrorMessage -ErrorRecord $_)"
        }
    }
}

function ConvertTo-UserPathSegment {
    # URL-encodes a user ID or UPN for use after /users. Returns '/{segment}', or for a UPN that starts
    # with '$' the key syntax "('{upn}')": Graph reads /users/$x@y.com as a system segment and rejects it.
    param([Parameter(Mandatory = $true)][string]$Identifier)

    if ($Identifier.StartsWith('$')) {
        $quoted = [uri]::EscapeDataString(($Identifier -replace "'", "''")) -replace '%27', "'"
        return "('$quoted')"
    }
    return "/$([uri]::EscapeDataString($Identifier))"
}
