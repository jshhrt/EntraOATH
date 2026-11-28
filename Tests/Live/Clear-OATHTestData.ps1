<#
.SYNOPSIS
    Removes every test token (manufacturer "OATHTest" or serial starting "ZZT-") from the connected tenant, unassigning first.
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$Manufacturer = 'OATHTest',
    [string]$SerialPrefix = 'ZZT-'
)

$base = 'https://graph.microsoft.com/beta/directory/authenticationMethodDevices/hardwareOathDevices'

# Test tokens have manufacturer "OATHTest", or a "ZZT-" serial (the menu tests create tokens with the default manufacturer)
$filters = @(
    "manufacturer eq '$($Manufacturer -replace "'", "''")'",
    "startswith(serialNumber,'$($SerialPrefix -replace "'", "''")')"
)
$tokens = [System.Collections.Generic.Dictionary[string, object]]::new()
foreach ($filter in $filters) {
    $uri = "$base`?`$filter=$([uri]::EscapeDataString($filter))"
    while ($uri) {
        $page = Invoke-MgGraphRequest -Method GET -Uri $uri
        foreach ($item in @($page.value)) { $tokens[$item.id] = $item }
        $uri = $page.'@odata.nextLink'
    }
}
$tokens = @($tokens.Values)

$removed = 0
foreach ($token in $tokens) {
    if (-not $PSCmdlet.ShouldProcess("Test token $($token.serialNumber) ($($token.id))", 'Unassign and delete')) { continue }
    try {
        if ($token.assignedTo.id) {
            Invoke-MgGraphRequest -Method DELETE -Uri "https://graph.microsoft.com/beta/users/$($token.assignedTo.id)/authentication/hardwareOathMethods/$($token.id)" | Out-Null
        }
        Invoke-MgGraphRequest -Method DELETE -Uri "$base/$($token.id)" | Out-Null
        $removed++
    }
    catch {
        Write-Warning "Could not remove test token $($token.serialNumber) ($($token.id)): $_"
    }
}
Write-Host "Removed $removed of $($tokens.Count) test tokens."
