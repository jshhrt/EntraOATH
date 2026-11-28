BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../OATHTokens/OATHTokens.psd1') -Force
}

Describe 'ConvertTo-ODataLiteral' {
    It 'quotes and doubles single quotes' {
        InModuleScope OATHTokens {
            ConvertTo-ODataLiteral -Value "o'brien@contoso.com" | Should -BeExactly "'o''brien@contoso.com'"
            ConvertTo-ODataLiteral -Value 'ABC' | Should -BeExactly "'ABC'"
        }
    }
}

Describe 'Invoke-MgGraphWithErrorHandling' {
    BeforeEach {
        InModuleScope OATHTokens { Mock Start-Sleep {} }
    }

    It 'returns the body on success' {
        InModuleScope OATHTokens {
            Mock Invoke-OATHGraphRawRequest { [PSCustomObject]@{ StatusCode = 200; Headers = @{}; Body = @{ value = @(1, 2) } } }
            (Invoke-MgGraphWithErrorHandling -Uri 'https://graph.microsoft.com/beta/x').value | Should -Be @(1, 2)
        }
    }

    It 'throws an ErrorRecord carrying the Graph error details' {
        InModuleScope OATHTokens {
            Mock Invoke-OATHGraphRawRequest {
                [PSCustomObject]@{ StatusCode = 400; Headers = @{}; Body = @{ error = @{ code = 'badRequest'; message = 'Cannot delete an assigned hardware OATH token'; innerError = @{ 'request-id' = 'r1' } } } }
            }
            $caught = $null
            try { Invoke-MgGraphWithErrorHandling -Uri 'https://graph.microsoft.com/beta/x' -Method DELETE } catch { $caught = $_ }
            $caught | Should -Not -BeNullOrEmpty
            $caught.Exception.Data['StatusCode'] | Should -Be 400
            $caught.Exception.Data['ErrorCode'] | Should -Be 'badRequest'
            $caught.Exception.Data['RequestId'] | Should -Be 'r1'
            Get-OATHGraphErrorMessage -ErrorRecord $caught | Should -Match 'UnassignFirst'
            Should -Invoke Invoke-OATHGraphRawRequest -Times 1 -Exactly
        }
    }

    It 'normalises non-breaking spaces in Graph messages so they can be matched' {
        InModuleScope OATHTokens {
            $nbsp = [char]0x202F
            $msg = "There${nbsp}was${nbsp}an${nbsp}issue${nbsp}when${nbsp}attempting${nbsp}to${nbsp}activate${nbsp}this${nbsp}token."
            Mock Invoke-OATHGraphRawRequest { [PSCustomObject]@{ StatusCode = 400; Headers = @{}; Body = @{ error = @{ code = 'badRequest'; message = $msg } } } }
            $caught = $null
            try { Invoke-MgGraphWithErrorHandling -Uri 'https://graph.microsoft.com/beta/x' -Method POST } catch { $caught = $_ }
            $caught.Exception.Data['GraphMessage'] | Should -BeExactly 'There was an issue when attempting to activate this token.'
            Get-OATHGraphErrorMessage -ErrorRecord $caught | Should -Match 'failedActivation'
        }
    }

    It 'unwraps nested JSON error messages from per-user endpoints' {
        InModuleScope OATHTokens {
            $nested = '{"ErrorCode":"badRequest","Message":"Resource not found for segment X"}'
            Mock Invoke-OATHGraphRawRequest { [PSCustomObject]@{ StatusCode = 400; Headers = @{}; Body = @{ error = @{ code = 'UnknownError'; message = $nested } } } }
            $caught = $null
            try { Invoke-MgGraphWithErrorHandling -Uri 'https://graph.microsoft.com/beta/x' } catch { $caught = $_ }
            $caught.Exception.Data['GraphMessage'] | Should -Be 'Resource not found for segment X'
            $caught.Exception.Data['ErrorCode'] | Should -Be 'badRequest'
        }
    }

    It 'retries 429 using Retry-After, then succeeds' {
        InModuleScope OATHTokens {
            $script:calls = 0
            Mock Invoke-OATHGraphRawRequest {
                $script:calls++
                if ($script:calls -eq 1) { [PSCustomObject]@{ StatusCode = 429; Headers = @{ 'Retry-After' = @('7') }; Body = @{ error = @{ code = 'tooManyRequests'; message = 'slow down' } } } }
                else { [PSCustomObject]@{ StatusCode = 200; Headers = @{}; Body = @{ ok = $true } } }
            }
            (Invoke-MgGraphWithErrorHandling -Uri 'https://graph.microsoft.com/beta/x' -WarningAction SilentlyContinue).ok | Should -BeTrue
            Should -Invoke Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 7 }
        }
    }

    It 'does not retry 4xx errors other than 408/429' {
        InModuleScope OATHTokens {
            Mock Invoke-OATHGraphRawRequest { [PSCustomObject]@{ StatusCode = 403; Headers = @{}; Body = @{ error = @{ code = 'Authorization_RequestDenied'; message = 'Insufficient privileges' } } } }
            { Invoke-MgGraphWithErrorHandling -Uri 'https://graph.microsoft.com/beta/x' } | Should -Throw '*Insufficient privileges*'
            Should -Invoke Invoke-OATHGraphRawRequest -Times 1 -Exactly
        }
    }

    It 'serialises hashtable bodies to JSON' {
        InModuleScope OATHTokens {
            Mock Invoke-OATHGraphRawRequest { [PSCustomObject]@{ StatusCode = 204; Headers = @{}; Body = $null } }
            Invoke-MgGraphWithErrorHandling -Uri 'https://graph.microsoft.com/beta/x' -Method POST -Body @{ device = @{ id = 'abc' } }
            Should -Invoke Invoke-OATHGraphRawRequest -ParameterFilter { $Body -eq '{"device":{"id":"abc"}}' }
        }
    }
}

Describe 'Get-OATHGraphErrorMessage' {
    It 'maps <Case>' -ForEach @(
        @{ Case = 'duplicate'; Status = 409; Code = 'oathTokenNotUnique'; Message = 'not unique'; Expected = '*already exists*' }
        @{ Case = '5-method cap'; Status = 400; Code = 'badRequest'; Message = 'More than 5 values are not supported paramName: StrongAuthenticationPhoneAppDetails'; Expected = '*maximum of 5*' }
        @{ Case = 'bad code'; Status = 400; Code = 'badRequest'; Message = 'There was an issue when attempting to activate this token. Please try again'; Expected = '*failedActivation*' }
        @{ Case = '403'; Status = 403; Code = 'accessDenied'; Message = 'Forbidden'; Expected = '*UserAuthenticationMethod.ReadWrite.All*' }
    ) {
        InModuleScope OATHTokens -Parameters $_ {
            $record = New-GraphRequestException -StatusCode $Status -ErrorCode $Code -GraphMessage $Message -Method GET -Uri 'u'
            Get-OATHGraphErrorMessage -ErrorRecord $record | Should -BeLike $Expected
        }
    }
}

Describe 'Get-MgUserByIdentifier' {
    It 'rejects blank input without calling Graph' {
        InModuleScope OATHTokens {
            Mock Invoke-OATHGraphRawRequest {}
            { Get-MgUserByIdentifier -Identifier '  ' } | Should -Throw '*cannot be empty*'
            Should -Invoke Invoke-OATHGraphRawRequest -Times 0
        }
    }

    It 'looks up a UPN directly and never falls back to display-name search' {
        InModuleScope OATHTokens {
            Mock Invoke-OATHGraphRawRequest { [PSCustomObject]@{ StatusCode = 404; Headers = @{}; Body = @{ error = @{ code = 'Request_ResourceNotFound'; message = 'not found' } } } }
            { Get-MgUserByIdentifier -Identifier 'john' } | Should -Throw 'User not found: john*'
            Should -Invoke Invoke-OATHGraphRawRequest -Times 1 -Exactly
            Should -Invoke Invoke-OATHGraphRawRequest -ParameterFilter { $Uri -like '*/users/john?*' }
        }
    }
}

Describe 'Find-OATHTokenBySerial / Resolve-OATHToken' {
    It 'uses a server-side filter and matches case-sensitively' {
        InModuleScope OATHTokens {
            Mock Invoke-OATHGraphRawRequest {
                [PSCustomObject]@{ StatusCode = 200; Headers = @{}; Body = @{ value = @(@{ id = '1'; serialNumber = 'ABC1' }, @{ id = '2'; serialNumber = 'abc1' }) } }
            }
            $found = Find-OATHTokenBySerial -SerialNumber ' abc1 '
            $found.Count | Should -Be 1
            $found[0].id | Should -Be '2'
            Should -Invoke Invoke-OATHGraphRawRequest -ParameterFilter { $Uri -like "*`$filter=serialNumber%20eq%20%27abc1%27" }
        }
    }

    It 'escapes quotes in serial filters' {
        InModuleScope OATHTokens {
            Mock Invoke-OATHGraphRawRequest { [PSCustomObject]@{ StatusCode = 200; Headers = @{}; Body = @{ value = @() } } }
            $null = Find-OATHTokenBySerial -SerialNumber "A'B"
            Should -Invoke Invoke-OATHGraphRawRequest -ParameterFilter { $Uri -like '*%27A%27%27B%27' }
        }
    }

    It 'throws on a blank serial without calling Graph' {
        InModuleScope OATHTokens {
            Mock Invoke-OATHGraphRawRequest {}
            { Resolve-OATHToken -SerialNumber '   ' } | Should -Throw '*cannot be empty*'
            Should -Invoke Invoke-OATHGraphRawRequest -Times 0
        }
    }

    It 'throws a clear error when no serial matches' {
        InModuleScope OATHTokens {
            Mock Invoke-OATHGraphRawRequest { [PSCustomObject]@{ StatusCode = 200; Headers = @{}; Body = @{ value = @() } } }
            { Resolve-OATHToken -SerialNumber 'NOPE' } | Should -Throw '*No token found with serial number: NOPE*case-sensitive*'
        }
    }

    It 'maps a 404 by ID to "Token not found"' {
        InModuleScope OATHTokens {
            Mock Invoke-OATHGraphRawRequest { [PSCustomObject]@{ StatusCode = 404; Headers = @{}; Body = @{ error = @{ code = 'notFound'; message = 'x' } } } }
            { Resolve-OATHToken -TokenId '00000000-0000-0000-0000-000000000001' } | Should -Throw 'Token not found with ID*'
        }
    }

    It 'flattens per-user method objects' {
        InModuleScope OATHTokens {
            $obj = ConvertTo-OATHTokenObject -InputObject @{ id = 'm1'; device = @{ id = 'd1'; serialNumber = 'S1'; status = 'assigned'; timeIntervalInSeconds = 60; assignedTo = @{ id = 'u1'; displayName = 'U' } } }
            $obj.Id | Should -Be 'd1'
            $obj.SerialNumber | Should -Be 'S1'
            $obj.TimeInterval | Should -Be 60
            $obj.AssignedToId | Should -Be 'u1'
        }
    }
}

Describe 'New-OATHVerificationCode' {
    It 'uses the token time interval and hash function' {
        InModuleScope OATHTokens {
            Mock Get-TOTP { '123456' }
            New-OATHVerificationCode -Secret 'GEZDGNBVGY3TQOJQ' -TimeInterval 60 -HashFunction hmacsha256 | Should -Be '123456'
            Should -Invoke Get-TOTP -ParameterFilter { $TimeStep -eq 60 -and $Algorithm -eq 'SHA256' -and $Secret -eq 'GEZDGNBVGY3TQOJQ' }
        }
    }

    It 'converts text secrets before generating' {
        InModuleScope OATHTokens {
            Mock Get-TOTP { '654321' }
            $null = New-OATHVerificationCode -Secret 'MYSECRETKEY' -SecretFormat Text
            Should -Invoke Get-TOTP -ParameterFilter { $Secret -eq 'JVMVGRKDKJCVIS2FLE======' -and $TimeStep -eq 30 -and $Algorithm -eq 'SHA1' }
        }
    }
}

Describe 'Retry policy' {
    BeforeEach {
        InModuleScope OATHTokens { Mock Start-Sleep {} }
    }

    It 'retries GET on <Status> but does not re-send POST or PATCH' -ForEach @(
        @{ Status = 504 }, @{ Status = 502 }, @{ Status = 500 }, @{ Status = 408 }
    ) {
        InModuleScope OATHTokens -Parameters $_ {
            param($Status)
            $script:calls = 0
            Mock Invoke-OATHGraphRawRequest {
                $script:calls++
                if ($script:calls -eq 1) { [PSCustomObject]@{ StatusCode = $Status; Headers = @{}; Body = @{ error = @{ code = 'x'; message = 'gateway' } } } }
                else { [PSCustomObject]@{ StatusCode = 200; Headers = @{}; Body = @{ ok = $true } } }
            }
            (Invoke-MgGraphWithErrorHandling -Uri 'https://graph.microsoft.com/beta/x' -WarningAction SilentlyContinue).ok | Should -BeTrue

            foreach ($method in 'POST', 'PATCH') {
                $script:calls = 0
                $caught = $null
                try { Invoke-MgGraphWithErrorHandling -Uri 'https://graph.microsoft.com/beta/x' -Method $method -Body @{ a = 1 } -WarningAction SilentlyContinue } catch { $caught = $_ }
                $script:calls | Should -Be 1 -Because "$method may have been applied"
                $caught.Exception.Data['Ambiguous'] | Should -BeTrue
            }
        }
    }

    It 'retries POST on 429 and 503, which Graph sends before processing the request' {
        InModuleScope OATHTokens {
            foreach ($status in 429, 503) {
                $script:calls = 0
                Mock Invoke-OATHGraphRawRequest {
                    $script:calls++
                    if ($script:calls -eq 1) { [PSCustomObject]@{ StatusCode = $status; Headers = @{}; Body = @{ error = @{ code = 'x'; message = 'busy' } } } }
                    else { [PSCustomObject]@{ StatusCode = 201; Headers = @{}; Body = @{ ok = $true } } }
                }
                (Invoke-MgGraphWithErrorHandling -Uri 'https://graph.microsoft.com/beta/x' -Method POST -Body @{ a = 1 } -WarningAction SilentlyContinue).ok | Should -BeTrue
                $script:calls | Should -Be 2
            }
        }
    }

    It 'treats a 404 on a retried DELETE as already deleted' {
        InModuleScope OATHTokens {
            $script:calls = 0
            Mock Invoke-OATHGraphRawRequest {
                $script:calls++
                if ($script:calls -eq 1) { [PSCustomObject]@{ StatusCode = 504; Headers = @{}; Body = @{ error = @{ code = 'x'; message = 'timeout' } } } }
                else { [PSCustomObject]@{ StatusCode = 404; Headers = @{}; Body = @{ error = @{ code = 'notFound'; message = 'gone' } } } }
            }
            { Invoke-MgGraphWithErrorHandling -Uri 'https://graph.microsoft.com/beta/x' -Method DELETE -WarningAction SilentlyContinue } | Should -Not -Throw
        }
    }

    It 'retries a GET that got a non-JSON error page, and reports one on POST as possibly applied' {
        InModuleScope OATHTokens {
            $script:calls = 0
            Mock Invoke-OATHGraphRawRequest {
                $script:calls++
                if ($script:calls -eq 1) { [PSCustomObject]@{ StatusCode = $null; Headers = $null; Body = $null; NonJson = $true } }
                else { [PSCustomObject]@{ StatusCode = 200; Headers = @{}; Body = @{ ok = $true }; NonJson = $false } }
            }
            (Invoke-MgGraphWithErrorHandling -Uri 'https://graph.microsoft.com/beta/x' -WarningAction SilentlyContinue).ok | Should -BeTrue

            Mock Invoke-OATHGraphRawRequest { [PSCustomObject]@{ StatusCode = $null; Headers = $null; Body = $null; NonJson = $true } }
            $caught = $null
            try { Invoke-MgGraphWithErrorHandling -Uri 'https://graph.microsoft.com/beta/x' -Method POST -Body @{ a = 1 } } catch { $caught = $_ }
            $caught.Exception.Data['Ambiguous'] | Should -BeTrue
            Get-OATHGraphErrorMessage -ErrorRecord $caught | Should -Match 'non-JSON'
        }
    }
}

Describe 'Invoke-OATHGraphRawRequest' {
    It 'never changes the SDK request context (Set-MgRequestContext breaks app-only sessions)' {
        InModuleScope OATHTokens {
            Mock Set-MgRequestContext {}
            Mock Invoke-MgGraphRequest { @{ ok = $true } }
            $null = Invoke-OATHGraphRawRequest -Method POST -Uri 'https://graph.microsoft.com/beta/x' -Body '{}' -ContentType 'application/json'
            Should -Invoke Set-MgRequestContext -Times 0
        }
    }

    It 'recovers the status and Graph error from the exception the SDK throws after its own retries' {
        InModuleScope OATHTokens {
            Mock Invoke-MgGraphRequest {
                # Stand-in for Microsoft.Kiota.Abstractions.ApiException (only loaded after the SDK's first request)
                if (-not ('OATHTest.FakeApiException' -as [type])) {
                    Add-Type -TypeDefinition 'namespace OATHTest { public class FakeApiException : System.Exception { public FakeApiException(string m) : base(m) {} public int ResponseStatusCode { get; set; } } }'
                }
                $api = [OATHTest.FakeApiException]::new('HTTP request failed with status code: GatewayTimeout.{"error": {"code": "gatewayTimeout", "message": "The gateway timed out"}}')
                $api.ResponseStatusCode = 504
                throw [System.AggregateException]::new('Too many retries performed.', [Exception[]]@($api, $api))
            }
            $raw = Invoke-OATHGraphRawRequest -Method POST -Uri 'https://graph.microsoft.com/beta/x' -Body '{}' -ContentType 'application/json'
            $raw.StatusCode | Should -Be 504
            $raw.SdkRetried | Should -BeTrue

            Mock Invoke-OATHGraphRawRequest { [PSCustomObject]@{ StatusCode = 504; Headers = $null; Body = '{"error":{"code":"gatewayTimeout","message":"The gateway timed out"}}'; SdkRetried = $true } }
            Mock Start-Sleep {}
            $caught = $null
            try { Invoke-MgGraphWithErrorHandling -Uri 'https://graph.microsoft.com/beta/x' } catch { $caught = $_ }
            Should -Invoke Invoke-OATHGraphRawRequest -Times 1 -Exactly -Because 'the SDK already retried it'
            Get-OATHGraphErrorMessage -ErrorRecord $caught | Should -BeExactly 'The gateway timed out (HTTP 504, gatewayTimeout)'
            $caught.Exception.Data['Ambiguous'] | Should -BeTrue
        }
    }

    It 'reports a non-JSON error page instead of throwing the SDK message' {
        InModuleScope OATHTokens {
            Mock Get-MgRequestContext { [PSCustomObject]@{ MaxRetry = 0 } }
            Mock Invoke-MgGraphRequest {
                $ex = [System.Management.Automation.ValidationMetadataException]::new("Request returned Non-Json response of Detect, Please specify '-OutputFilePath'")
                $PSCmdlet.ThrowTerminatingError([System.Management.Automation.ErrorRecord]::new($ex, 'InvokeGraphContentTypeException', 'InvalidOperation', $null))
            }
            (Invoke-OATHGraphRawRequest -Method GET -Uri 'https://graph.microsoft.com/beta/x').NonJson | Should -BeTrue
        }
    }
}

Describe 'Get-MgUserByIdentifier key syntax' {
    It 'uses the quoted key syntax for a UPN starting with $' {
        InModuleScope OATHTokens {
            Mock Invoke-OATHGraphRawRequest { [PSCustomObject]@{ StatusCode = 200; Headers = @{}; Body = @{ id = 'u1' } } }
            (Get-MgUserByIdentifier -Identifier "`$o'neil@contoso.com").id | Should -Be 'u1'
            Should -Invoke Invoke-OATHGraphRawRequest -ParameterFilter { $Uri -like "*/users('%24o''neil%40contoso.com')?*" }
            Get-OATHUserMethodsUri -UserId "`$adele@contoso.com" | Should -BeLike "*/users('%24adele%40contoso.com')/authentication/*"
        }
    }
}
