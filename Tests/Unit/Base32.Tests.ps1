BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../OATHTokens/OATHTokens.psd1') -Force
}

Describe 'ConvertTo-Base32' {
    It 'converts text <Text> to <Expected>' -ForEach @(
        @{ Text = 'MYSECRETKEY'; Expected = 'JVMVGRKDKJCVIS2FLE======' }   # only Base32 characters, must still be converted
        @{ Text = 'Hello123'; Expected = 'JBSWY3DPGEZDG===' }
        @{ Text = 'MySecretKey!'; Expected = 'JV4VGZLDOJSXIS3FPEQQ====' }
        @{ Text = '12345678901234567890'; Expected = 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ' }
    ) {
        InModuleScope OATHTokens -Parameters $_ {
            ConvertTo-Base32 -InputString $Text -InputFormat Text | Should -BeExactly $Expected
        }
    }

    It 'converts hex <Hex> to <Expected>' -ForEach @(
        @{ Hex = '3a085cfcd4618c61dc235c300d7a70c4'; Expected = 'HIEFZ7GUMGGGDXBDLQYA26TQYQ======' }
        @{ Hex = '0123456789abcdef'; Expected = 'AERUKZ4JVPG66===' }
        @{ Hex = '0123456789ABCDEF'; Expected = 'AERUKZ4JVPG66===' }
    ) {
        InModuleScope OATHTokens -Parameters $_ {
            ConvertTo-Base32 -InputString $Hex -InputFormat Hex | Should -BeExactly $Expected
        }
    }

    It 'passes Base32 through, normalised to upper case' {
        InModuleScope OATHTokens {
            ConvertTo-Base32 -InputString 'jbsw y3dp' -InputFormat Base32 | Should -BeExactly 'JBSWY3DP'
        }
    }

    It 'rejects invalid Base32 input' {
        InModuleScope OATHTokens {
            ConvertTo-Base32 -InputString 'NOT-BASE32!' -InputFormat Base32 -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        }
    }

    It 'round-trips through ConvertFrom-Base32' {
        InModuleScope OATHTokens {
            $b32 = ConvertTo-Base32 -InputString 'a1b2c3d4e5f60718293a4b5c6d7e8f9012345678' -InputFormat Hex
            ConvertFrom-Base32 -Base32String $b32 -AsHexString | Should -Be 'A1B2C3D4E5F60718293A4B5C6D7E8F9012345678'
        }
    }

    It 'public Convert-Base32 uses the same conversion' {
        Convert-Base32 -InputString 'MYSECRETKEY' -InputFormat Text | Should -BeExactly 'JVMVGRKDKJCVIS2FLE======'
    }
}
