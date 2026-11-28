<#
.SYNOPSIS
    Removes every test token (manufacturer "OATHTest") from the connected tenant, unassigning first.
#>
[CmdletBinding()]
param(
    [string]$Manufacturer = 'OATHTest'
)

$base = 'https://graph.microsoft.com/beta/directory/authenticationMethodDevices/hardwareOathDevices'
$filter = [uri]::EscapeDataString("manufacturer eq '$($Manufacturer -replace "'", "''")'")
$uri = "$base`?`$filter=$filter"
$tokens = [System.Collections.Generic.List[object]]::new()
while ($uri) {
    $page = Invoke-MgGraphRequest -Method GET -Uri $uri
    if ($page.value) { $tokens.AddRange(@($page.value)) }
    $uri = $page.'@odata.nextLink'
}

$removed = 0
foreach ($token in $tokens) {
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
