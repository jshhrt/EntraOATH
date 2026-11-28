<#
    Live tests against a real (dev) tenant. They create tokens with manufacturer "OATHTest",
    assign them to the test users from LiveTestSettings.psd1, and remove everything afterwards.

    Run: Invoke-Pester ./Tests/Live -Tag Live -Output Detailed
#>

BeforeDiscovery {
    $script:LiveSettingsPresent = Test-Path (Join-Path $PSScriptRoot 'LiveTestSettings.psd1')
}

Describe 'OATHTokens live' -Tag 'Live' -Skip:(-not $script:LiveSettingsPresent) {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '../../OATHTokens/OATHTokens.psd1') -Force
        $script:Settings = & (Join-Path $PSScriptRoot 'Connect-OATHTestTenant.ps1') -AppProfile $(if ($env:OATH_TEST_PROFILE) { $env:OATH_TEST_PROFILE } else { 'Full' })
        & (Join-Path $PSScriptRoot 'Clear-OATHTestData.ps1') | Out-Null

        $script:Run = -join ((48..57) + (65..70) | Get-Random -Count 6 | ForEach-Object { [char]$_ })
        $script:Mfr = 'OATHTest'

        function script:New-TestSecret([int]$Bytes = 20) {
            $raw = [byte[]]::new($Bytes)
            [System.Security.Cryptography.RandomNumberGenerator]::Fill($raw)
            $hex = -join ($raw | ForEach-Object { $_.ToString('x2') })
            return [PSCustomObject]@{
                Hex    = $hex
                Base32 = (Convert-Base32 -InputString $hex -InputFormat Hex).TrimEnd('=')
            }
        }
        function script:New-TestSerial([string]$Suffix) { "ZZT-$script:Run-$Suffix" }
        function script:Add-TestToken {
            param([string]$Suffix, [int]$Interval = 30, [string]$Hash = 'hmacsha1')
            $secret = New-TestSecret
            $serial = New-TestSerial $Suffix
            $added = @(Add-OATHToken -SerialNumber $serial -SecretKey $secret.Base32 -Manufacturer $script:Mfr -Model 'Live' `
                    -TimeIntervalInSeconds $Interval -HashFunction $Hash 6>$null)
            if (-not $added -or -not $added[0].id) { throw "Failed to add test token $serial" }
            return [PSCustomObject]@{ Id = $added[0].id; Serial = $serial; Secret = $secret; Interval = $Interval; Hash = $Hash }
        }
        function script:Reset-TestUsers {
            # Unassign every test token from the test users so the 5-method limit never interferes
            $filter = [uri]::EscapeDataString("manufacturer eq '$script:Mfr'")
            $page = Invoke-MgGraphRequest -Method GET -Uri "https://graph.microsoft.com/beta/directory/authenticationMethodDevices/hardwareOathDevices?`$filter=$filter"
            foreach ($t in @($page.value)) {
                if ($t.assignedTo.id) {
                    Invoke-MgGraphRequest -Method DELETE -Uri "https://graph.microsoft.com/beta/users/$($t.assignedTo.id)/authentication/hardwareOathMethods/$($t.id)" | Out-Null
                }
            }
        }
        function script:Wait-Until([scriptblock]$Condition, [int]$TimeoutSeconds = 30) {
            # Graph's inventory reads lag a few seconds behind deletes
            $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
            while (-not (& $Condition)) {
                if ((Get-Date) -gt $deadline) { return $false }
                Start-Sleep -Seconds 2
            }
            return $true
        }
        function script:Get-RawToken([string]$Id) {
            Invoke-MgGraphRequest -Method GET -Uri "https://graph.microsoft.com/beta/directory/authenticationMethodDevices/hardwareOathDevices/$Id"
        }

        $script:U1 = Invoke-MgGraphRequest -Method GET -Uri "https://graph.microsoft.com/beta/users/$([uri]::EscapeDataString($script:Settings.User1))?`$select=id,userPrincipalName,displayName"
        $script:U2 = Invoke-MgGraphRequest -Method GET -Uri "https://graph.microsoft.com/beta/users/$([uri]::EscapeDataString($script:Settings.User2))?`$select=id,userPrincipalName,displayName"
    }

    AfterAll {
        & (Join-Path $PSScriptRoot 'Clear-OATHTestData.ps1') | Out-Null
    }

    Context 'Add-OATHToken' {
        It 'adds a 30-second SHA1 token' {
            $t = Add-TestToken -Suffix 'A30'
            $got = Get-OATHToken -TokenId $t.Id
            $got.SerialNumber | Should -BeExactly $t.Serial
            $got.TimeInterval | Should -Be 30
            $got.HashFunction | Should -Be 'hmacsha1'
            $got.Status | Should -Be 'available'
        }

        It 'adds a 60-second SHA256 token' {
            $t = Add-TestToken -Suffix 'A60' -Interval 60 -Hash hmacsha256
            $got = Get-OATHToken -TokenId $t.Id
            $got.TimeInterval | Should -Be 60
            $got.HashFunction | Should -Be 'hmacsha256'
        }

        It 'accepts PSCustomObject input such as Import-Csv rows, without modifying it' {
            $row = [PSCustomObject]@{ serialNumber = (New-TestSerial 'CSVOBJ'); secretKey = (New-TestSecret).Hex; manufacturer = $script:Mfr; model = 'Live' }
            $before = $row | ConvertTo-Json -Compress
            $added = @($row | Add-OATHToken 6>$null)
            $added.Count | Should -Be 1
            ($row | ConvertTo-Json -Compress) | Should -BeExactly $before
        }

        It 'skips a duplicate serial with a warning' {
            $t = Add-TestToken -Suffix 'DUPSER'
            $added = @(Add-OATHToken -SerialNumber $t.Serial -SecretKey (New-TestSecret).Base32 -Manufacturer $script:Mfr -WarningVariable warn -WarningAction SilentlyContinue 6>$null)
            $added.Count | Should -Be 0
            ($warn -join ' ') | Should -Match 'already exists'
        }

        It 'reports a duplicate secret with a readable message' {
            $t = Add-TestToken -Suffix 'DUPSEC1'
            $added = @(Add-OATHToken -SerialNumber (New-TestSerial 'DUPSEC2') -SecretKey $t.Secret.Base32 -Manufacturer $script:Mfr -WarningVariable warn -WarningAction SilentlyContinue 6>$null)
            $added.Count | Should -Be 0
            ($warn -join ' ') | Should -Match 'must be unique'
        }

        It 'assigns on creation when assignTo holds a UPN' {
            Reset-TestUsers
            $token = @{ serialNumber = (New-TestSerial 'ASSIGNUPN'); secretKey = (New-TestSecret).Base32; manufacturer = $script:Mfr; assignTo = @{ id = $script:Settings.User2 } }
            $added = @(Add-OATHToken -Token $token 6>$null)
            $added.Count | Should -Be 1
            (Get-OATHToken -TokenId $added[0].id).AssignedToId | Should -Be $script:U2.id
        }

        It 'rejects a serial number longer than 32 characters' {
            $added = @(Add-OATHToken -SerialNumber ('ZZT-' + ('X' * 30)) -SecretKey (New-TestSecret).Base32 -Manufacturer $script:Mfr -WarningVariable warn -WarningAction SilentlyContinue 6>$null)
            $added.Count | Should -Be 0
            ($warn -join ' ') | Should -Match 'at most 32'
        }

        It 'bulk-creates tokens and handles one rejected item' {
            $existing = Add-TestToken -Suffix 'XBULKDUP'
            $batch = foreach ($i in 1..12) {
                @{ serialNumber = (New-TestSerial ('BK{0:D2}' -f $i)); secretKey = (New-TestSecret).Base32; manufacturer = $script:Mfr; model = 'Bulk' }
            }
            # Same secret as an existing token: Graph rejects it, which the serial pre-check can't catch
            $batch += @{ serialNumber = (New-TestSerial 'BK13'); secretKey = $existing.Secret.Base32; manufacturer = $script:Mfr; model = 'Bulk' }
            $added = @(Add-OATHToken -Tokens $batch -WarningVariable warn -WarningAction SilentlyContinue 6>$null)
            $added.Count | Should -Be 12
            @(Get-OATHToken -SerialNumber "ZZT-$script:Run-BK*").Count | Should -Be 12
            ($warn -join ' ') | Should -Match 'BK13'
        }
    }

    Context 'Get-OATHToken filters' {
        BeforeAll {
            $script:Upper = Add-TestToken -Suffix 'CASE'
            $secret = New-TestSecret
            $script:LowerSerial = (New-TestSerial 'CASE').ToLowerInvariant()
            $script:LowerId = @(Add-OATHToken -SerialNumber $script:LowerSerial -SecretKey $secret.Base32 -Manufacturer $script:Mfr 6>$null)[0].id
        }

        It 'matches serials exactly and case-sensitively' {
            $upper = @(Get-OATHToken -SerialNumber $script:Upper.Serial)
            $upper.Count | Should -Be 1
            $upper[0].Id | Should -Be $script:Upper.Id
            $lower = @(Get-OATHToken -SerialNumber $script:LowerSerial)
            $lower.Count | Should -Be 1
            $lower[0].Id | Should -Be $script:LowerId
        }

        It 'supports prefix and local wildcards' {
            @(Get-OATHToken -SerialNumber "ZZT-$script:Run-CAS*").Id | Should -Contain $script:Upper.Id
            @(Get-OATHToken -SerialNumber "*-$script:Run-CAS?").Id | Should -Be @($script:Upper.Id)
        }

        It 'filters by status' {
            @(Get-OATHToken -AvailableOnly).Id | Should -Contain $script:Upper.Id
            @(Get-OATHToken -Status activated).Id | Should -Not -Contain $script:Upper.Id
        }

        It 'returns nothing (not an empty object) when no serial matches' {
            @(Get-OATHToken -SerialNumber "ZZT-$script:Run-NOPE").Count | Should -Be 0
        }
    }

    Context 'Set-OATHTokenUser' {
        BeforeAll {
            $script:AssignToken = Add-TestToken -Suffix 'ASSIGN'
        }

        It 'assigns by serial number' {
            Set-OATHTokenUser -SerialNumber $script:AssignToken.Serial -UserId $script:U1.userPrincipalName -Force 6>$null | Should -BeTrue
            (Get-OATHToken -TokenId $script:AssignToken.Id).AssignedToId | Should -Be $script:U1.id
        }

        It 'treats assigning to the same user again as success' {
            Set-OATHTokenUser -TokenId $script:AssignToken.Id -UserId $script:U1.id -Force 6>$null | Should -BeTrue
        }

        It 'refuses a token already assigned to someone else' {
            Set-OATHTokenUser -TokenId $script:AssignToken.Id -UserId $script:U2.id -Force -ErrorAction SilentlyContinue -ErrorVariable err 6>$null | Should -BeFalse
            ($err -join ' ') | Should -Match 'already assigned'
            (Get-OATHToken -TokenId $script:AssignToken.Id).AssignedToId | Should -Be $script:U1.id
        }

        It 'lists the user''s tokens from the inventory and from the user''s methods' {
            @(Get-OATHToken -UserId $script:U1.userPrincipalName).Id | Should -Contain $script:AssignToken.Id
            @(Get-OATHToken -UserId $script:U1.userPrincipalName -Methods).Id | Should -Contain $script:AssignToken.Id
        }

        It 'unassigns by serial number' {
            Set-OATHTokenUser -SerialNumber $script:AssignToken.Serial -Unassign -Force 6>$null | Should -BeTrue
            (Get-OATHToken -TokenId $script:AssignToken.Id).Status | Should -Be 'available'
        }

        It 'assigns to a UPN containing an apostrophe' {
            if (-not $script:Settings.UserQuote) { Set-ItResult -Skipped -Because 'UserQuote is not set in LiveTestSettings.psd1'; return }
            $t = Add-TestToken -Suffix 'QUOTE'
            Set-OATHTokenUser -TokenId $t.Id -UserId $script:Settings.UserQuote -Force 6>$null | Should -BeTrue
            Set-OATHTokenUser -TokenId $t.Id -Unassign -Force 6>$null | Should -BeTrue
        }

        It 'reports the 5-method limit as a failure, never as success' {
            Reset-TestUsers
            $tokens = foreach ($i in 1..6) { Add-TestToken -Suffix "CAP$i" }
            foreach ($t in $tokens[0..4]) {
                Set-OATHTokenUser -TokenId $t.Id -UserId $script:U2.id -Force 6>$null | Should -BeTrue
            }
            Set-OATHTokenUser -TokenId $tokens[5].Id -UserId $script:U2.id -Force -ErrorAction SilentlyContinue -ErrorVariable err 6>$null | Should -BeFalse
            ($err -join ' ') | Should -Match 'maximum of 5'
            (Get-OATHToken -TokenId $tokens[5].Id).Status | Should -Be 'available'

            foreach ($t in $tokens[0..4]) { Set-OATHTokenUser -TokenId $t.Id -Unassign -Force 6>$null | Out-Null }
        }
    }

    Context 'Set-OATHTokenActive' {
        BeforeEach { Reset-TestUsers }

        It 'records a wrong code as failedActivation, then activates with the secret' {
            $t = Add-TestToken -Suffix 'WRONG'
            Set-OATHTokenUser -TokenId $t.Id -UserId $script:U1.id -Force 6>$null | Out-Null

            $bad = Set-OATHTokenActive -TokenId $t.Id -UserId $script:U1.id -VerificationCode '000000' -ErrorAction SilentlyContinue 6>$null
            $bad.Success | Should -BeFalse
            $bad.Reason | Should -Match 'rejected the verification code'
            @(Get-OATHToken -FailedActivationOnly).Id | Should -Contain $t.Id

            $good = Set-OATHTokenActive -TokenId $t.Id -UserId $script:U1.id -Secret $t.Secret.Base32 6>$null
            $good.Success | Should -BeTrue
            $good.Assigned | Should -BeFalse
            (Get-RawToken $t.Id).status | Should -Be 'activated'
        }

        It 'assigns and activates an unassigned token in one call (by ID, with secret)' {
            $t = Add-TestToken -Suffix 'ONECALL'
            $r = Set-OATHTokenActive -TokenId $t.Id -UserId $script:U1.userPrincipalName -Secret $t.Secret.Base32 -DisplayName 'Live one-call' 6>$null
            $r.Success | Should -BeTrue
            $r.Assigned | Should -BeTrue
            $raw = Get-RawToken $t.Id
            $raw.status | Should -Be 'activated'
            $raw.assignedTo.id | Should -Be $script:U1.id
        }

        It 'assigns and activates by serial number with a typed code' {
            $t = Add-TestToken -Suffix 'BYSERIAL'
            $code = Get-TOTP -Secret $t.Secret.Base32
            $r = Set-OATHTokenActive -SerialNumber $t.Serial -UserId $script:U1.id -VerificationCode $code 6>$null
            $r.Success | Should -BeTrue
            (Get-RawToken $t.Id).status | Should -Be 'activated'
        }

        It 'activates a 60-second SHA256 token from its secret' {
            $t = Add-TestToken -Suffix 'SHA256' -Interval 60 -Hash hmacsha256
            $r = Set-OATHTokenActive -TokenId $t.Id -UserId $script:U1.id -Secret $t.Secret.Base32 6>$null
            $r.Success | Should -BeTrue
        }

        It 'activates with a hex secret (Base32 conversion)' {
            $secret = New-TestSecret
            $serial = New-TestSerial 'HEX'
            $id = @(Add-OATHToken -SerialNumber $serial -SecretKey $secret.Hex -SecretFormat Hex -Manufacturer $script:Mfr 6>$null)[0].id
            $r = Set-OATHTokenActive -TokenId $id -UserId $script:U1.id -Secret $secret.Hex -SecretFormat Hex 6>$null
            $r.Success | Should -BeTrue
        }

        It 'activates with a text secret that only uses Base32 characters' {
            $text = 'LIVETEST' + (-join ((65..90) | Get-Random -Count 12 | ForEach-Object { [char]$_ }))
            $serial = New-TestSerial 'TEXT'
            $id = @(Add-OATHToken -SerialNumber $serial -SecretKey $text -SecretFormat Text -Manufacturer $script:Mfr 6>$null)[0].id
            $r = Set-OATHTokenActive -TokenId $id -UserId $script:U1.id -Secret $text -SecretFormat Text 6>$null
            $r.Success | Should -BeTrue
        }

        It 'reports an already-activated token' {
            $t = Add-TestToken -Suffix 'ALREADY'
            (Set-OATHTokenActive -TokenId $t.Id -UserId $script:U1.id -Secret $t.Secret.Base32 6>$null).Success | Should -BeTrue
            $r = Set-OATHTokenActive -TokenId $t.Id -UserId $script:U1.id -Secret $t.Secret.Base32 6>$null
            $r.Success | Should -BeTrue
            $r.AlreadyActivated | Should -BeTrue
        }

        It 'refuses a token assigned to another user' {
            $t = Add-TestToken -Suffix 'OTHER'
            Set-OATHTokenUser -TokenId $t.Id -UserId $script:U2.id -Force 6>$null | Out-Null
            $r = Set-OATHTokenActive -TokenId $t.Id -UserId $script:U1.id -Secret $t.Secret.Base32 -ErrorAction SilentlyContinue 6>$null
            $r.Success | Should -BeFalse
            $r.Reason | Should -Match 'different user'
            (Get-RawToken $t.Id).status | Should -Be 'assigned'
        }

        It 'validates input before calling Graph, even with -ErrorAction SilentlyContinue' {
            $t = Add-TestToken -Suffix 'BADCODE'
            $r = Set-OATHTokenActive -TokenId $t.Id -UserId $script:U1.id -VerificationCode 'abc' -ErrorAction SilentlyContinue 6>$null
            $r.Success | Should -BeFalse
            $r.Reason | Should -Match '6-digit'
            (Get-RawToken $t.Id).status | Should -Be 'available'
        }

        It 'fails clearly for an unknown user' {
            $t = Add-TestToken -Suffix 'NOUSER'
            $r = Set-OATHTokenActive -TokenId $t.Id -UserId "nobody-$script:Run@$($script:Settings.User1.Split('@')[1])" -Secret $t.Secret.Base32 -ErrorAction SilentlyContinue 6>$null
            $r.Success | Should -BeFalse
            $r.Reason | Should -Match 'User not found'
        }

        It 'fails clearly for an unknown serial number' {
            $r = Set-OATHTokenActive -SerialNumber "ZZT-$script:Run-MISSING" -UserId $script:U1.id -VerificationCode '123456' -ErrorAction SilentlyContinue 6>$null
            $r.Success | Should -BeFalse
            $r.Reason | Should -Match 'No token found'
            $r.SerialNumber | Should -Be "ZZT-$script:Run-MISSING"
        }
    }

    Context 'Disable-OATHToken' {
        BeforeEach { Reset-TestUsers }

        It 'deactivates an activated token and leaves it assigned' {
            $t = Add-TestToken -Suffix 'DISABLE'
            (Set-OATHTokenActive -TokenId $t.Id -UserId $script:U1.id -Secret $t.Secret.Base32 6>$null).Success | Should -BeTrue
            $r = Disable-OATHToken -SerialNumber $t.Serial -Force 6>$null
            $r.Success | Should -BeTrue
            $raw = Get-RawToken $t.Id
            $raw.status | Should -Be 'assigned'
            $raw.assignedTo.id | Should -Be $script:U1.id
        }

        It 'does nothing for a token that is not activated' {
            $t = Add-TestToken -Suffix 'DISABLE2'
            Set-OATHTokenUser -TokenId $t.Id -UserId $script:U1.id -Force 6>$null | Out-Null
            $r = Disable-OATHToken -TokenId $t.Id -Force 6>$null
            $r.Success | Should -BeTrue
            $r.AlreadyInactive | Should -BeTrue
        }
    }

    Context 'Remove-OATHToken' {
        BeforeEach { Reset-TestUsers }

        It 'refuses an assigned token without -UnassignFirst' {
            $t = Add-TestToken -Suffix 'RMASSIGNED'
            Set-OATHTokenUser -TokenId $t.Id -UserId $script:U1.id -Force 6>$null | Out-Null
            Remove-OATHToken -TokenId $t.Id -Force -ErrorAction SilentlyContinue -ErrorVariable err 6>$null | Should -BeFalse
            ($err -join ' ') | Should -Match 'UnassignFirst'
            (Get-RawToken $t.Id).id | Should -Be $t.Id
        }

        It 'unassigns and removes with -UnassignFirst' {
            $t = Add-TestToken -Suffix 'RMUNASSIGN'
            (Set-OATHTokenActive -TokenId $t.Id -UserId $script:U1.id -Secret $t.Secret.Base32 6>$null).Success | Should -BeTrue
            Remove-OATHToken -SerialNumber $t.Serial -UnassignFirst -Force -WarningAction SilentlyContinue 6>$null | Should -BeTrue
            Wait-Until { @(Get-OATHToken -SerialNumber $t.Serial).Count -eq 0 } | Should -BeTrue
        }

        It 'removes tokens piped from Get-OATHToken' {
            $before = @(Get-OATHToken -SerialNumber "ZZT-$script:Run-BK*")
            $before.Count | Should -BeGreaterThan 0
            $results = @($before | Remove-OATHToken -Force 6>$null)
            $results | Should -Not -Contain $false
            Wait-Until { @(Get-OATHToken -SerialNumber "ZZT-$script:Run-BK*").Count -eq 0 } | Should -BeTrue
        }
    }

    Context 'Import-OATHToken' {
        BeforeEach { Reset-TestUsers }

        It 'imports an inventory object, assigning and activating where asked' {
            $s1 = New-TestSecret
            $s2 = New-TestSecret
            $data = [PSCustomObject]@{
                inventory = @(
                    [PSCustomObject]@{ serialNumber = (New-TestSerial 'IMP1'); secretKey = $s1.Base32; manufacturer = $script:Mfr; model = 'Import'; assignTo = [PSCustomObject]@{ id = $script:U1.id }; activate = $true }
                    [PSCustomObject]@{ serialNumber = (New-TestSerial 'IMP2'); secretKey = $s2.Hex; manufacturer = $script:Mfr; model = 'Import'; assignTo = [PSCustomObject]@{ id = $script:U1.userPrincipalName } }
                    [PSCustomObject]@{ serialNumber = (New-TestSerial 'IMP3'); secretKey = (New-TestSecret).Base32; manufacturer = $script:Mfr; model = 'Import' }
                )
            }
            $added = @(Import-OATHToken -InputObject $data -Force 6>$null)
            $added.Count | Should -Be 3
            (Get-OATHToken -SerialNumber (New-TestSerial 'IMP1')).Status | Should -Be 'activated'
            $imp2 = Get-OATHToken -SerialNumber (New-TestSerial 'IMP2')
            $imp2.Status | Should -Be 'assigned'
            $imp2.AssignedToId | Should -Be $script:U1.id
            (Get-OATHToken -SerialNumber (New-TestSerial 'IMP3')).Status | Should -Be 'available'
        }

        It 'imports hashtables, as in the commands.md example' {
            $s1 = New-TestSecret
            $tokens = @(
                @{ serialNumber = (New-TestSerial 'HT1'); secretKey = $s1.Base32; manufacturer = $script:Mfr; assignTo = @{ id = $script:Settings.User1 }; activate = $true }
                @{ serialNumber = (New-TestSerial 'HT2'); secretKey = (New-TestSecret).Hex; secretFormat = 'hex'; manufacturer = $script:Mfr }
            )
            $added = @(Import-OATHToken -InputObject $tokens -Force 6>$null)
            $added | Should -Not -Contain $false
            $added.Count | Should -Be 2
            $ht1 = Get-OATHToken -SerialNumber (New-TestSerial 'HT1')
            $ht1.Status | Should -Be 'activated'
            $ht1.AssignedToId | Should -Be $script:U1.id
            (Get-OATHToken -SerialNumber (New-TestSerial 'HT2')).Status | Should -Be 'available'

            $wrapped = @(Import-OATHToken -InputObject @{ inventory = @(@{ serialNumber = (New-TestSerial 'HT3'); secretKey = (New-TestSecret).Base32; manufacturer = $script:Mfr }) } -Force 6>$null)
            $wrapped.Count | Should -Be 1
        }

        It 'imports a CSV file' {
            $path = Join-Path $TestDrive 'tokens.csv'
            @(
                [PSCustomObject]@{ serialNumber = (New-TestSerial 'CSV1'); secretKey = (New-TestSecret).Base32; manufacturer = $script:Mfr; model = 'Csv'; timeIntervalInSeconds = 60; hashFunction = 'hmacsha256' }
                [PSCustomObject]@{ serialNumber = (New-TestSerial 'CSV2'); secretKey = (New-TestSecret).Hex; manufacturer = $script:Mfr; model = 'Csv'; timeIntervalInSeconds = 30; hashFunction = 'hmacsha1' }
            ) | Export-Csv -Path $path -NoTypeInformation
            $added = @(Import-OATHToken -FilePath $path -Force 6>$null)
            $added.Count | Should -Be 2
            (Get-OATHToken -SerialNumber (New-TestSerial 'CSV1')).TimeInterval | Should -Be 60
        }
    }
}
