BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../OATHTokens/OATHTokens.psd1') -Force
}

Describe '-WhatIf is honoured even with -Force' {
    BeforeEach {
        Mock Test-MgConnection -ModuleName OATHTokens { $true }
        Mock Get-MgUserByIdentifier -ModuleName OATHTokens { @{ id = '11111111-1111-1111-1111-111111111111'; displayName = 'U' } }
        Mock Resolve-OATHToken -ModuleName OATHTokens {
            [PSCustomObject]@{ Id = '22222222-2222-2222-2222-222222222222'; SerialNumber = 'S1'; Status = $global:TokenStatus; AssignedToId = $global:TokenOwner; AssignedToName = 'U' }
        }
        Mock Invoke-MgGraphWithErrorHandling -ModuleName OATHTokens { @{} }
        Mock Add-OATHToken -ModuleName OATHTokens { @() }
        $global:TokenStatus = 'available'
        $global:TokenOwner = $null
    }

    AfterAll {
        Remove-Variable -Name TokenStatus, TokenOwner -Scope Global -ErrorAction SilentlyContinue
    }

    It 'Remove-OATHToken -Force -WhatIf deletes nothing' {
        Remove-OATHToken -TokenId '22222222-2222-2222-2222-222222222222' -Force -WhatIf -WarningVariable w 6>$null | Should -BeFalse
        Should -Invoke Invoke-MgGraphWithErrorHandling -ModuleName OATHTokens -Times 0
        $w | Should -BeNullOrEmpty -Because 'a preview is not a cancellation'
    }

    It 'Remove-OATHToken -UnassignFirst -Force -WhatIf neither unassigns nor deletes' {
        $global:TokenOwner = '11111111-1111-1111-1111-111111111111'
        $null = Remove-OATHToken -TokenId '22222222-2222-2222-2222-222222222222' -UnassignFirst -Force -WhatIf 6>$null
        Should -Invoke Invoke-MgGraphWithErrorHandling -ModuleName OATHTokens -Times 0
    }

    It 'Remove-OATHToken -Force still deletes without prompting' {
        Remove-OATHToken -TokenId '22222222-2222-2222-2222-222222222222' -Force 6>$null | Should -BeTrue
        Should -Invoke Invoke-MgGraphWithErrorHandling -ModuleName OATHTokens -Times 1 -Exactly -ParameterFilter { $Method -eq 'DELETE' }
    }

    It 'Disable-OATHToken -Force -WhatIf does not deactivate' {
        $global:TokenStatus = 'activated'
        $global:TokenOwner = '11111111-1111-1111-1111-111111111111'
        $r = Disable-OATHToken -TokenId '22222222-2222-2222-2222-222222222222' -Force -WhatIf 6>$null
        $r.Success | Should -BeFalse
        Should -Invoke Invoke-MgGraphWithErrorHandling -ModuleName OATHTokens -Times 0
    }

    It 'Set-OATHTokenUser -Force -WhatIf neither assigns nor unassigns' {
        $null = Set-OATHTokenUser -TokenId '22222222-2222-2222-2222-222222222222' -UserId u -Force -WhatIf 6>$null
        $global:TokenOwner = '11111111-1111-1111-1111-111111111111'
        $null = Set-OATHTokenUser -TokenId '22222222-2222-2222-2222-222222222222' -Unassign -Force -WhatIf 6>$null
        Should -Invoke Invoke-MgGraphWithErrorHandling -ModuleName OATHTokens -Times 0
    }

    It 'Import-OATHToken -Force -WhatIf adds and assigns nothing' {
        $null = Import-OATHToken -InputObject @(@{ serialNumber = 'W1'; secretKey = 'JBSWY3DPEHPK3PXP' }) -Force -WhatIf 6>$null
        $null = Import-OATHToken -InputObject @{ assignments = @(@{ tokenId = '33333333-3333-3333-3333-333333333333'; userId = 'u' }) } -Force -WhatIf 6>$null
        Should -Invoke Add-OATHToken -ModuleName OATHTokens -Times 0
        Should -Invoke Invoke-MgGraphWithErrorHandling -ModuleName OATHTokens -Times 0
    }
}

Describe 'Get-OATHToken filters' {
    BeforeEach {
        Mock Test-MgConnection -ModuleName OATHTokens { $true }
        Mock Invoke-MgGraphPagedRequest -ModuleName OATHTokens { , @(@{ id = '1'; serialNumber = 'S1'; status = 'activated' }) }
    }

    It 'refuses a blank or whitespace -SerialNumber instead of returning every token (<Value>)' -ForEach @(
        @{ Value = ' ' }, @{ Value = '' }, @{ Value = "`t" }
    ) {
        $r = @(Get-OATHToken -SerialNumber $Value -ErrorAction SilentlyContinue -ErrorVariable err)
        $r.Count | Should -Be 0
        "$err" | Should -Match 'cannot be empty'
        Should -Invoke Invoke-MgGraphPagedRequest -ModuleName OATHTokens -Times 0
    }

    It 'sends the canonical status spelling to Graph whatever the input casing' {
        $null = Get-OATHToken -Status ACTIVATED
        $null = Get-OATHToken -Status failedactivation
        Should -Invoke Invoke-MgGraphPagedRequest -ModuleName OATHTokens -ParameterFilter { $Uri -clike '*status%20eq%20%27activated%27' } -Times 1 -Exactly
        Should -Invoke Invoke-MgGraphPagedRequest -ModuleName OATHTokens -ParameterFilter { $Uri -clike '*status%20eq%20%27failedActivation%27' } -Times 1 -Exactly
    }
}
