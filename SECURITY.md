# Security Policy

## Reporting a vulnerability

Please do not report security vulnerabilities through public GitHub issues, discussions, or pull requests.

Once maintainers have enabled GitHub's **Private vulnerability reporting** feature for this public repository, use it to submit a report:

1. Open the repository's **Security** tab.
2. Select **Report a vulnerability**.
3. Provide a description of the issue, its potential impact, and steps to reproduce it.

Maintainers must enable this feature under **Settings → Advanced Security** after the repository becomes public; it is not enabled automatically by adding this file.

If private vulnerability reporting is unavailable, contact the repository maintainer privately through their GitHub profile. Please do not disclose the issue publicly before a fix or coordinated disclosure has been agreed.

## Scope

Reports are especially useful when they identify a concrete security impact involving DeveloperEnvironment itself, such as unintended modification or removal of project files, unsafe handling of configuration sources or installation receipts, or unexpected interaction with Git working directories.

Please include the affected version, PowerShell version, operating system, relevant command and parameters, and a minimal reproduction where possible. Do not include credentials, access tokens, private repository contents, or other sensitive information in a report.

## Supported versions

Security fixes are generally made against the latest released version. Users should update to the latest release before reporting an issue when practical.
