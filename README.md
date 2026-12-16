# AppDeployToolkit-MessengerTool

[English](README.md) | [Svenska](README.sv.md)

Script-based, group-targeted notifications from SQL Server to interactive Windows sessions. Administrators import computer groups from Active Directory and queue messages; the client polls SQL and displays a single-button AppDeployToolkit dialog. Acknowledgement and repeat state are stored locally per computer in HKLM, not as delivery history in SQL.

## Repository scripts

- `src\Server\Import-ToastADComputers.ps1` imports computers selected by an AD filter, OU, or group. Group selections synchronize membership; `-WhatIf` previews SQL changes.
- `src\Server\Send-ToastMessage.ps1` queues plain-text messages with an expiry and optional repeat settings.
- `src\Server\Start-ToastMessageGui.ps1` opens a WPF message composer using the same sender.
- `src\Client\Start-ToastClient.ps1` polls for eligible messages. Use `-Once` for a single pass or `-PollSeconds` to set the polling interval. `-DebugLogging` enables additional diagnostics.
- `deploy\Initialize-ToastReadState.ps1` provisions local read-state storage on each client.
- `deploy\Register-ToastClientTask.ps1` registers the client as a scheduled task, either as SYSTEM or as the interactive user.
- `deploy\Initialize-ToastLogging.ps1` checks that the Windows Temp directory exists and prints its path; it does not change permissions or create log files.

The scripts use the modules in `src\Module` and the checked-in AppDeployToolkit dependency. SQL installation scripts are in `sql`. See [database maintenance](sql/Database-Maintenance.md) for operational SQL queries.

For an independent SQL Server REST API example callable from PowerShell, see [SQL Web API example](examples/sql-web-api/README.md). It does not replace the toolkit's direct SQL connection.

## Requirements

- 64-bit Windows with 64-bit Windows PowerShell 5.1 or PowerShell 7.
- SQL Server 2016 or later, an empty database for initial installation, and DBA access to install the schema.
- Network access to SQL Server and a trusted TLS certificate whose name matches the configured server name.
- `sqlcmd` on the installation computer. The administration computer also needs the RSAT `ActiveDirectory` module.
- For SYSTEM-mode client dialogs, the included PSAppDeployToolkit 4.1.8 dependency and an active user session.

## Install and configure

Deploy the repository, including `Dependencies\PSAppDeployToolkit\4.1.8`, to a protected local directory such as `C:\Program Files\AppDeployToolkit-MessengerTool`. Allow only administrators to modify scripts, dependencies, and configuration. Create local configuration files from `config\config.example.psd1`:

```powershell
$root = 'C:\Program Files\AppDeployToolkit-MessengerTool'
Copy-Item "$root\config\config.example.psd1" "$root\config\config.psd1"
Copy-Item "$root\config\config.example.psd1" "$root\config\admin.local.psd1"
```

Set the SQL server, database, port, authentication mode, and toolkit module path in each file. Keep `Encrypt = $true` and `TrustServerCertificate = $false` by default. If you deliberately trust a SQL server with an untrusted/self-signed certificate, setting `TrustServerCertificate = $true` in that machine's configuration bypasses certificate-chain and server-name validation; use this only for a controlled endpoint. The administrator GUI also exposes this opt-in for its XML configuration. Prefer installing the issuing CA certificate on each connecting machine. The client and administrator configuration should point to the same SQL database; do not distribute the administrator configuration to clients. Local configuration files are git-ignored.

Create a new, empty application database, then run `sql\Install-ToastDatabase.sql` against that database as a DBA. This is a first-install script, not an upgrade or repair script. Grant the administration identity the `ToastMessageAdmin` role and the client identity the least-privilege `ToastClientReader` role. In SYSTEM mode, the client authenticates to remote SQL as its domain computer account.

## Use the scripts

Preview importing an AD group, then rerun without `-WhatIf` to apply:

```powershell
$root = 'C:\Program Files\AppDeployToolkit-MessengerTool'
$config = Join-Path $root 'config\admin.local.psd1'
& "$root\src\Server\Import-ToastADComputers.ps1" `
    -ConfigPath $config -Tag 'IT-TEST' `
    -SearchBase 'CN=ToastPilot,OU=Groups,DC=example,DC=test' -WhatIf
```

Queue a message with an expiry duration:

```powershell
& "$root\src\Server\Send-ToastMessage.ps1" `
    -ConfigPath $config -GroupName 'IT-TEST' `
    -Title 'Planned maintenance' -Body 'Please save your work.' `
    -ActiveDuration 2 -DurationUnit Hours
```

Provision read-state storage on each client in elevated 64-bit PowerShell, then test a single client poll in the intended user context:

```powershell
$clientConfig = Join-Path $root 'config\config.psd1'
& "$root\deploy\Initialize-ToastReadState.ps1" -ConfigPath $clientConfig
& "$root\src\Client\Start-ToastClient.ps1" -ConfigPath $clientConfig -Once
```

`ActiveDuration` must be a positive integer and be paired with `DurationUnit` (`Days`, `Hours`, or `Minutes`). Alternatively, use `ExpiresUtc` with a timestamp that includes a timezone. The two expiry modes cannot be combined. Optionally provide a future timezone-qualified `-PublishUtc` to schedule publication; otherwise the message is available immediately. Duration starts at publication, and an explicit expiry must be later than publication. Clients receive messages on their next poll after publication. Queueing confirms only that it was queued, not that it was delivered or acknowledged.

## WPF message composer

On the administration computer, launch the GUI in an interactive **64-bit Windows PowerShell 5.1 or PowerShell 7** session with STA enabled:

```powershell
powershell.exe -NoProfile -STA -File "C:\Program Files\AppDeployToolkit-MessengerTool\src\Server\Start-ToastMessageGui.ps1"
# PowerShell 7:
pwsh.exe -NoProfile -STA -File "C:\Program Files\AppDeployToolkit-MessengerTool\src\Server\Start-ToastMessageGui.ps1"
```

The **Configuration** tab selects the active configuration for both sending and reading. It uses two columns without page scrolling. It can use the existing `config\admin.local.psd1`, including its SQL authentication settings, or a GUI XML file. To create XML, enter the SQL server, database, TCP port, background color and queue-button accent (`#RRGGBB`), then select **Save XML settings**. Optionally enter the distinguished name of the OU containing AD groups, for example `OU=Groups,DC=example,DC=com`. The current OU field is used for group searches; saving XML persists it. With a `.psd1` configuration the field can be used for the current session but is not saved to the `.psd1`. Saving activates the file and applies the colors to the administration GUI only, not client dialogs; choose an accent with sufficient contrast against white text. XML uses Windows integrated authentication, encrypted SQL, and 15-second connection/command timeouts. Certificate validation is enabled by default. The **Trust the SQL server certificate without validation** option is an insecure workaround that bypasses certificate-chain and server-name checks; use it only if you deliberately trust the SQL server and cannot install its issuing CA certificate in Windows. Prefer fixing the server certificate or installing the CA. XML never stores credentials. Use the existing `.psd1` for SQL authentication or other TLS/timeout settings.

The suggested XML location is `%LOCALAPPDATA%\ToastMessageGui.xml`; when that file exists it is loaded automatically on startup. Otherwise the default is `config\admin.local.psd1`. Use `-ConfigPath` or **Browse** to select another file. Browsing an XML file also loads its settings and colors; manually changing the path does not populate the fields. Protect both configuration formats against unauthorized modification and do not distribute administrator configuration to clients.

On **Create message**, open the SQL group dropdown to load active groups from the configured database; use **Refresh** to reload it. Select a group, title (50 characters), and message (400 characters). Subtitle is optional (50 characters); blank acknowledgement button text uses `Stäng`. Open the saved template dropdown to fill the message fields. Choose immediate publication or a future date and time in **UTC**, then select expiry by UTC date and time or a positive number of minutes or hours after publication. Explicit expiry must be later than publication. The right-hand column scrolls when necessary. Repeat settings are not exposed in the GUI.

Select **Queue message** and confirm the target group and configuration. The form validates input before connecting, stays responsive while the existing sender runs, and displays the returned message ID or error. The SQL TCP precheck is enabled by default; disabling it does not bypass authentication or TLS.

On **Message Template**, enter a template name, title, optional subtitle and acknowledgement button text, and message, then choose **Save new template**. **Refresh templates** reads saved templates from SQL; selecting one fills the editing fields. Change those fields and choose **Update selected**, or choose **Delete selected template** and confirm. Saving new creates a separate template even when one is selected. None of these operations changes queued messages. Choose **Use selected in Create message** to populate the composer, then select the SQL group and expiry before queueing. The Create message dropdown also loads saved templates when opened. Older templates exceeding the GUI limits must be shortened before updating or using in the composer; they are not truncated. Templates store reusable content, not a group or expiry. Fresh installations grant `ToastMessageAdmin` template read, insert, update and delete permissions. For older databases, see the template compatibility steps in [database maintenance](sql/Database-Maintenance.md).

On **Import AD computers**, enter a SQL group name (maximum 128 characters), or select an existing SQL group, and choose a selection mode. The left column scrolls when necessary. For **AD group**, open the dropdown to load groups, or enter part of a name and select **Find groups**. Search text is matched literally, including wildcard characters. Group searches include the configured groups OU and its child containers; a blank OU searches the default domain. Select a distinguished name and confirm to import its recursive computer members. The group search shows at most 200 results.

For **OU/container or domain search**, enter an optional search-base distinguished name; leave it blank to search the default domain. Enter a PowerShell `Get-ADComputer -Filter` expression, such as `OperatingSystem -like 'Windows*'`, or use the default `*` for all computers in scope. This search base is separate from the configured groups OU. Confirm the scope and filter before importing.

Both modes add computer names and memberships used by client polling; neither removes existing memberships or reactivates inactive clients. An empty selection is rejected without changing SQL. Import requires the RSAT `ActiveDirectory` module and AD read access.

To inspect saved SQL membership without importing or connecting to AD, enter a SQL group name on **Import AD computers** and select **Show computers in SQL group**. The output lists all associated computers, including inactive computers, with an active flag and total count; it is not a live connectivity check. An empty or unknown group returns zero computers. Changing the group/configuration clears the output; after an import, select the button again to refresh. This uses the existing `ToastMessageAdmin` SELECT permissions on `ToastGroup`, `ToastClientGroup`, and `ToastClient`.

To delete a SQL group, select it in **Existing SQL groups**, choose **Delete selected SQL group**, and confirm. Its computer memberships are removed, but computer records and AD are unchanged. Deletion is blocked if messages, user memberships, or other records reference the group; no memberships are removed on failure. Fresh installations include the deletion procedure. For an existing database, a DBA must run `sql\Enable-ToastGroupDeletion.sql` first; it grants the administrator role permission to execute the procedure.

On **Existing messages**, select **Refresh from SQL** to read the latest 200 queued messages, including expired and cancelled messages, newest first. Select a row to read its full body or choose **Delete selected message** and confirm to permanently remove it. An already displayed dialog may remain open, and an audit record remains if auditing is enabled. Times are UTC; this is not delivery or acknowledgement history. The list is cleared when configuration changes, a refresh fails, or deletion fails. Tabs and closing are disabled while an operation runs. No SQL or AD connection is made just by opening the window.

On **Statistics**, select **Refresh statistics** to see all SQL groups and their total, active, and inactive computer memberships, plus the latest 200 messages and a per-poll content estimate. The estimate multiplies the UTF-16 byte size of each message's title, subtitle, body, and acknowledgement button text by the number of currently eligible active computers in its group. Scheduled messages not yet published, cancelled, expired, or inactive-group messages have zero eligible recipients. This is a content-payload estimate for one poll, not measured network usage; it excludes SQL/TDS and TLS overhead, polling metadata, and repeated polling while a message remains eligible.

For an **existing database**, a DBA must run `sql\Enable-ToastMessageBrowsing.sql` against the selected application database before using the browser; it grants `ToastMessageAdmin` read-only access to `dbo.ToastMessage`. Fresh installs already include this grant. The existing grant to read `dbo.ToastGroup` is also required. This exposes all queued message contents to members of that role.

For an **existing database**, a DBA must run `sql\Enable-ToastScheduledPublication.sql` as one batch in the database selected by the active configuration. It adds the nullable publication time and updates the queue and polling procedures transactionally; existing messages remain immediately available under their existing expiry. Fresh installations already include these changes. Immediate queueing works before the upgrade, but scheduled publication, the message browser, and statistics require it. If SQL reports that `usp_QueueToastMessage` has too many arguments, the configured database still has the old procedure; apply the upgrade there and verify the selected server and database before retrying.

Fresh installations include the computer import procedure. For an existing database, a DBA must run the current `sql\Enable-ToastGuiAdministration.sql` in the selected application database before using computer import. Message deletion also requires this script, including on fresh installations. It grants `ToastMessageAdmin` execution of the import and delete procedures. Existing user-import tables and data are retained for compatibility but are not used for delivery or converted to computers. If the GUI reports that `dbo.usp_ImportToastComputers` is missing, verify its active SQL server and database and have a DBA check that procedure there before retrying. Do not rerun the fresh-install script on an existing database.

The GUI needs the same SQL permissions and protected administrator configuration as the command-line sender; it does not require the client toolkit or AD module just to queue a message. Deploy the XAML file beside the launcher and keep the sibling `src\Module` and server scripts together. Queue success is not delivery confirmation. If the operation fails after SQL may have accepted it, inspect the server log and queue before retrying to avoid duplicates.

## Logs

Runtime logs are written directly to `%SystemRoot%\Temp`:

- Server scripts share `AppDeployToolkit-MessengerTool-Server.log`.
- The SYSTEM client writes `AppDeployToolkit-MessengerTool-Client-SYSTEM.log`.
- A user-mode client writes `AppDeployToolkit-MessengerTool-Client-<SID>.log`.

Entries use CMTrace-compatible formatting. Each active log rotates at 10 MB and retains up to five numbered archives (`.log.1` through `.log.5`); a `.log.lock` file serializes concurrent writers. The scripts do not create directories or change file permissions. Existing Windows permissions and the process identity control access. A log-write failure emits a warning and does not stop application processing.

Client logs can contain the message title, subtitle, and full message body. Protect and retain these files according to the sensitivity of the messages and the existing Temp-directory permissions. Repeated errors are summarized at most once every five minutes; recovery is logged when the error clears.

## Tests

On a system with PowerShell, Pester 5, and PSScriptAnalyzer, run the repository's checks with:

```powershell
Invoke-Pester -Path ./tests
Invoke-ScriptAnalyzer -Path ./src,./deploy -Recurse
```

The automated tests use mocks for SQL, AD, and UI-facing functionality; validate integrations against the target Windows, SQL Server, AD, TLS, and interactive-session environment before deployment.
