# Copy to LiveTestSettings.psd1 (gitignored) and fill in for your dev tenant.
# App credentials are read from the macOS keychain (see Connect-OATHTestTenant.ps1), never from this file.
@{
    TenantId = '00000000-0000-0000-0000-000000000000'
    # Users with no admin roles and no other OATH methods; they're assigned and unassigned test tokens
    User1    = 'oath-t1@contoso.com'
    User2    = 'oath-t2@contoso.com'
    # A UPN containing an apostrophe, to test escaping
    UserQuote = "o'brien.oath@contoso.com"
}
