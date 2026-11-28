<#
    Live permission tests. They reconnect with the reduced-permission test apps:
      Inventory - no per-user permission: per-user calls must fail clearly and never report success
      Narrow    - UserAuthMethod-HardwareOATH.ReadWrite.All instead of UserAuthenticationMethod.ReadWrite.All
#>

BeforeDiscovery {
    $script:LiveSettingsPresent = Test-Path (Join-Path $PSScriptRoot 'LiveTestSettings.psd1')
}

Describe 'Permission profiles' -Tag 'Live', 'Permissions' -Skip:(-not $script:LiveSettingsPresent) {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '../../OATHTokens/OATHTokens.psd1') -Force
        $script:Connect = Join-Path $PSScriptRoot 'Connect-OATHTestTenant.ps1'
        $script:Settings = & $script:Connect -AppProfile Full
        & (Join-Path $PSScriptRoot 'Clear-OATHTestData.ps1') | Out-Null
        $script:Run = -join ((65..90) | Get-Random -Count 6 | ForEach-Object { [char]$_ })

        function script:New-TestSecret {
            $raw = [byte[]]::new(20)
            [System.Security.Cryptography.RandomNumberGenerator]::Fill($raw)
            (Convert-Base32 -InputString (-join ($raw | ForEach-Object { $_.ToString('x2') })) -InputFormat Hex).TrimEnd('=')
        }
    }

    AfterAll {
        $null = & $script:Connect -AppProfile Full
        & (Join-Path $PSScriptRoot 'Clear-OATHTestData.ps1') | Out-Null
    }

    Context 'Inventory-only app' {
        BeforeAll {
            $null = & $script:Connect -AppProfile Inventory
            $script:Secret = New-TestSecret
            $script:Token = @(Add-OATHToken -SerialNumber "ZZT-$script:Run-INV" -SecretKey $script:Secret -Manufacturer OATHTest -WarningVariable script:ConnWarn -WarningAction SilentlyContinue 6>$null)[0]
        }

        It 'can still manage the inventory, and warns about the missing per-user permission' {
            $script:Token.id | Should -Not -BeNullOrEmpty
            ($script:ConnWarn -join ' ') | Should -Match 'UserAuthenticationMethod.ReadWrite.All or UserAuthMethod-HardwareOATH.ReadWrite.All'
        }

        It 'reports assignment as a 403 failure and leaves the token unassigned' {
            Set-OATHTokenUser -TokenId $script:Token.id -UserId $script:Settings.User1 -Force -ErrorAction SilentlyContinue -ErrorVariable err 6>$null | Should -BeFalse
            ($err -join ' ') | Should -Match 'Access denied \(403\)'
            (Get-OATHToken -TokenId $script:Token.id).Status | Should -Be 'available'
        }

        It 'reports activation as a 403 failure' {
            $r = Set-OATHTokenActive -TokenId $script:Token.id -UserId $script:Settings.User1 -Secret $script:Secret -ErrorAction SilentlyContinue 6>$null
            $r.Success | Should -BeFalse
            $r.Reason | Should -Match 'Access denied \(403\)'
        }
    }

    Context 'Narrow hardware-OATH permission' {
        BeforeAll {
            $null = & $script:Connect -AppProfile Narrow
            $script:Secret = New-TestSecret
            $script:Token = @(Add-OATHToken -SerialNumber "ZZT-$script:Run-NAR" -SecretKey $script:Secret -Manufacturer OATHTest -WarningVariable script:ConnWarn -WarningAction SilentlyContinue 6>$null)[0]
        }

        It 'does not warn about missing permissions' {
            $script:ConnWarn | Should -BeNullOrEmpty
        }

        It 'supports assign, activate, deactivate and unassign' {
            Set-OATHTokenUser -TokenId $script:Token.id -UserId $script:Settings.User1 -Force 6>$null | Should -BeTrue
            (Set-OATHTokenActive -TokenId $script:Token.id -UserId $script:Settings.User1 -Secret $script:Secret 6>$null).Success | Should -BeTrue
            (Disable-OATHToken -TokenId $script:Token.id -Force 6>$null).Success | Should -BeTrue
            Set-OATHTokenUser -TokenId $script:Token.id -Unassign -Force 6>$null | Should -BeTrue
        }
    }
}
