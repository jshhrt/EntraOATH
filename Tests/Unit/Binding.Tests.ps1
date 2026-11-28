BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../OATHTokens/OATHTokens.psd1') -Force
}

Describe 'Set-OATHTokenActive parameter binding' {
    BeforeEach {
        Mock Test-MgConnection -ModuleName OATHTokens { $true }
        Mock Get-MgUserByIdentifier -ModuleName OATHTokens { @{ id = '11111111-1111-1111-1111-111111111111'; displayName = 'U' } }
        Mock Resolve-OATHToken -ModuleName OATHTokens { [PSCustomObject]@{ Id = '22222222-2222-2222-2222-222222222222'; SerialNumber = 'SN1'; Status = 'available' } }
        Mock Invoke-MgGraphWithErrorHandling -ModuleName OATHTokens { @{} }
        Mock Get-TOTP -ModuleName OATHTokens { '123456' }
    }

    It 'binds <Name>' -ForEach @(
        @{ Name = 'user and code positionally after -SerialNumber (as in 0.6.1)'; Call = { Set-OATHTokenActive -SerialNumber SN1 user@contoso.com 123456 }; Serial = $true }
        @{ Name = 'token, user and code positionally'; Call = { Set-OATHTokenActive 22222222-2222-2222-2222-222222222222 user@contoso.com 123456 }; Serial = $false }
        @{ Name = 'the user positionally with -SerialNumber and -Secret'; Call = { Set-OATHTokenActive -SerialNumber SN1 user@contoso.com -Secret JBSWY3DPEHPK3PXP }; Serial = $true }
        @{ Name = 'a token from the pipeline with a code'; Call = { [PSCustomObject]@{ Id = '22222222-2222-2222-2222-222222222222'; SerialNumber = 'SN1' } | Set-OATHTokenActive -UserId user@contoso.com -VerificationCode 123456 }; Serial = $false }
        @{ Name = 'a token from the pipeline with a secret'; Call = { [PSCustomObject]@{ Id = '22222222-2222-2222-2222-222222222222'; SerialNumber = 'SN1' } | Set-OATHTokenActive -UserId user@contoso.com -Secret JBSWY3DPEHPK3PXP }; Serial = $false }
    ) {
        $r = & $Call 6>$null
        $r.Success | Should -BeTrue
        Should -Invoke Get-MgUserByIdentifier -ModuleName OATHTokens -ParameterFilter { $Identifier -eq 'user@contoso.com' }
        if ($Serial) {
            Should -Invoke Resolve-OATHToken -ModuleName OATHTokens -ParameterFilter { $SerialNumber -eq 'SN1' }
            Should -Invoke Invoke-MgGraphWithErrorHandling -ModuleName OATHTokens -ParameterFilter { $Uri -like '*/assignAndActivateBySerialNumber' }
        }
        else {
            Should -Invoke Resolve-OATHToken -ModuleName OATHTokens -ParameterFilter { $TokenId -eq '22222222-2222-2222-2222-222222222222' }
        }
    }

    It 'rejects -TokenId together with -SerialNumber' {
        { Set-OATHTokenActive -TokenId 22222222-2222-2222-2222-222222222222 -SerialNumber SN1 -UserId u -VerificationCode 123456 } | Should -Throw '*Parameter set cannot be resolved*'
    }
}
