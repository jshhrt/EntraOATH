BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../OATHTokens/OATHTokens.psd1') -Force
}

Describe 'Show-OATHTokenMenu input validation' {
    BeforeEach {
        Mock Test-MgConnection -ModuleName OATHTokens { $true }
        Mock Clear-Host -ModuleName OATHTokens {}
        Mock Start-Sleep -ModuleName OATHTokens {}
        Mock Wait-OATHMenuKey -ModuleName OATHTokens {}
        Mock Add-OATHToken -ModuleName OATHTokens { @(@{ id = 'x'; serialNumber = $SerialNumber }) }
        Mock Set-OATHTokenActive -ModuleName OATHTokens { [PSCustomObject]@{ Success = $true } }
        Mock Read-Host -ModuleName OATHTokens {
            if ($global:MenuAnswers.Count -eq 0) { throw "Menu asked for more input than scripted: $Prompt" }
            $global:MenuAnswers.Dequeue()
        }
    }

    AfterAll {
        Remove-Variable -Name MenuAnswers -Scope Global -ErrorAction SilentlyContinue
    }

    It 'asks again for a mistyped interval, hash or format instead of ignoring it or crashing' {
        $global:MenuAnswers = [System.Collections.Generic.Queue[string]]::new([string[]]@(
            '1', 'SN-1', 'JBSWY3DPEHPK3PXP',
            'hexx', 'hex',            # secret format: invalid, then valid (any case)
            '6O', '45', '60',         # interval: invalid twice, then valid
            'sha1x', 'HMACSHA256',    # hash: invalid, then valid
            '', '0', '0'))
        $ErrorActionPreference = 'Stop'
        $out = Show-OATHTokenMenu -DefaultAction Add 6>&1 | ForEach-Object { "$_" }
        $ErrorActionPreference = 'Continue'

        $global:MenuAnswers.Count | Should -Be 0
        ($out -join "`n") | Should -Match "'6O' isn't valid"
        ($out -join "`n") | Should -Match "'45' isn't valid"
        Should -Invoke Add-OATHToken -ModuleName OATHTokens -Times 1 -Exactly -ParameterFilter {
            $TimeIntervalInSeconds -eq 60 -and $HashFunction -eq 'hmacsha256' -and $SecretFormat -eq 'Hex'
        }
    }

    It 'uses the defaults for blank answers, and leaves a blank secret format to auto-detection' {
        $global:MenuAnswers = [System.Collections.Generic.Queue[string]]::new([string[]]@('1', 'SN-2', 'JBSWY3DPEHPK3PXP', '', '', '', '', '0', '0'))
        $null = Show-OATHTokenMenu -DefaultAction Add 6>$null
        Should -Invoke Add-OATHToken -ModuleName OATHTokens -Times 1 -Exactly -ParameterFilter {
            $TimeIntervalInSeconds -eq 30 -and $HashFunction -eq 'hmacsha1' -and -not $PesterBoundParameters.ContainsKey('SecretFormat')
        }
    }

    It 'leaves a blank secret format to auto-detection when activating with a secret' {
        $global:MenuAnswers = [System.Collections.Generic.Queue[string]]::new([string[]]@('5', 'SN-4', 'user@example.com', '0f1e2d3c4b5a6978', '', '0', '0'))
        $null = Show-OATHTokenMenu -DefaultAction Add 6>$null
        Should -Invoke Set-OATHTokenActive -ModuleName OATHTokens -Times 1 -Exactly -ParameterFilter { -not $PesterBoundParameters.ContainsKey('SecretFormat') }
    }

    It 'validates the secret format when activating with a secret' {
        $global:MenuAnswers = [System.Collections.Generic.Queue[string]]::new([string[]]@('5', 'SN-3', 'user@example.com', 'JBSWY3DPEHPK3PXP', 'b32', 'base32', '0', '0'))
        $null = Show-OATHTokenMenu -DefaultAction Add 6>$null
        Should -Invoke Set-OATHTokenActive -ModuleName OATHTokens -Times 1 -Exactly -ParameterFilter { $SecretFormat -eq 'Base32' }
    }
}
