<#
.SYNOPSIS
    Internal helpers shared by the OATH token cmdlets
.NOTES
    These functions are not exported by the module and are for internal use only.
#>

# Tokens per bulk-create request (PATCH on the hardwareOathDevices collection). Graph takes roughly
# 0.7 seconds per token and the gateway times out (504) on large batches - a 100-token batch timed
# out in testing even though every token was created - so keep batches small.
$Script:OATHBulkBatchSize = 20

function Get-OATHDevicesUri {
    param([string]$ApiVersion = 'beta')
    return "https://graph.microsoft.com/$ApiVersion/directory/authenticationMethodDevices/hardwareOathDevices"
}

function Get-OATHUserMethodsUri {
    param(
        [Parameter(Mandatory = $true)][string]$UserId,
        [string]$ApiVersion = 'beta'
    )
    return "https://graph.microsoft.com/$ApiVersion/users$(ConvertTo-UserPathSegment -Identifier $UserId)/authentication/hardwareOathMethods"
}

function ConvertTo-OATHTokenObject {
    <#
    .SYNOPSIS
        Converts a Graph hardwareOathDevices item (or a per-user hardwareOathMethods item) into an OATHToken object.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory = $true, ValueFromPipeline = $true)]
        [AllowNull()]
        $InputObject
    )

    process {
        if ($null -eq $InputObject) { return }

        # Per-user methods wrap the device: { id, lastUsedDateTime, device: { ... } }
        $raw = if ($InputObject.device) { $InputObject.device } else { $InputObject }

        [PSCustomObject]@{
            PSTypeName     = 'OATHToken'
            Id             = $raw.id
            SerialNumber   = $raw.serialNumber
            DisplayName    = $raw.displayName
            Manufacturer   = $raw.manufacturer
            Model          = $raw.model
            Status         = $raw.status
            HashFunction   = $raw.hashFunction
            TimeInterval   = $raw.timeIntervalInSeconds
            LastUsed       = if ($raw.lastUsedDateTime) { [datetime]$raw.lastUsedDateTime } else { $null }
            AssignedToId   = $raw.assignedTo.id
            AssignedToName = $raw.assignedTo.displayName
            # Graph doesn't return these today; kept for compatibility
            AssignedToUpn  = $raw.assignedTo.userPrincipalName
            Created        = if ($raw.createdDateTime) { [datetime]$raw.createdDateTime } else { $null }
            RawObject      = $raw
        }
    }
}

function Find-OATHTokenBySerial {
    <#
    .SYNOPSIS
        Returns the raw Graph tokens whose serial number exactly matches (case-sensitive), using a server-side filter.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$SerialNumber,

        [Parameter()]
        [string]$ApiVersion = 'beta'
    )

    $serial = "$SerialNumber".Trim()
    if (-not $serial) {
        throw "Serial number cannot be empty."
    }

    $filter = "serialNumber eq $(ConvertTo-ODataLiteral -Value $serial)"
    $uri = "$(Get-OATHDevicesUri -ApiVersion $ApiVersion)?`$filter=$([uri]::EscapeDataString($filter))"
    $items = Invoke-MgGraphPagedRequest -Uri $uri

    # Graph matches case-sensitively; re-check locally so behaviour stays exact if that ever changes
    return ,@($items | Where-Object { $_.serialNumber -ceq $serial })
}

function Resolve-OATHToken {
    <#
    .SYNOPSIS
        Resolves exactly one token by ID or serial number and returns it as an OATHToken object. Throws otherwise.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter()]
        [string]$TokenId,

        [Parameter()]
        [string]$SerialNumber,

        [Parameter()]
        [string]$ApiVersion = 'beta'
    )

    $hasId = -not [string]::IsNullOrWhiteSpace($TokenId)
    $hasSerial = $PSBoundParameters.ContainsKey('SerialNumber')

    if ($hasId -eq $hasSerial) {
        throw "Specify either -TokenId or -SerialNumber."
    }

    if ($hasId) {
        $id = $TokenId.Trim()
        if (-not (Test-OATHTokenId -TokenId $id)) {
            throw "Invalid token ID format: $id"
        }
        try {
            $raw = Invoke-MgGraphWithErrorHandling -Uri "$(Get-OATHDevicesUri -ApiVersion $ApiVersion)/$id"
        }
        catch {
            if ($_.Exception.Data['StatusCode'] -eq 404) {
                throw "Token not found with ID: $id"
            }
            throw (Get-OATHGraphErrorMessage -ErrorRecord $_)
        }
        return ConvertTo-OATHTokenObject -InputObject $raw
    }

    $found = Find-OATHTokenBySerial -SerialNumber $SerialNumber -ApiVersion $ApiVersion
    $serial = $SerialNumber.Trim()
    if ($found.Count -eq 0) {
        throw "No token found with serial number: $serial (serial numbers are case-sensitive)"
    }
    if ($found.Count -gt 1) {
        throw "Multiple tokens found with serial number $serial ($(@($found.id) -join ', ')). Use -TokenId instead."
    }
    return ConvertTo-OATHTokenObject -InputObject $found[0]
}

function New-OATHVerificationCode {
    <#
    .SYNOPSIS
        Generates the current 6-digit code for a token from its secret, using the token's time interval and hash function.
    .NOTES
        Never writes the secret or the code to any stream.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Secret,

        [Parameter()]
        [ValidateSet('Base32', 'Hex', 'Text')]
        [string]$SecretFormat = 'Base32',

        [Parameter()]
        [int]$TimeInterval = 30,

        [Parameter()]
        [string]$HashFunction = 'hmacsha1'
    )

    $base32 = ConvertTo-Base32 -InputString $Secret -InputFormat $SecretFormat -ErrorAction Stop
    if (-not $base32) {
        throw "Failed to convert the secret from $SecretFormat to Base32."
    }

    $algorithm = switch ($HashFunction) {
        'hmacsha256' { 'SHA256' }
        default { 'SHA1' }
    }
    if ($TimeInterval -le 0) { $TimeInterval = 30 }

    $code = Get-TOTP -Secret $base32 -TimeStep $TimeInterval -Algorithm $algorithm -Digits 6 -ErrorAction Stop
    if ("$code" -notmatch '^\d{6}$') {
        throw "Failed to generate a 6-digit verification code from the secret."
    }
    return "$code"
}

function Get-OATHItemValue {
    # Reads a property from a hashtable or PSObject, returning $null when it is absent
    param($InputObject, [string]$Name)

    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) { return $InputObject[$Name] }
        return $null
    }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($property) { return $property.Value }
    return $null
}

function Resolve-OATHSecretFormat {
    <#
    .SYNOPSIS
        Returns Base32, Hex or Text for a secret, from an explicit format or by detection.
    .NOTES
        Detection: uppercase Base32 alphabet -> Base32; valid even-length hex -> Hex (as in earlier
        versions); lowercase Base32 alphabet -> Base32. Anything else needs an explicit format.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$Secret,
        [Parameter()][AllowEmptyString()][AllowNull()][string]$Format
    )

    if ($Format) {
        switch ($Format.Trim().ToLowerInvariant()) {
            'base32' { return 'Base32' }
            'hex' { return 'Hex' }
            'text' { return 'Text' }
            default { throw "Unsupported secret format '$Format'. Use base32, hex or text." }
        }
    }

    $value = $Secret -replace '\s', ''
    if ($value -cmatch '^[A-Z2-7]+=*$') { return 'Base32' }
    if ($value -match '^[0-9a-fA-F]+$' -and $value.Length % 2 -eq 0) { return 'Hex' }
    if ($value -match '^[A-Za-z2-7]+=*$') { return 'Base32' }
    throw "Can't tell the secret key's format. Set secretFormat (or -SecretFormat) to base32, hex or text."
}
