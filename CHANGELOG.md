# Changelog
All notable changes to the OATH Tokens module will be documented in this file.

## [0.7.0] - 2026-11-28
### Breaking changes
- Users are looked up by object ID or user principal name only. The display-name and mail fallback, which could silently pick the wrong user, is removed.
- `Remove-OATHToken` refuses assigned tokens (Entra can't delete them). Use the new `-UnassignFirst` switch to unassign and remove in one step.
- `Set-OATHTokenActive` has two parameter sets (code or secret) with `-TokenId` or `-SerialNumber`, and assigns unassigned tokens instead of failing.
- Serial numbers are matched exactly and case-sensitively, as Entra does. Lookups that matched several tokens now fail instead of using the first match.
- Hex and text secrets made only of Base32 characters are now converted. Earlier versions passed them through unchanged and stored the wrong secret. Tokens added that way don't accept codes from the physical token; re-add them with 0.7.0.
- Assigning, activating, deactivating and unassigning need `UserAuthenticationMethod.ReadWrite.All` (or `UserAuthMethod-HardwareOATH.ReadWrite.All`), and user lookups need `User.Read.All`. Earlier versions only documented `Policy.ReadWrite.AuthenticationMethod` and `Directory.Read.All`.

### Added
- `Disable-OATHToken` deactivates a token without unassigning it.
- `Set-OATHTokenActive` assigns and activates an unassigned token in one call (by ID or serial number), and accepts `-DisplayName`.
- `Add-OATHToken` creates several tokens with Graph's bulk create, adds `-TimeIntervalInSeconds` and `-HashFunction`, accepts objects such as `Import-Csv` rows, and resolves UPNs in `assignTo`.
- `Get-OATHToken` filters on the server, supports the `failedActivation` status (`-Status failedActivation`, `-FailedActivationOnly`), and `-UserId -Methods` reads a user's hardware OATH methods.
- `Import-OATHToken -InputObject` works, and tokens with `activate = true` are assigned and activated.
- Menu options to deactivate a token and list failed activations.
- Unit tests (run in CI) and a live-tenant test suite.

### Fixed
- Failed assignments were reported as successful: an undocumented PATCH fallback returned 204 without assigning. Only the documented Graph calls are used now.
- Activating from a secret generated the wrong code for 60-second and SHA256 tokens.
- Secrets and verification codes appeared in verbose output.
- The documented permissions were not enough for assigning and activating. The README now lists the permissions and roles for each task.
- Errors from Graph are shown with their cause, such as a missing permission, the 5-method limit, a duplicate serial or secret, or a rejected code.
- `-ErrorAction SilentlyContinue` no longer skips input validation in `Set-OATHTokenActive`.
- Menu errors no longer end the session, and each failure is printed once.
- Retries honour Graph's Retry-After header.
- The publish workflow skips versions that are already on the PowerShell Gallery instead of failing.

## [0.5.0] - 2025-03-25
### Changed
- Adopted PowerShell standard pattern for module imports that dot-sources all functions directly
- Updated `Get-OATHToken` and `Show-OATHTokenMenu` to gracefully handle Graph connection failures

### Fixed
- Resolved persistent issues with private function accessibility
- Streamlined the module loading process for better reliability across different environments

## [0.4.0] - 2025-03-24
### Fixed
- Resolved critical module loading issue where private functions were not accessible when installed from PowerShell Gallery
- Implemented proper function registration system for private functions to ensure they're available to all public functions
- Fixed module scope handling to improve reliability when loaded in different contexts

## [0.3.0] - 2025-03-24
### Changed
- Modified permission handling in Graph connections to continue with warnings instead of throwing errors
- Improved module loading with organized dependency management
- Standardized alias creation across all module files for consistency
- Removed redundant code

### Fixed
- Resolved conflict with Convert-Base32 function being loaded twice
- Fixed module import warnings related to alias creation

## [0.2.0] - 2025-03-24
### Changed
- During the check for connection to Graph an error was thrown if scopes not found
- Now warns on missing scopes but doesn't throw error

## [0.1.0] - 2025-03-23
### Added
- Initial release of the OATH Token Management module
