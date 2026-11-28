BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../OATHTokens/OATHTokens.psd1') -Force
    $script:Sha1Key = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ'                                   # "12345678901234567890"
    $script:Sha256Key = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA===='          # "12345678901234567890123456789012"
}

Describe 'Get-TOTP (RFC 6238 vectors)' {
    It 'SHA1 8-digit at <Time>' -ForEach @(
        @{ Time = 59; Expected = '94287082' }
        @{ Time = 1111111109; Expected = '07081804' }
        @{ Time = 2000000000; Expected = '69279037' }
    ) {
        Get-TOTP -Secret $script:Sha1Key -UnixTime $Time -Digits 8 | Should -BeExactly $Expected
    }

    It 'SHA256 8-digit at <Time>' -ForEach @(
        @{ Time = 59; Expected = '46119246' }
        @{ Time = 1111111109; Expected = '68084774' }
        @{ Time = 2000000000; Expected = '90698825' }
    ) {
        Get-TOTP -Secret $script:Sha256Key -UnixTime $Time -Digits 8 -Algorithm SHA256 | Should -BeExactly $Expected
    }

    It '60-second step, 6 digits, <Algorithm> at <Time>' -ForEach @(
        @{ Time = 59; Algorithm = 'SHA1'; Expected = '755224' }
        @{ Time = 1111111109; Algorithm = 'SHA1'; Expected = '360094' }
        @{ Time = 59; Algorithm = 'SHA256'; Expected = '920136' }
        @{ Time = 2000000000; Algorithm = 'SHA256'; Expected = '471171' }
    ) {
        $key = if ($Algorithm -eq 'SHA256') { $script:Sha256Key } else { $script:Sha1Key }
        Get-TOTP -Secret $key -UnixTime $Time -TimeStep 60 -Algorithm $Algorithm | Should -BeExactly $Expected
    }
}
