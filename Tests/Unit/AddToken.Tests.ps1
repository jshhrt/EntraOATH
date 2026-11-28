BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../OATHTokens/OATHTokens.psd1') -Force

    # A small in-memory Graph: GET lists or filters by serial, POST creates one token, PATCH bulk-creates.
    # $global:FakeGraph.Mode changes how create requests are answered.
    function global:Reset-FakeGraph {
        $global:FakeGraph = @{
            Tokens   = [System.Collections.Generic.List[object]]::new()
            Requests = [System.Collections.Generic.List[object]]::new()
            Mode     = 'normal'
        }
    }
}

AfterAll {
    Remove-Item Function:\Reset-FakeGraph -ErrorAction SilentlyContinue
    Remove-Variable -Name FakeGraph -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Add-OATHToken' {
    BeforeEach {
        Reset-FakeGraph
        Mock Test-MgConnection -ModuleName OATHTokens { $true }
        Mock Start-Sleep -ModuleName OATHTokens {}
        Mock Get-MgUserByIdentifier -ModuleName OATHTokens { @{ id = '11111111-1111-1111-1111-111111111111'; userPrincipalName = $Identifier } }
        Mock Invoke-OATHGraphRawRequest -ModuleName OATHTokens {
            $fake = $global:FakeGraph
            $fake.Requests.Add(@{ Method = $Method; Uri = $Uri; Body = $Body })
            $ok = { param($b, $s = 200) [PSCustomObject]@{ StatusCode = $s; Headers = @{}; Body = $b; NonJson = $false } }
            $newToken = { param($r) $t = @{ id = [guid]::NewGuid().ToString(); serialNumber = $r.serialNumber; status = if ($r.assignTo) { 'assigned' } else { 'available' } }; $fake.Tokens.Add($t); $t }

            if ($Method -eq 'GET') {
                if ($Uri -match 'filter=serialNumber%20eq%20%27([^%]+)%27') {
                    $s = [uri]::UnescapeDataString($Matches[1])
                    return & $ok @{ value = @($fake.Tokens | Where-Object { $_.serialNumber -ceq $s }) }
                }
                return & $ok @{ value = @($fake.Tokens) }
            }

            $req = $Body | ConvertFrom-Json -AsHashtable
            switch ($fake.Mode) {
                'applied-then-504' {
                    # Graph creates everything, but the gateway answers with a timeout
                    if ($Method -eq 'PATCH') { foreach ($v in $req.value) { $null = & $newToken $v } } else { $null = & $newToken $req }
                    return & $ok @{ error = @{ code = 'gatewayTimeout'; message = 'timeout' } } 504
                }
                'resent-duplicate' {
                    # The same bulk request reached Graph twice: the first created everything, the
                    # answer to the second (the one the module sees) reports every item as a duplicate
                    foreach ($v in $req.value) { $null = & $newToken $v }
                    $items = foreach ($v in $req.value) { @{ '@contentId' = $v.'@contentId'; '@Core.DataModificationException' = @{ responseCode = 409; info = @{ code = 'oathTokenNotUnique'; message = 'not unique' } } } }
                    return & $ok @{ value = @($items) }
                }
                default {
                    if ($Method -eq 'PATCH') { return & $ok @{ value = @(foreach ($v in $req.value) { & $newToken $v }) } }
                    return & $ok (& $newToken $req) 201
                }
            }
        }
    }

    Context 'secrets' {
        It 'keeps spaces in Text secrets, matching what Set-OATHTokenActive generates the code from' {
            $null = Add-OATHToken -SerialNumber 'T1' -SecretKey 'my secret key' -SecretFormat Text 6>$null
            $sent = ($global:FakeGraph.Requests | Where-Object Method -eq 'POST' | Select-Object -First 1).Body | ConvertFrom-Json
            $expected = InModuleScope OATHTokens { (ConvertTo-Base32 -InputString 'my secret key' -InputFormat Text).TrimEnd('=') }
            $sent.secretKey | Should -BeExactly $expected
            $sent.secretKey | Should -Not -BeExactly (InModuleScope OATHTokens { (ConvertTo-Base32 -InputString 'mysecretkey' -InputFormat Text).TrimEnd('=') })
        }

        It 'detects a hex secret when -SecretFormat is omitted (<Hex>)' -ForEach @(
            @{ Hex = '0f1e2d3c4b5a69788796a5b4c3d2e1f001234567' }
            @{ Hex = 'abcdef234567abcdef234567abcdef23' }
        ) {
            $null = Add-OATHToken -SerialNumber 'H1' -SecretKey $Hex 6>$null
            $sent = ($global:FakeGraph.Requests | Where-Object Method -eq 'POST' | Select-Object -First 1).Body | ConvertFrom-Json
            $sent.secretKey | Should -BeExactly (InModuleScope OATHTokens -Parameters @{ Hex = $Hex } { param($Hex) (ConvertTo-Base32 -InputString $Hex -InputFormat Hex).TrimEnd('=') })
        }

        It 'still honours an explicit -SecretFormat Base32' {
            $null = Add-OATHToken -SerialNumber 'B1' -SecretKey 'abcdef234567abcd' -SecretFormat Base32 6>$null
            ($global:FakeGraph.Requests | Where-Object Method -eq 'POST' | Select-Object -First 1).Body | ConvertFrom-Json |
                ForEach-Object secretKey | Should -BeExactly 'ABCDEF234567ABCD'
        }

        It 'never writes a mistyped hex secret to warnings or errors' {
            $null = Add-OATHToken -SerialNumber 'X1' -SecretKey 'JBSWY3DPEHPK3PXP' -SecretFormat Hex -WarningVariable w -ErrorVariable e -WarningAction SilentlyContinue -ErrorAction SilentlyContinue 6>$null
            "$w $e" | Should -Not -Match 'JBSWY3DPEHPK3PXP'
            "$w" | Should -Match 'hexadecimal'
        }
    }

    Context 'assignTo' {
        It 'assigns a token whose assignTo is a plain UPN (as Import-Csv gives)' {
            $out = @([PSCustomObject]@{ serialNumber = 'A1'; secretKey = 'JBSWY3DPEHPK3PXP'; assignTo = 'user@contoso.com' } | Add-OATHToken 6>$null)
            $out.Count | Should -Be 1
            ($global:FakeGraph.Requests | Where-Object Method -eq 'POST' | Select-Object -First 1).Body | ConvertFrom-Json |
                ForEach-Object { $_.assignTo.id } | Should -Be '11111111-1111-1111-1111-111111111111'
        }

        It 'fails a token whose assignTo object has no id, instead of adding it unassigned' {
            $out = @(Add-OATHToken -Tokens @(@{ serialNumber = 'A2'; secretKey = 'JBSWY3DPEHPK3PXP'; assignTo = @{ upn = 'x' } }) -WarningVariable w -WarningAction SilentlyContinue 6>$null)
            $out.Count | Should -Be 0
            "$w" | Should -Match 'assignTo must be'
        }
    }

    Context 'creates that Graph applied but reported as failed' {
        It 'counts a bulk create answered with duplicates of its own tokens as added' {
            $global:FakeGraph.Mode = 'resent-duplicate'
            $tokens = 1..3 | ForEach-Object { @{ serialNumber = "SN-$_"; secretKey = "JBSWY3DPEHPK3PX$([char](65 + $_))" } }
            $out = @(Add-OATHToken -Tokens $tokens -WarningVariable w -WarningAction SilentlyContinue 6>$null)
            $out.Count | Should -Be 3
            $out[0]['id'] | Should -Not -BeNullOrEmpty
            $w | Should -BeNullOrEmpty
        }

        It 'still reports a token that existed before the run as already existing' {
            $global:FakeGraph.Tokens.Add(@{ id = 'old'; serialNumber = 'SN-1'; status = 'available' })
            $global:FakeGraph.Mode = 'resent-duplicate'
            $out = @(Add-OATHToken -Tokens @(@{ serialNumber = 'SN-1'; secretKey = 'JBSWY3DPEHPK3PXP' }) -WarningVariable w -WarningAction SilentlyContinue 6>$null)
            $out.Count | Should -Be 0
            "$w" | Should -Match 'already exists'
        }

        It 'returns plain token objects (not nested arrays) when a timed-out bulk create is recovered' {
            $global:FakeGraph.Mode = 'applied-then-504'
            $tokens = 1..2 | ForEach-Object { @{ serialNumber = "R-$_"; secretKey = "JBSWY3DPEHPK3PX$([char](65 + $_))" } }
            $out = @(Add-OATHToken -Tokens $tokens -WarningAction SilentlyContinue 6>$null)
            $out.Count | Should -Be 2
            $out[0] | Should -BeOfType [System.Collections.IDictionary]
            $out[0]['id'] | Should -Not -BeNullOrEmpty
            @($global:FakeGraph.Requests | Where-Object Method -eq 'PATCH').Count | Should -Be 1 -Because 'POST and PATCH are not re-sent after a timeout'
            @($global:FakeGraph.Requests | Where-Object Method -eq 'POST').Count | Should -Be 0 -Because 'the tokens were found, so nothing is created again'
        }

        It 'recovers a single create that timed out after Graph applied it' {
            $global:FakeGraph.Mode = 'applied-then-504'
            $out = @(Add-OATHToken -SerialNumber 'ONE-1' -SecretKey 'JBSWY3DPEHPK3PXP' -WarningVariable w -WarningAction SilentlyContinue 6>$null)
            $out.Count | Should -Be 1
            $out[0]['serialNumber'] | Should -BeExactly 'ONE-1'
            @($global:FakeGraph.Requests | Where-Object Method -eq 'POST').Count | Should -Be 1
            "$w" | Should -Not -Match 'Failed to add'
        }
    }
}

Describe 'Set-OATHTokenActive secret handling' {
    BeforeEach {
        Mock Test-MgConnection -ModuleName OATHTokens { $true }
        Mock Get-MgUserByIdentifier -ModuleName OATHTokens { @{ id = '11111111-1111-1111-1111-111111111111'; displayName = 'U' } }
        Mock Resolve-OATHToken -ModuleName OATHTokens { [PSCustomObject]@{ Id = '22222222-2222-2222-2222-222222222222'; SerialNumber = 'S1'; Status = 'available'; TimeInterval = 30; HashFunction = 'hmacsha1' } }
        Mock Invoke-MgGraphWithErrorHandling -ModuleName OATHTokens { @{} }
        Mock Get-TOTP -ModuleName OATHTokens { '123456' }
    }

    It 'detects the secret format when -SecretFormat is omitted, as Add-OATHToken does' {
        $r = Set-OATHTokenActive -TokenId '22222222-2222-2222-2222-222222222222' -UserId u -Secret 'abcdef234567abcd' 6>$null
        $r.Success | Should -BeTrue
        $expected = InModuleScope OATHTokens { ConvertTo-Base32 -InputString 'abcdef234567abcd' -InputFormat Hex }
        Should -Invoke Get-TOTP -ModuleName OATHTokens -ParameterFilter { $Secret -eq $expected }
    }

    It 'accepts a hex secret containing tabs or newlines, as Add-OATHToken does' {
        $r = Set-OATHTokenActive -TokenId '22222222-2222-2222-2222-222222222222' -UserId u -Secret "0f1e2d3c`t4b5a6978`n" -SecretFormat Hex 6>$null
        $r.Success | Should -BeTrue
    }

    It 'keeps a mistyped hex secret out of the result, errors and warnings' {
        $r = Set-OATHTokenActive -TokenId '22222222-2222-2222-2222-222222222222' -UserId u -Secret 'JBSWY3DPEHPK3PXP' -SecretFormat Hex -ErrorAction SilentlyContinue -ErrorVariable e -WarningVariable w 6>$null
        $r.Success | Should -BeFalse
        "$($r.Reason) $e $w" | Should -Not -Match 'JBSWY3DPEHPK3PXP'
    }
}
