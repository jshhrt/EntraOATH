<#
.SYNOPSIS
    Gets OATH hardware tokens from Microsoft Entra ID
.DESCRIPTION
    Retrieves OATH hardware tokens from Microsoft Entra ID via the Microsoft Graph API.
    Can filter by status, ID, serial number, or user assignment. Filters are applied by Graph
    where possible, so large tenants don't download the whole inventory.
.PARAMETER TokenId
    The ID of a specific token to retrieve
.PARAMETER SerialNumber
    Filter tokens by serial number. Matching is case-sensitive. Supports wildcards (* ? []);
    a trailing * (for example "1234*") is filtered by Graph, other patterns are matched locally.
.PARAMETER UserId
    Filter tokens assigned to a specific user (object ID or UPN)
.PARAMETER Methods
    With -UserId, read the user's hardware OATH methods (/users/{id}/authentication/hardwareOathMethods)
    instead of filtering the inventory. Useful when you have per-user permissions but not inventory permissions.
.PARAMETER Status
    Filter tokens by status (available, assigned, activated, failedActivation)
.PARAMETER IncludeAll
    Include all tokens regardless of status
.PARAMETER AvailableOnly
    Only include tokens that are available (not assigned)
.PARAMETER AssignedOnly
    Only include tokens that are assigned to users but not activated
.PARAMETER ActivatedOnly
    Only include tokens that are activated
.PARAMETER FailedActivationOnly
    Only include tokens whose last activation attempt failed
.PARAMETER ApiVersion
    The Microsoft Graph API version to use. Defaults to 'beta' (hardware OATH is not in v1.0).
.EXAMPLE
    Get-OATHToken
    Gets all hardware OATH tokens in the tenant
.EXAMPLE
    Get-OATHToken -TokenId "00000000-0000-0000-0000-000000000000"
    Gets a specific token by ID
.EXAMPLE
    Get-OATHToken -SerialNumber "1234*"
    Gets all tokens with serial numbers starting with "1234"
.EXAMPLE
    Get-OATHToken -UserId "user@contoso.com"
    Gets all tokens assigned to the specified user
.EXAMPLE
    Get-OATHToken -Status failedActivation
    Gets tokens whose activation failed, for example because of a wrong code
.NOTES
    Requires Microsoft.Graph.Authentication and these permissions:
    - Policy.ReadWrite.AuthenticationMethod (or Policy.Read.All for read-only use)
    - User.Read.All (for -UserId)
    - UserAuthenticationMethod.Read.All (for -UserId -Methods)
#>

function Get-OATHToken {
    [CmdletBinding(DefaultParameterSetName = 'All')]
    [OutputType([PSCustomObject[]])]
    param(
        [Parameter(ParameterSetName = 'ById', Mandatory = $true)]
        [string]$TokenId,

        [Parameter(ParameterSetName = 'BySerial')]
        [string]$SerialNumber,

        [Parameter(ParameterSetName = 'ByUser')]
        [string]$UserId,

        [Parameter(ParameterSetName = 'ByUser')]
        [switch]$Methods,

        [Parameter(ParameterSetName = 'ByStatus')]
        [ValidateSet('available', 'assigned', 'activated', 'failedActivation')]
        [string]$Status,

        [Parameter(ParameterSetName = 'All')]
        [switch]$IncludeAll,

        [Parameter(ParameterSetName = 'ByStatus')]
        [switch]$AvailableOnly,

        [Parameter(ParameterSetName = 'ByStatus')]
        [switch]$AssignedOnly,

        [Parameter(ParameterSetName = 'ByStatus')]
        [switch]$ActivatedOnly,

        [Parameter(ParameterSetName = 'ByStatus')]
        [switch]$FailedActivationOnly,

        [Parameter()]
        [string]$ApiVersion = "beta"
    )

    begin {
        $skipProcessing = -not (Test-MgConnection)
        $baseEndpoint = Get-OATHDevicesUri -ApiVersion $ApiVersion

        function Get-FilteredTokens([string]$Filter) {
            $uri = if ($Filter) { "$baseEndpoint`?`$filter=$([uri]::EscapeDataString($Filter))" } else { $baseEndpoint }
            return Invoke-MgGraphPagedRequest -Uri $uri
        }
    }

    process {
        if ($skipProcessing) {
            return $null
        }

        try {
            if ($PSCmdlet.ParameterSetName -eq 'ById') {
                return Resolve-OATHToken -TokenId $TokenId -ApiVersion $ApiVersion
            }

            $items = switch ($PSCmdlet.ParameterSetName) {
                'BySerial' {
                    $serial = "$SerialNumber".Trim()
                    if (-not $serial) {
                        # Never fall back to the whole inventory: a blank cell piped into Remove-OATHToken
                        # would otherwise delete every unassigned token
                        throw "Serial number cannot be empty. Omit -SerialNumber to list all tokens."
                    }
                    if (-not [System.Management.Automation.WildcardPattern]::ContainsWildcardCharacters($serial)) {
                        Find-OATHTokenBySerial -SerialNumber $serial -ApiVersion $ApiVersion
                    }
                    else {
                        $prefix = $serial.TrimEnd('*')
                        $candidates = if ($serial.EndsWith('*') -and $prefix -and -not [System.Management.Automation.WildcardPattern]::ContainsWildcardCharacters($prefix)) {
                            Get-FilteredTokens "startswith(serialNumber,$(ConvertTo-ODataLiteral -Value $prefix))"
                        }
                        else {
                            Get-FilteredTokens
                        }
                        $candidates | Where-Object { $_.serialNumber -clike $serial }
                    }
                }
                'ByUser' {
                    $user = Get-MgUserByIdentifier -Identifier $UserId -ApiVersion $ApiVersion
                    if ($Methods) {
                        Invoke-MgGraphPagedRequest -Uri (Get-OATHUserMethodsUri -UserId $user.id -ApiVersion $ApiVersion)
                    }
                    else {
                        Get-FilteredTokens "assignedTo/id eq $(ConvertTo-ODataLiteral -Value $user.id)"
                    }
                }
                'ByStatus' {
                    # ValidateSet accepts any casing; send Graph the canonical enum spelling
                    $statusFilter = if ($Status) { @('available', 'assigned', 'activated', 'failedActivation') | Where-Object { $_ -eq $Status } | Select-Object -First 1 }
                                    elseif ($AvailableOnly) { 'available' }
                                    elseif ($AssignedOnly) { 'assigned' }
                                    elseif ($ActivatedOnly) { 'activated' }
                                    elseif ($FailedActivationOnly) { 'failedActivation' }
                    if ($statusFilter) {
                        Get-FilteredTokens "status eq $(ConvertTo-ODataLiteral -Value $statusFilter)"
                    }
                    else {
                        Get-FilteredTokens
                    }
                }
                default {
                    Get-FilteredTokens
                }
            }

            # Guard against a $null result being treated as one pipeline item
            if (-not $items) {
                return @()
            }

            return @($items) | ConvertTo-OATHTokenObject
        }
        catch {
            $reason = if ($_.Exception.Data['StatusCode']) { Get-OATHGraphErrorMessage -ErrorRecord $_ } else { "$_" }
            Write-Error "Error retrieving OATH tokens: $reason"
        }
    }
}

# Add type formatting for better console display
Update-TypeData -TypeName 'OATHToken' -DefaultDisplayPropertySet Id, SerialNumber, DisplayName, Status, AssignedToName -ErrorAction SilentlyContinue

# Add alias for backward compatibility - only if it doesn't already exist
if (-not (Get-Alias -Name 'Get-HardwareOathTokens' -ErrorAction SilentlyContinue)) {
    New-Alias -Name 'Get-HardwareOathTokens' -Value 'Get-OATHToken'
}
