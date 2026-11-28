<#
    Drives Show-OATHTokenMenu against the live tenant with scripted answers to Read-Host.
    Runs with $ErrorActionPreference = 'Stop' to prove that failures never end the menu session.
#>

BeforeDiscovery {
    $script:LiveSettingsPresent = Test-Path (Join-Path $PSScriptRoot 'LiveTestSettings.psd1')
}

Describe 'Show-OATHTokenMenu (live)' -Tag 'Live', 'Menu' -Skip:(-not $script:LiveSettingsPresent) {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '../../OATHTokens/OATHTokens.psd1') -Force
        $script:Settings = & (Join-Path $PSScriptRoot 'Connect-OATHTestTenant.ps1') -AppProfile $(if ($env:OATH_TEST_PROFILE) { $env:OATH_TEST_PROFILE } else { 'Full' })
        & (Join-Path $PSScriptRoot 'Clear-OATHTestData.ps1') | Out-Null
        $script:Run = -join ((65..90) | Get-Random -Count 6 | ForEach-Object { [char]$_ })

        $raw = [byte[]]::new(20)
        [System.Security.Cryptography.RandomNumberGenerator]::Fill($raw)
        $script:Secret = (Convert-Base32 -InputString (-join ($raw | ForEach-Object { $_.ToString('x2') })) -InputFormat Hex).TrimEnd('=')
        $script:Serial = "ZZT-$script:Run-MENU"

        Mock Clear-Host -ModuleName OATHTokens {}
        Mock Start-Sleep -ModuleName OATHTokens {}
        Mock Wait-OATHMenuKey -ModuleName OATHTokens {}
        Mock Read-Host -ModuleName OATHTokens {
            if ($env:OATH_MENU_LOG) { Add-Content $env:OATH_MENU_LOG "PROMPT: $Prompt (left: $($global:MenuAnswers.Count))" }
            if ($global:MenuAnswers.Count -eq 0) { throw "Menu asked for more input than scripted: $Prompt" }
            $global:MenuAnswers.Dequeue()
        }

        function script:Invoke-Menu([string]$Start, [string[]]$Answers) {
            $global:MenuAnswers = [System.Collections.Generic.Queue[string]]::new([string[]]$Answers)
            $previous = $ErrorActionPreference
            $ErrorActionPreference = 'Stop'
            try {
                $out = Show-OATHTokenMenu -DefaultAction $Start 6>&1 2>&1 | ForEach-Object { "$_" }
            }
            finally {
                $ErrorActionPreference = $previous
            }
            $global:MenuAnswers.Count | Should -Be 0 -Because 'every scripted answer should be consumed'
            return ($out -join "`n")
        }
    }

    AfterAll {
        & (Join-Path $PSScriptRoot 'Clear-OATHTestData.ps1') | Out-Null
        Remove-Variable -Name MenuAnswers -Scope Global -ErrorAction SilentlyContinue
    }

    It 'adds a 60-second SHA256 token' {
        $out = Invoke-Menu Add @('1', $script:Serial, $script:Secret, '', '60', 'hmacsha256', '', '0', '0')
        $out | Should -Match 'Token added successfully'
        $t = Get-OATHToken -SerialNumber $script:Serial
        $t.TimeInterval | Should -Be 60
        $t.HashFunction | Should -Be 'hmacsha256'
    }

    It 'rejects a blank user ID without ending the session' {
        $out = Invoke-Menu Add @('2', $script:Serial, '', '0', '0')
        $out | Should -Match 'No user ID or UPN entered'
    }

    It 'assigns by serial number' {
        $out = Invoke-Menu Add @('2', $script:Serial, $script:Settings.User1, '0', '0')
        $out | Should -Match 'Token assigned successfully'
    }

    It 'prints a rejected code once, with the reason' {
        $out = Invoke-Menu Add @('3', $script:Serial, $script:Settings.User1, '000000', '0', '0')
        ([regex]::Matches($out, 'Failed to activate token')).Count | Should -Be 1
        $out | Should -Match 'rejected the verification code'
    }

    It 'activates from the secret using the token''s own settings' {
        $out = Invoke-Menu Add @('5', $script:Serial, $script:Settings.User1, $script:Secret, '', '0', '0')
        $out | Should -Match 'activated successfully'
        (Get-OATHToken -SerialNumber $script:Serial).Status | Should -Be 'activated'
    }

    It 'lists failed activations' {
        $out = Invoke-Menu Get @('7', '0', '0')
        $out | Should -Match 'with a failed activation'
    }

    It 'deactivates the token, leaving it assigned' {
        $out = Invoke-Menu Add @('6', $script:Serial, '0', '0')
        $out | Should -Match 'Token deactivated'
        (Get-OATHToken -SerialNumber $script:Serial).Status | Should -Be 'assigned'
    }

    It 'survives unassigning an unknown serial number' {
        $out = Invoke-Menu Remove @('3', "ZZT-$script:Run-NOPE", '0', '0')
        $out | Should -Match 'Failed to unassign token'
    }

    It 'asks before removing an assigned token, then unassigns and removes it' {
        $out = Invoke-Menu Remove @('1', $script:Serial, 'Y', '0', '0')
        $out | Should -Match 'Token removed successfully'
    }
}
