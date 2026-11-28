<#
.SYNOPSIS
    Adds OATH hardware tokens to Microsoft Entra ID
.DESCRIPTION
    Adds one or more OATH hardware tokens to the Microsoft Entra ID inventory via the Microsoft
    Graph API. Secrets can be given as Base32, Hex, or Text and are converted to Base32.

    Several tokens are created with Graph's bulk create call, in batches. If a batch is rejected,
    its tokens are retried one at a time so each failure is reported individually.
.PARAMETER Tokens
    An array of token objects (hashtables or objects, for example from Import-Csv). Each needs at
    least serialNumber and secretKey. Optional: manufacturer, model, displayName,
    timeIntervalInSeconds (30 or 60), hashFunction (hmacsha1 or hmacsha256), secretFormat
    (base32, hex, text) and assignTo: a user object ID or UPN, or @{ id = '<user object ID or UPN>' }.
.PARAMETER Token
    A single token object, with the same properties as -Tokens.
.PARAMETER SerialNumber
    The serial number of the token to add when using the simplified parameter set.
.PARAMETER SecretKey
    The secret key of the token to add when using the simplified parameter set.
.PARAMETER SecretFormat
    The format of the provided SecretKey (Base32, Hex, or Text). If omitted, the format is detected:
    upper-case Base32 is Base32, an even-length hex string is Hex, and lower-case Base32 is Base32.
    Text secrets always need -SecretFormat Text.
.PARAMETER Manufacturer
    The manufacturer of the token to add. Defaults to "Yubico".
.PARAMETER Model
    The model of the token to add. Defaults to "YubiKey".
.PARAMETER DisplayName
    A friendly name for the token. Defaults to "<Manufacturer> <Model> (<SerialNumber>)".
.PARAMETER TimeIntervalInSeconds
    The token's code refresh interval: 30 (default) or 60 seconds.
.PARAMETER HashFunction
    The token's hash function: hmacsha1 (default) or hmacsha256.
.PARAMETER UserId
    Optional object ID or UPN of a user to assign the new token to (simplified parameter set).
.PARAMETER ApiVersion
    The Microsoft Graph API version to use. Defaults to 'beta' (hardware OATH is not in v1.0).
.EXAMPLE
    $token = @{
        serialNumber = "12345678"
        secretKey = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
        manufacturer = "Yubico"
        model = "YubiKey 5"
    }
    Add-OATHToken -Tokens @($token)

    Adds a single token with the specified properties.
.EXAMPLE
    Add-OATHToken -SerialNumber "12345678" -SecretKey "3a085cfcd4618c61dc235c300d7a70c4" -SecretFormat Hex

    Adds a token with a hexadecimal secret (stored as Base32 HIEFZ7GUMGGGDXBDLQYA26TQYQ).
.EXAMPLE
    Add-OATHToken -SerialNumber "TK-0001" -SecretKey "JBSWY3DPEHPK3PXP" -TimeIntervalInSeconds 60 -HashFunction hmacsha256

    Adds a 60-second SHA256 token.
.EXAMPLE
    Import-Csv -Path "tokens.csv" | Add-OATHToken

    Adds tokens from a CSV file with serialNumber and secretKey columns.
.NOTES
    Requires Microsoft.Graph.Authentication and these permissions:
    - Policy.ReadWrite.AuthenticationMethod
    - UserAuthenticationMethod.ReadWrite.All and User.Read.All (only when assigning while adding)
    Serial numbers and secret keys must be unique in the tenant. Secrets are write-only; Graph never returns them.
#>

function Add-OATHToken {
    [CmdletBinding(DefaultParameterSetName = 'Tokens')]
    [OutputType([PSCustomObject[]])]
    param(
        [Parameter(ParameterSetName = 'Tokens', Mandatory = $true, Position = 0, ValueFromPipeline = $true)]
        [object[]]$Tokens,

        [Parameter(ParameterSetName = 'Token', Mandatory = $true)]
        [object]$Token,

        [Parameter(ParameterSetName = 'Simple', Mandatory = $true)]
        [string]$SerialNumber,

        [Parameter(ParameterSetName = 'Simple', Mandatory = $true)]
        [string]$SecretKey,

        [Parameter(ParameterSetName = 'Simple')]
        [ValidateSet('Base32', 'Hex', 'Text')]
        [string]$SecretFormat,

        [Parameter(ParameterSetName = 'Simple')]
        [string]$Manufacturer = 'Yubico',

        [Parameter(ParameterSetName = 'Simple')]
        [string]$Model = 'YubiKey',

        [Parameter(ParameterSetName = 'Simple')]
        [string]$DisplayName,

        [Parameter(ParameterSetName = 'Simple')]
        [ValidateSet(30, 60)]
        [int]$TimeIntervalInSeconds = 30,

        [Parameter(ParameterSetName = 'Simple')]
        [ValidateSet('hmacsha1', 'hmacsha256')]
        [string]$HashFunction = 'hmacsha1',

        [Parameter(ParameterSetName = 'Simple')]
        [string]$UserId,

        [Parameter()]
        [string]$ApiVersion = 'beta'
    )

    begin {
        $skipProcessing = -not (Test-MgConnection)
        if ($skipProcessing) { return }

        $baseEndpoint = Get-OATHDevicesUri -ApiVersion $ApiVersion
        $inputItems = [System.Collections.Generic.List[object]]::new()

        $processedCount = 0
        $successCount = 0
        $skippedCount = 0
        $failedCount = 0
        $results = [System.Collections.Generic.List[object]]::new()

        $userIdCache = @{}
        $simpleAssigneeId = $null
        $simpleUserError = $null
        if ($PSCmdlet.ParameterSetName -eq 'Simple' -and -not [string]::IsNullOrWhiteSpace($UserId)) {
            try {
                $simpleAssigneeId = (Get-MgUserByIdentifier -Identifier $UserId -ApiVersion $ApiVersion).id
                Write-Verbose "Resolved user $UserId to $simpleAssigneeId"
            }
            catch {
                $simpleUserError = "$_"
            }
        }

        function ConvertTo-OATHDeviceRequest {
            # Copies an input token into a new Graph request body without modifying the caller's object
            param($Item)

            $serial = "$(Get-OATHItemValue $Item 'serialNumber')".Trim()
            if (-not $serial) { throw "Missing the required 'serialNumber' property." }
            if ($serial.Length -gt 32) { throw "Serial number '$serial' is $($serial.Length) characters; Entra allows at most 32." }

            # Kept verbatim: Text secrets may contain spaces. ConvertTo-Base32 ignores whitespace in Base32 and Hex.
            $secret = "$(Get-OATHItemValue $Item 'secretKey')"
            if ([string]::IsNullOrWhiteSpace($secret)) { throw "Token $serial is missing the required 'secretKey' property." }

            try {
                $format = Resolve-OATHSecretFormat -Secret $secret -Format "$(Get-OATHItemValue $Item 'secretFormat')"
            }
            catch {
                throw "Token $serial`: $_"
            }

            $base32 = ConvertTo-Base32 -InputString $secret -InputFormat $format -ErrorAction Stop
            if (-not $base32) { throw "Token $serial`: failed to convert the secret key from $format to Base32." }
            $base32 = $base32.TrimEnd('=')
            if ($base32.Length -gt 128) { throw "Token $serial`: the Base32 secret key is $($base32.Length) characters; Entra allows at most 128." }

            $interval = Get-OATHItemValue $Item 'timeIntervalInSeconds'
            $interval = if ($interval) { [int]"$interval" } else { 30 }
            if ($interval -notin 30, 60) { throw "Token $serial`: timeIntervalInSeconds must be 30 or 60." }

            $hash = "$(Get-OATHItemValue $Item 'hashFunction')"
            $hash = if ($hash) { $hash.ToLowerInvariant() } else { 'hmacsha1' }
            if ($hash -notin 'hmacsha1', 'hmacsha256') { throw "Token $serial`: hashFunction must be hmacsha1 or hmacsha256." }

            $manufacturerValue = "$(Get-OATHItemValue $Item 'manufacturer')"
            if (-not $manufacturerValue) { $manufacturerValue = 'Yubico' }
            $modelValue = "$(Get-OATHItemValue $Item 'model')"
            if (-not $modelValue) { $modelValue = 'YubiKey' }
            $displayNameValue = "$(Get-OATHItemValue $Item 'displayName')"
            if (-not $displayNameValue) { $displayNameValue = "$manufacturerValue $modelValue ($serial)" }

            $request = [ordered]@{
                serialNumber          = $serial
                manufacturer          = $manufacturerValue
                model                 = $modelValue
                secretKey             = $base32
                timeIntervalInSeconds = $interval
                hashFunction          = $hash
                displayName           = $displayNameValue
            }

            # assignTo is a user ID or UPN (the only shape a CSV column can hold) or an object with an id
            $assignTo = Get-OATHItemValue $Item 'assignTo'
            $assigneeId = if ($assignTo -is [string]) { $assignTo.Trim() } else { "$(Get-OATHItemValue $assignTo 'id')".Trim() }
            if ($null -ne $assignTo -and $assignTo -isnot [string] -and -not $assigneeId) {
                throw "Token $serial`: assignTo must be a user ID or UPN, or an object with an 'id'."
            }
            if ($assigneeId -and $assigneeId -ne 'null') {
                # Graph needs the user's object ID; resolve a UPN once per run
                if (-not (Test-OATHTokenId -TokenId $assigneeId -WarningAction SilentlyContinue)) {
                    if (-not $userIdCache.ContainsKey($assigneeId)) {
                        $userIdCache[$assigneeId] = (Get-MgUserByIdentifier -Identifier $assigneeId -ApiVersion $ApiVersion).id
                    }
                    $assigneeId = $userIdCache[$assigneeId]
                }
                $request['assignTo'] = @{ id = $assigneeId }
            }

            return $request
        }

        function Find-CreatedToken {
            # After a failed or ambiguous create, returns the token if this run created it, else $null.
            # A serial that wasn't in the inventory at the start but exists now was created by this run
            # (for example, Graph applied a request but answered with a timeout).
            param($Request, [switch]$Ambiguous)

            if (-not $inventoryKnown -and -not $Ambiguous) { return $null }
            if ($existingSerials.Contains($Request.serialNumber)) { return $null }

            # New tokens can take a few seconds to show up in filtered reads
            $attempts = if ($Ambiguous) { 3 } else { 1 }
            for ($i = 1; $i -le $attempts; $i++) {
                try {
                    $found = Find-OATHTokenBySerial -SerialNumber $Request.serialNumber -ApiVersion $ApiVersion
                    if ($found.Count -gt 0) { return $found[0] }
                }
                catch {
                    Write-Verbose "Lookup of $($Request.serialNumber) failed: $_"
                }
                if ($i -lt $attempts) { Start-Sleep -Seconds 2 }
            }
            return $null
        }

        function Test-AmbiguousFailure {
            # True when Graph may have applied the request anyway: a timeout, a 5xx, a non-JSON error
            # page, or a failure with no HTTP status at all (for example a client-side timeout)
            param($ErrorRecord)
            $data = $ErrorRecord.Exception.Data
            return [bool]($data['Ambiguous'] -or -not $data.Contains('StatusCode'))
        }

        function Write-AddedToken {
            param($Request)
            Write-Host "Successfully added token with serial number: $($Request.serialNumber)" -ForegroundColor Green
            if ($Request.Contains('assignTo')) {
                Write-Host "  Token was assigned to user: $($Request.assignTo.id)" -ForegroundColor Green
            }
        }

        function Add-SingleToken {
            param($Request)

            try {
                $response = Invoke-MgGraphWithErrorHandling -Method POST -Uri $baseEndpoint -Body $Request
                Write-AddedToken -Request $Request
                return $response
            }
            catch {
                $record = $_
                $ambiguous = Test-AmbiguousFailure -ErrorRecord $record
                if ($ambiguous -or $record.Exception.Data['ErrorCode'] -eq 'oathTokenNotUnique') {
                    $created = Find-CreatedToken -Request $Request -Ambiguous:$ambiguous
                    if ($created) {
                        Write-Verbose "Token $($Request.serialNumber) was created even though Graph reported: $(Get-OATHGraphErrorMessage -ErrorRecord $record)"
                        Write-AddedToken -Request $Request
                        return $created
                    }
                }
                Write-Warning "Failed to add token with serial number $($Request.serialNumber): $(Get-OATHGraphErrorMessage -ErrorRecord $record)"
                return $null
            }
        }
    }

    process {
        if ($skipProcessing) {
            return
        }

        switch ($PSCmdlet.ParameterSetName) {
            'Token' { $inputItems.Add($Token) }
            'Simple' {
                $simple = [ordered]@{
                    serialNumber          = $SerialNumber
                    secretKey             = $SecretKey
                    manufacturer          = $Manufacturer
                    model                 = $Model
                    timeIntervalInSeconds = $TimeIntervalInSeconds
                    hashFunction          = $HashFunction
                }
                # Without -SecretFormat the format is detected, as for -Tokens input
                if ($PSBoundParameters.ContainsKey('SecretFormat')) { $simple.secretFormat = $SecretFormat }
                if ($DisplayName) { $simple.displayName = $DisplayName }
                if ($simpleAssigneeId) { $simple.assignTo = @{ id = $simpleAssigneeId } }
                $inputItems.Add($simple)
            }
            default {
                foreach ($item in $Tokens) { $inputItems.Add($item) }
            }
        }
    }

    end {
        if ($skipProcessing) {
            return $null
        }

        if ($simpleUserError) {
            Write-Error "Token not added: $simpleUserError"
            return $results
        }

        # One inventory read for duplicate detection. Graph also rejects duplicates, but checking first
        # keeps a single duplicate from failing a whole bulk batch.
        $existingSerials = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        $inventoryKnown = $false
        try {
            foreach ($existing in (Invoke-MgGraphPagedRequest -Uri $baseEndpoint)) {
                [void]$existingSerials.Add("$($existing.serialNumber)")
            }
            $inventoryKnown = $true
        }
        catch {
            Write-Warning "Failed to retrieve existing tokens for duplicate checking: $(Get-OATHGraphErrorMessage -ErrorRecord $_)"
        }

        $requests = [System.Collections.Generic.List[object]]::new()
        $seenSerials = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($item in $inputItems) {
            $processedCount++
            try {
                $request = ConvertTo-OATHDeviceRequest -Item $item
            }
            catch {
                Write-Warning "Token #$processedCount skipped: $_"
                $failedCount++
                continue
            }

            if ($existingSerials.Contains($request.serialNumber)) {
                Write-Warning "Token with serial number $($request.serialNumber) already exists"
                $skippedCount++
                continue
            }
            if (-not $seenSerials.Add($request.serialNumber)) {
                Write-Warning "Token with serial number $($request.serialNumber) appears more than once in the input; skipping the duplicate"
                $skippedCount++
                continue
            }
            $requests.Add($request)
        }

        # A lone token uses the single-item POST; several use bulk create (which also supports assignTo)
        $single = @()
        $bulk = @($requests)
        if ($bulk.Count -eq 1) {
            $single = $bulk
            $bulk = @()
        }

        $batchSize = $Script:OATHBulkBatchSize
        if (-not $batchSize -or $batchSize -lt 1) { $batchSize = 50 }

        for ($offset = 0; $offset -lt $bulk.Count; $offset += $batchSize) {
            $batch = @($bulk[$offset..([Math]::Min($offset + $batchSize, $bulk.Count) - 1)])
            $value = for ($i = 0; $i -lt $batch.Count; $i++) {
                $entry = [ordered]@{ '@contentId' = "$($i + 1)" }
                foreach ($key in $batch[$i].Keys) { $entry[$key] = $batch[$i][$key] }
                $entry
            }
            $body = [ordered]@{ '@context' = '#$delta'; value = @($value) }

            Write-Verbose "Creating $($batch.Count) tokens in one bulk request"
            $response = $null
            try {
                $response = Invoke-MgGraphWithErrorHandling -Method PATCH -Uri $baseEndpoint -Body $body
            }
            catch {
                # The request may have succeeded server-side even if the gateway timed out, so check which
                # tokens exist before retrying the rest one at a time
                $bulkAmbiguous = Test-AmbiguousFailure -ErrorRecord $_
                $next = if ($bulkAmbiguous) { 'Checking which were created and retrying the rest one at a time.' } else { 'Retrying them one at a time.' }
                Write-Warning "Bulk create of $($batch.Count) tokens failed ($(Get-OATHGraphErrorMessage -ErrorRecord $_)). $next"
                foreach ($request in $batch) {
                    $existing = if ($bulkAmbiguous) { Find-CreatedToken -Request $request -Ambiguous } else { $null }
                    if ($existing) {
                        Write-AddedToken -Request $request
                        $successCount++
                        $results.Add($existing)
                        continue
                    }
                    $added = Add-SingleToken -Request $request
                    if ($added) { $successCount++; $results.Add($added) } else { $failedCount++ }
                }
                continue
            }

            # Graph returns one entry per item, in order. Failed items carry a DataModificationException.
            $created = @($response.value)
            for ($i = 0; $i -lt $batch.Count; $i++) {
                $request = $batch[$i]
                $match = $created | Where-Object { $_.serialNumber -ceq $request.serialNumber -and $_.id } | Select-Object -First 1
                if ($match) {
                    Write-AddedToken -Request $request
                    $successCount++
                    $results.Add($match)
                    continue
                }

                $entry = if ($created.Count -eq $batch.Count) { $created[$i] } else { $null }
                $failure = if ($entry) { $entry.'@Core.DataModificationException' } else { $null }
                $recovered = if ($failure -and $failure.info.code -eq 'oathTokenNotUnique') { Find-CreatedToken -Request $request } else { $null }
                if ($recovered) {
                    # Only possible if the same request reached Graph twice; the first one created it
                    Write-Verbose "Token $($request.serialNumber) was reported as a duplicate but didn't exist before this run; treating it as created."
                    Write-AddedToken -Request $request
                    $successCount++
                    $results.Add($recovered)
                }
                elseif ($failure) {
                    $code = $failure.info.code
                    $reason = if ($code -eq 'oathTokenNotUnique') {
                        "A token with this serial number or secret key already exists. Serial numbers and secret keys must be unique in the tenant."
                    } else {
                        "$(("$($failure.info.message)" -replace '\s+', ' ').Trim()) (HTTP $($failure.responseCode)$(if ($code) { ", $code" }))"
                    }
                    Write-Warning "Failed to add token with serial number $($request.serialNumber): $reason"
                    $failedCount++
                }
                else {
                    Write-Verbose "Bulk response didn't include $($request.serialNumber); retrying it on its own"
                    $added = Add-SingleToken -Request $request
                    if ($added) { $successCount++; $results.Add($added) } else { $failedCount++ }
                }
            }
        }

        foreach ($request in $single) {
            $added = Add-SingleToken -Request $request
            if ($added) { $successCount++; $results.Add($added) } else { $failedCount++ }
        }

        Write-Host "`nToken Addition Summary:" -ForegroundColor Cyan
        Write-Host "  Total Processed: $processedCount" -ForegroundColor White
        Write-Host "  Successfully Added: $successCount" -ForegroundColor Green
        Write-Host "  Skipped (Already Exists): $skippedCount" -ForegroundColor Yellow
        Write-Host "  Failed: $failedCount" -ForegroundColor Red

        return $results
    }
}

# Add alias for backward compatibility - only if it doesn't already exist
if (-not (Get-Alias -Name 'Add-HardwareOathToken' -ErrorAction SilentlyContinue)) {
    New-Alias -Name 'Add-HardwareOathToken' -Value 'Add-OATHToken'
}
