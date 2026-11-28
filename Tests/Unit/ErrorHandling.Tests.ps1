BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../OATHTokens/OATHTokens.psd1') -Force
}

Describe 'Failure reporting' {
    BeforeEach {
        Mock Test-MgConnection -ModuleName OATHTokens { $true }
        Mock Get-MgUserByIdentifier -ModuleName OATHTokens { @{ id = '11111111-1111-1111-1111-111111111111'; displayName = 'U' } }
        Mock Resolve-OATHToken -ModuleName OATHTokens {
            [PSCustomObject]@{ Id = '22222222-2222-2222-2222-222222222222'; SerialNumber = 'S1'; Status = $global:TokenStatus; AssignedToId = $global:TokenOwner; AssignedToName = 'U' }
        }
        Mock Invoke-MgGraphWithErrorHandling -ModuleName OATHTokens {
            throw (InModuleScope OATHTokens { New-GraphRequestException -StatusCode 400 -ErrorCode badRequest -GraphMessage 'More than 5 values are not supported' -Method POST -Uri u })
        }
        $global:TokenStatus = 'available'
        $global:TokenOwner = $null
    }

    AfterAll {
        Remove-Variable -Name TokenStatus, TokenOwner -Scope Global -ErrorAction SilentlyContinue
    }

    Context 'Set-OATHTokenUser' {
        It 'writes one readable error and returns $false by default' {
            $r = Set-OATHTokenUser -TokenId '22222222-2222-2222-2222-222222222222' -UserId u -Force -ErrorAction SilentlyContinue -ErrorVariable err 6>$null
            $r | Should -BeFalse
            "$($err[-1])" | Should -BeLike 'Failed to assign token*maximum of 5*'
            "$($err[-1])" | Should -Not -BeLike 'Error in Set-OATHTokenUser*'
        }

        It 'throws the same message, without a second prefix, with -ErrorAction Stop' {
            { Set-OATHTokenUser -TokenId '22222222-2222-2222-2222-222222222222' -UserId u -Force -ErrorAction Stop 6>$null } |
                Should -Throw -ExpectedMessage 'Failed to assign token*maximum of 5*'
        }

        It 'reports a token assigned to someone else once' {
            $global:TokenOwner = '99999999-9999-9999-9999-999999999999'
            { Set-OATHTokenUser -TokenId '22222222-2222-2222-2222-222222222222' -UserId u -Force -ErrorAction Stop 6>$null } |
                Should -Throw -ExpectedMessage 'Token * is already assigned to user U*'
        }
    }

    Context 'Set-OATHTokenActive and Disable-OATHToken' {
        It 'Set-OATHTokenActive returns a failed result by default' {
            $r = Set-OATHTokenActive -TokenId '22222222-2222-2222-2222-222222222222' -UserId u -VerificationCode '123456' -ErrorAction SilentlyContinue 6>$null
            $r.Success | Should -BeFalse
            $r.Reason | Should -Match 'maximum of 5'
        }

        It 'Set-OATHTokenActive throws the reason with -ErrorAction Stop' {
            { Set-OATHTokenActive -TokenId '22222222-2222-2222-2222-222222222222' -UserId u -VerificationCode '123456' -ErrorAction Stop 6>$null } |
                Should -Throw -ExpectedMessage 'Failed to activate token: *maximum of 5*'
        }

        It 'Disable-OATHToken returns a failed result by default and throws with -ErrorAction Stop' {
            $global:TokenStatus = 'activated'
            $global:TokenOwner = '11111111-1111-1111-1111-111111111111'
            (Disable-OATHToken -TokenId '22222222-2222-2222-2222-222222222222' -Force -ErrorAction SilentlyContinue 6>$null).Success | Should -BeFalse
            { Disable-OATHToken -TokenId '22222222-2222-2222-2222-222222222222' -Force -ErrorAction Stop 6>$null } |
                Should -Throw -ExpectedMessage 'Failed to deactivate token: *'
        }
    }
}

Describe 'Assign and activate after an error that may hide a success' {
    BeforeEach {
        Mock Test-MgConnection -ModuleName OATHTokens { $true }
        Mock Get-MgUserByIdentifier -ModuleName OATHTokens { @{ id = '11111111-1111-1111-1111-111111111111'; displayName = 'U' } }
        # First read: the token before the call. Later reads: what Graph holds after the failed call.
        $global:Reads = 0
        Mock Resolve-OATHToken -ModuleName OATHTokens {
            $global:Reads++
            if ($global:Reads -eq 1) { [PSCustomObject]@{ Id = '22222222-2222-2222-2222-222222222222'; SerialNumber = 'S1'; Status = 'available'; AssignedToId = $null } }
            else { [PSCustomObject]@{ Id = '22222222-2222-2222-2222-222222222222'; SerialNumber = 'S1'; Status = $global:After; AssignedToId = '11111111-1111-1111-1111-111111111111' } }
        }
        Mock Invoke-MgGraphWithErrorHandling -ModuleName OATHTokens {
            throw (InModuleScope OATHTokens { New-GraphRequestException -StatusCode 400 -ErrorCode badRequest -GraphMessage 'already assigned' -Method POST -Uri u })
        }
    }

    AfterAll {
        Remove-Variable -Name Reads, After -Scope Global -ErrorAction SilentlyContinue
    }

    It 'reports success when a re-sent assignment errors but the token is assigned to the user' {
        $global:After = 'assigned'
        Set-OATHTokenUser -TokenId '22222222-2222-2222-2222-222222222222' -UserId u -Force 6>$null | Should -BeTrue
    }

    It 'reports success when a re-sent activation errors but the token is activated for the user' {
        $global:After = 'activated'
        (Set-OATHTokenActive -TokenId '22222222-2222-2222-2222-222222222222' -UserId u -VerificationCode 123456 6>$null).Success | Should -BeTrue
    }

    It 'still reports a failed activation when the token is not activated' {
        $global:After = 'failedActivation'
        (Set-OATHTokenActive -TokenId '22222222-2222-2222-2222-222222222222' -UserId u -VerificationCode 123456 -ErrorAction SilentlyContinue 6>$null).Success | Should -BeFalse
    }
}
