BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../OATHTokens/OATHTokens.psd1') -Force
}

Describe 'Import-OATHToken input shapes' {
    BeforeEach {
        Mock Test-MgConnection -ModuleName OATHTokens { $true }
        Mock Get-MgUserByIdentifier -ModuleName OATHTokens { @{ id = '11111111-1111-1111-1111-111111111111'; userPrincipalName = $Identifier } }
        Mock Add-OATHToken -ModuleName OATHTokens {
            $global:ImportAdded = @($Tokens)
            @($Tokens | ForEach-Object { @{ id = [guid]::NewGuid().ToString(); serialNumber = $_.serialNumber; status = 'available' } })
        }
        Mock Set-OATHTokenUser -ModuleName OATHTokens { $true }
        Mock Set-OATHTokenActive -ModuleName OATHTokens { [PSCustomObject]@{ Success = $true } }
        $global:ImportAdded = $null
    }

    AfterAll {
        Remove-Variable -Name ImportAdded -Scope Global -ErrorAction SilentlyContinue
    }

    It 'imports <Name>' -ForEach @(
        @{ Name = 'an array of hashtables'; Data = @(@{ serialNumber = 'H1'; secretKey = 'JBSWY3DPEHPK3PXP' }, @{ serialNumber = 'H2'; secretKey = 'JBSWY3DPEHPK3PXQ' }) }
        @{ Name = 'a single hashtable'; Data = @{ serialNumber = 'H1'; secretKey = 'JBSWY3DPEHPK3PXP' } }
        @{ Name = 'a hashtable with an inventory list'; Data = @{ inventory = @(@{ serialNumber = 'H1'; secretKey = 'JBSWY3DPEHPK3PXP' }) } }
        @{ Name = 'an array of PSCustomObjects'; Data = @([PSCustomObject]@{ serialNumber = 'P1'; secretKey = 'JBSWY3DPEHPK3PXP' }) }
        @{ Name = 'a PSCustomObject with an inventory list'; Data = [PSCustomObject]@{ inventory = @([PSCustomObject]@{ serialNumber = 'P1'; secretKey = 'JBSWY3DPEHPK3PXP' }) } }
        @{ Name = 'keys in any case'; Data = @(@{ SerialNumber = 'C1'; SECRETKEY = 'JBSWY3DPEHPK3PXP'; TimeInterval = 60; HashFunction = 'hmacsha256' }) }
    ) {
        $result = @(Import-OATHToken -InputObject $Data -Force -ErrorAction SilentlyContinue -ErrorVariable err 6>$null)
        $err | Should -BeNullOrEmpty
        $result | Should -Not -Contain $false
        $result.Count | Should -BeGreaterThan 0
        $global:ImportAdded.Count | Should -Be $result.Count
        $global:ImportAdded[0].serialNumber | Should -Not -BeNullOrEmpty
        $global:ImportAdded[0].secretKey | Should -Not -BeNullOrEmpty
    }

    It 'maps optional fields from hashtables' {
        $null = Import-OATHToken -InputObject @(@{ serialNumber = 'O1'; secretKey = 'abcdef0123456789'; secretFormat = 'hex'; manufacturer = 'Acme'; model = 'T1'; displayName = 'Desk'; timeIntervalInSeconds = 60; hashFunction = 'hmacsha256' }) -Force 6>$null
        $t = $global:ImportAdded[0]
        $t.manufacturer | Should -Be 'Acme'
        $t.model | Should -Be 'T1'
        $t.displayName | Should -Be 'Desk'
        $t.timeIntervalInSeconds | Should -Be 60
        $t.hashFunction | Should -Be 'hmacsha256'
        $t.secretFormat | Should -Be 'hex'
    }

    It 'assigns and activates hashtable tokens that ask for it (the commands.md example)' {
        $null = Import-OATHToken -InputObject @(@{ serialNumber = 'TK-1'; secretKey = 'JBSWY3DPEHPK3PXP'; assignTo = @{ id = 'user@example.com' }; activate = $true }) -Force 6>$null
        $global:ImportAdded[0].Contains('assignTo') | Should -BeFalse -Because 'tokens that will be activated are created unassigned, then assigned and activated in one call'
        Should -Invoke Set-OATHTokenActive -ModuleName OATHTokens -Times 1 -Exactly -ParameterFilter { $UserId -eq '11111111-1111-1111-1111-111111111111' -and $Secret -eq 'JBSWY3DPEHPK3PXP' }
        Should -Invoke Set-OATHTokenUser -ModuleName OATHTokens -Times 0
    }

    It 'assigns on creation when only assignTo is given' {
        $null = Import-OATHToken -InputObject @(@{ serialNumber = 'TK-2'; secretKey = 'JBSWY3DPEHPK3PXP'; assignTo = @{ id = '22222222-2222-2222-2222-222222222222' } }) -Force 6>$null
        $global:ImportAdded[0].assignTo.id | Should -Be '22222222-2222-2222-2222-222222222222'
    }

    It 'processes an assignments list given as hashtables' {
        $result = Import-OATHToken -InputObject @{ assignments = @(@{ tokenId = '33333333-3333-3333-3333-333333333333'; userId = 'user@example.com' }) } -Force 6>$null
        $result | Should -BeTrue
        Should -Invoke Set-OATHTokenUser -ModuleName OATHTokens -Times 1 -Exactly -ParameterFilter { $TokenId -eq '33333333-3333-3333-3333-333333333333' }
    }

    It 'reports an item without a serial number' {
        $null = Import-OATHToken -InputObject @(@{ secretKey = 'JBSWY3DPEHPK3PXP' }) -Force -ErrorAction SilentlyContinue -ErrorVariable err 6>$null
        ($err -join ' ') | Should -Match "Item #1 is missing required 'serialNumber'"
    }

    It 'imports JSON and CSV files' {
        $json = Join-Path $TestDrive 'tokens.json'
        @{ inventory = @(@{ serialNumber = 'J1'; secretKey = 'JBSWY3DPEHPK3PXP' }) } | ConvertTo-Json -Depth 5 | Set-Content $json
        @(Import-OATHToken -FilePath $json -Force 6>$null).Count | Should -Be 1

        $csv = Join-Path $TestDrive 'tokens.csv'
        @([PSCustomObject]@{ serialNumber = 'V1'; secretKey = 'JBSWY3DPEHPK3PXP' }) | Export-Csv -Path $csv -NoTypeInformation
        @(Import-OATHToken -FilePath $csv -Force 6>$null).Count | Should -Be 1
    }
}
