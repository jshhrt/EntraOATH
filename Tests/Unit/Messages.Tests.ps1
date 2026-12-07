BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../OATHTokens/OATHTokens.psd1') -Force
}

Describe 'Import-OATHToken messages' {
    BeforeEach {
        Mock Test-MgConnection -ModuleName OATHTokens { $true }
        Mock Get-MgUserByIdentifier -ModuleName OATHTokens { @{ id = '11111111-1111-1111-1111-111111111111' } }
        Mock Add-OATHToken -ModuleName OATHTokens { @($Tokens | ForEach-Object { @{ id = '55555555-5555-5555-5555-555555555555'; serialNumber = $_.serialNumber; status = 'available' } }) }
        # The mock body doesn't see the caller's -ErrorAction, so make the error non-terminating
        # explicitly; otherwise a global $ErrorActionPreference = 'Stop' (as in GitHub Actions)
        # turns it into an exception.
        Mock Set-OATHTokenUser -ModuleName OATHTokens { Write-Error 'The user already has the maximum of 5 OATH methods.' -ErrorAction Continue; $false }
    }

    It 'counts a single token as one token in the confirmation' {
        # What-if text goes straight to the host, so run it in a child process and read its output
        $manifest = (Resolve-Path (Join-Path $PSScriptRoot '../../OATHTokens/OATHTokens.psd1')).Path
        $script = @"
Import-Module '$manifest'
. (Get-Module OATHTokens) { function script:Test-MgConnection { `$true } }
Import-OATHToken -InputObject @{ serialNumber = 'ONE'; secretKey = 'JBSWY3DPEHPK3PXP' } -WhatIf
"@
        $out = pwsh -NoProfile -NonInteractive -Command $script 2>&1 | Out-String
        $out | Should -Match 'on target "1 tokens"'
    }

    It 'says why an assignment from an assignments list failed' {
        $null = Import-OATHToken -InputObject @{ assignments = @(@{ tokenId = '33333333-3333-3333-3333-333333333333'; userId = 'u@example.com' }) } -Force -WarningVariable w -WarningAction SilentlyContinue 6>$null
        "$w" | Should -Match 'maximum of 5'
    }
}

Describe 'Remove-OATHToken -UnassignFirst partial failure' {
    It 'says the token was already unassigned when the delete fails' {
        Mock Test-MgConnection -ModuleName OATHTokens { $true }
        Mock Resolve-OATHToken -ModuleName OATHTokens { [PSCustomObject]@{ Id = '22222222-2222-2222-2222-222222222222'; SerialNumber = 'S1'; AssignedToId = '11111111-1111-1111-1111-111111111111'; AssignedToName = 'U' } }
        Mock Invoke-MgGraphWithErrorHandling -ModuleName OATHTokens -ParameterFilter { $Uri -like '*/users/*' } { $null }
        Mock Invoke-MgGraphWithErrorHandling -ModuleName OATHTokens -ParameterFilter { $Uri -notlike '*/users/*' } { throw 'boom' }
        $null = Remove-OATHToken -TokenId '22222222-2222-2222-2222-222222222222' -UnassignFirst -Force -ErrorAction SilentlyContinue -ErrorVariable err -WarningAction SilentlyContinue 6>$null
        "$err" | Should -Match 'already unassigned'
    }
}

Describe 'Test-PublishNeeded' {
    BeforeAll {
        $script:scriptPath = Join-Path $PSScriptRoot '../../.github/scripts/Test-PublishNeeded.ps1'
        $script:manifest = Join-Path $PSScriptRoot '../../OATHTokens/OATHTokens.psd1'
        $script:config = Join-Path $PSScriptRoot '../../psgallery.json'
    }

    It 'fails instead of publishing when the Gallery cannot be reached' {
        Mock Find-Module { throw "No match was found for the specified search criteria and module name '$Name'." }
        Mock Write-Host {}
        { & $script:scriptPath -ManifestPath $script:manifest -ConfigPath $script:config } | Should -Throw "*Couldn't query*"
    }

    It 'publishes a module that is not on a reachable Gallery yet' {
        Mock Find-Module -ParameterFilter { $Name -eq 'PowerShellGet' } { [PSCustomObject]@{ Version = '2.2.5' } }
        Mock Find-Module -ParameterFilter { $Name -ne 'PowerShellGet' } { throw "No match was found for the specified search criteria and module name '$Name'." }
        Mock Write-Host {}
        $env:GITHUB_OUTPUT = $null
        (& $script:scriptPath -ManifestPath $script:manifest -ConfigPath $script:config).Publish | Should -Be ([bool](Get-Content $script:config -Raw | ConvertFrom-Json).publishSettings.publishThisVersion)
    }
}
