# SQL Server REST API example

This standalone example uses [Microsoft Data API builder (DAB)](https://learn.microsoft.com/en-us/azure/data-api-builder/) to expose two approved SQL Server stored procedures to Windows PowerShell. It is independent of the MessengerTool database and does not change the existing client or server scripts. Replace the sample contracts with your own reviewed procedures before using real data. This is not a general SQL query endpoint.

The steps below are a reference deployment for a trusted Windows Server running both DAB and IIS. Adapt names, paths, account provisioning, firewall rules, and certificate deployment to your organization. Test the complete deployment before allowing production access.

## Security boundary

DAB must listen **only on loopback** on the IIS server. IIS terminates HTTPS, requires Windows authentication, allows only the configured AD group, and forwards only `GET /api/ExampleRead` and `POST /api/ExampleWrite` to DAB. The sample grants both operations to the same group; use separate gateways or explicitly tested route-specific authorization if read and write users must differ.

DAB's `Unauthenticated` provider treats **every** request as anonymous, even after IIS authenticates it. The `anonymous` execute permissions in the DAB configuration are intentional and safe only while every path to DAB is controlled. A firewall alone does not stop local users or processes from bypassing IIS through loopback: restrict interactive access and other workloads on this server to trusted administrators, and verify isolation. Do not publish DAB directly or bind it to a network interface. DAB and SQL see the service identity, not the Windows caller; this example cannot enforce per-user SQL permissions or trustworthy per-user SQL audit attribution.

## Prerequisites

- A supported, domain-joined Windows Server with IIS management access.
- A supported .NET SDK and the DAB CLI. The checked-in configuration was tested with DAB **2.1.7**; pin that version for the walkthrough and validate compatibility before upgrading.
- An IIS HTTPS certificate trusted by clients, with a DNS name matching the API URL.
- SQL Server 2016 or later, DBA access, and a trusted SQL Server TLS certificate matching the SQL server name.
- An AD group for authorized API users and a dedicated domain service identity for DAB. The identity needs only the SQL permissions listed below and permission to run the scheduled task; it must not be a local administrator.
- Network access from the IIS server to SQL Server and from intended clients to IIS over HTTPS. Do not allow remote client access to the DAB port (`5000`).
- The IIS **Windows Authentication**, **URL Authorization**, **URL Rewrite**, and **Application Request Routing (ARR)** components.

Use the sample files in this directory: `example-database.sql`, `dab-config.json`, and `iis-web.config`.

## 1. Create the example database and SQL permissions

Use a disposable, non-system database. The sample is separate from the MessengerTool database. As a DBA, create a database if one does not already exist:

```sql
CREATE DATABASE [SqlApiExample];
GO
```

From a machine with `sqlcmd`, execute the checked-in schema script once from this directory. Substitute the SQL Server name and port:

```powershell
sqlcmd -S 'sql.example.test,1433' -d 'SqlApiExample' -E -b -i '.\example-database.sql'
if ($LASTEXITCODE -ne 0) { throw 'Example database schema installation failed.' }
```

The script creates one table and two stored procedures. It refuses to overwrite conflicting example objects and does not create database users or grant permissions.

As a DBA, create a Windows login and database user for the DAB service identity, then grant only procedure execution and metadata visibility. Replace the principal with the actual domain account:

```sql
USE [master];
GO
CREATE LOGIN [EXAMPLE\SqlApiService] FROM WINDOWS;
GO
USE [SqlApiExample];
GO
CREATE USER [EXAMPLE\SqlApiService] FOR LOGIN [EXAMPLE\SqlApiService];
GO
GRANT EXECUTE, VIEW DEFINITION ON OBJECT::dbo.usp_ExampleApiRead TO [EXAMPLE\SqlApiService];
GRANT EXECUTE, VIEW DEFINITION ON OBJECT::dbo.usp_ExampleApiWrite TO [EXAMPLE\SqlApiService];
GO
```

Do not grant direct table access, `db_owner`, or server-level administrative roles. Confirm the DAB version can discover procedure result metadata with these grants. The two procedures and their table must retain compatible ownership for SQL Server ownership chaining.

## 2. Install DAB and prepare its files

On the Windows Server that will host IIS, install the supported .NET SDK and DAB CLI using Microsoft's [DAB CLI installation instructions](https://learn.microsoft.com/en-us/azure/data-api-builder/command-line/install). Install the CLI as the **same service identity** that will run the scheduled task, so the task can find that identity's .NET global tool. For the version used by this example:

```powershell
dotnet tool install --global Microsoft.DataApiBuilder --version 2.1.7
dab --version
Get-Command dab.exe | Select-Object -ExpandProperty Source
```

If a different version is already installed, use `dotnet tool update --global Microsoft.DataApiBuilder --version 2.1.7` or validate and pin the version you intend to deploy. Record the full path returned by `Get-Command`; it is used in the startup script below.

Create a protected application directory and copy the configuration there. Run these commands from the example directory, changing the destination if required:

```powershell
$installRoot = 'C:\Program Files\SqlApiExample'
New-Item -ItemType Directory -Path $installRoot -Force | Out-Null
Copy-Item '.\dab-config.json' $installRoot
Copy-Item '.\iis-web.config' (Join-Path $installRoot 'web.config')
```

The DAB config reads its SQL connection string from `SQL_API_CONNECTION_STRING` and exposes only the two stored procedures. Leave GraphQL disabled and do not add entities or permissions without reviewing their routes and access. Restrict modification of this directory and the startup script to administrators; grant the DAB identity read/execute access only.

## 3. Run DAB at startup with Task Scheduler

Create `C:\Program Files\SqlApiExample\Start-Dab.ps1` with the following content. Replace the SQL host, database, port, and DAB executable path. The connection string uses Windows integrated authentication; it contains no SQL password.

```powershell
$ErrorActionPreference = 'Stop'
$env:SQL_API_CONNECTION_STRING = 'Server=tcp:sql.example.test,1433;Database=SqlApiExample;Integrated Security=true;Encrypt=true;TrustServerCertificate=false;'
$env:ASPNETCORE_URLS = 'http://127.0.0.1:5000'

$dab = 'C:\Users\SqlApiService\.dotnet\tools\dab.exe'
$config = 'C:\Program Files\SqlApiExample\dab-config.json'
if (-not (Test-Path -LiteralPath $dab)) { throw "DAB executable not found: $dab" }
if (-not (Test-Path -LiteralPath $config)) { throw "DAB configuration not found: $config" }

& $dab start --config $config
exit $LASTEXITCODE
```

The `dab.exe` path can differ; use the full path found in step 2. Keep the listener URL exactly on `127.0.0.1`. Install and trust the SQL Server certificate with a matching DNS name; do not set `TrustServerCertificate=true` to work around certificate errors. Protect the script from modification by the task identity and other non-administrators. Follow your organization's PowerShell script signing policy.

In **Task Scheduler**, create a task with these settings:

1. On **General**, set the task to run as the dedicated DAB domain service identity, whether or not that identity is logged on. Do not grant the identity local administrator rights. Ensure it has the required “Log on as a batch job” right.
2. On **Triggers**, add **At startup**. A short startup delay is appropriate if the machine's network is not ready immediately.
3. On **Actions**, start `powershell.exe` with arguments `-NoLogo -NoProfile -NonInteractive -ExecutionPolicy AllSigned -File "C:\Program Files\SqlApiExample\Start-Dab.ps1"`. Set **Start in** to `C:\Program Files\SqlApiExample`. Sign the script with your organization's code-signing certificate before using `AllSigned`; if your policy requires another setting, follow that policy rather than weakening it.
4. On **Settings**, allow the task to restart after failure and set **If the task is already running** to **Do not start a new instance**. Do not configure it to stop merely because it has been running for a long time.

Run the task once to confirm it starts, then verify on the server that `http://127.0.0.1:5000` is listening locally and that the task remains running. Check Task Scheduler history and its last-run result if startup fails; during controlled troubleshooting, run the script interactively as the task identity to view DAB startup errors. Do not add a network binding or an inbound firewall allowance for port `5000`.

## 4. Configure IIS as the HTTPS gateway

Run elevated PowerShell on the IIS server to install the IIS role services. URL Rewrite and ARR are separate IIS extensions: install [URL Rewrite](https://www.iis.net/downloads/microsoft/url-rewrite) first, then [ARR 3.0](https://www.iis.net/downloads/microsoft/application-request-routing). Use the x64 installers from Microsoft and verify compatibility with your Windows Server and IIS version. They are not included in the role-service command:

```powershell
Install-WindowsFeature Web-Server, Web-Windows-Auth, Web-Url-Auth, Web-Http-Logging, Web-Mgmt-Console
```

In IIS Manager, select the **server** node, open **Application Request Routing Cache** → **Server Proxy Settings**, select **Enable proxy**, and apply the change. Create a dedicated IIS site for this API using **Sites** → **Add Website**:

1. Set the physical path to `C:\Program Files\SqlApiExample`, or another directory containing the checked-in `web.config`. Grant the IIS site's application-pool identity read access to the files; do not grant it write access.
2. Set the binding type to **https**, select the trusted certificate, and set the API host name, such as `api.example.test`. Do not add an HTTP binding. Restrict inbound network access to intended clients.
3. For this site, open **Authentication**, enable **Windows Authentication**, and disable **Anonymous Authentication**. Configure SPNs/Kerberos as required by your IIS identity and organization. Confirm the Windows Authentication and URL Authorization role services are installed.
4. Edit `web.config` and replace `EXAMPLE\SqlApiUsers` with the actual domain and AD group. The file clears inherited authorization rules, allows that group, rewrites only the approved GET and POST routes to `127.0.0.1:5000`, and returns 404 for other paths or methods. Confirm that no inherited rules, child applications, alternate bindings, or other sites expose DAB around these controls.
5. Configure IIS logging and retention according to policy. Avoid logging sensitive query strings. Keep the DAB port unreachable from remote hosts; remember that local processes can still connect to a loopback listener.

The IIS group rule in this example grants the same AD group both read and write access. If that is not acceptable, do not rely on the current rule as route-specific authorization; implement and test separate authorization gates before deployment.

## 5. Verify the deployment

From an authorized domain user's Windows PowerShell session, try both API operations using the sample below. Use a new positive ID for each write; SQL rejects duplicate IDs.

```powershell
$base = 'https://api.example.test'
$body = @{ Id = 123; ItemText = 'Hello from PowerShell' } | ConvertTo-Json

Invoke-RestMethod -Uri "$base/api/ExampleWrite" -Method Post `
    -UseDefaultCredentials -ContentType 'application/json' -Body $body

Invoke-RestMethod -Uri "$base/api/ExampleRead?Id=123" -Method Get `
    -UseDefaultCredentials
```

Before enabling production access, verify all of the following from the actual deployment:

- The authorized AD group can call both operations over valid HTTPS; an unauthorized domain account and an anonymous caller cannot.
- Unapproved paths and methods are rejected, and the DAB port is unreachable from a remote machine.
- The DAB listener is bound only to loopback; the service identity has only the required SQL procedure permissions; SQL TLS validation succeeds.
- The task starts DAB after a server restart and recovers according to policy after a failure. Monitor task state, IIS logs, and SQL availability without recording sensitive values.
- The IIS certificate, DNS name, Windows authentication behavior, authorization, firewall rules, file permissions, and log retention match the production environment.

`Invoke-RestMethod` throws on HTTP errors; handle those errors in calling scripts. Avoid placing sensitive input in GET query strings because URLs may be logged. DAB returns only the first result set of a stored procedure and requires discoverable result metadata.

Common symptoms: **401** usually indicates Windows authentication is missing or misconfigured; **403** usually indicates the authenticated identity is not in the allowed group; **404** is expected for unapproved paths and methods; **502** or a DAB error usually indicates the backend task, listener, SQL connection, or procedure permissions need investigation. Check IIS logs and Task Scheduler history while avoiding disclosure of sensitive request data.

See [DAB stored procedures](https://learn.microsoft.com/en-us/azure/data-api-builder/concept/rest/stored-procedures), [IIS reverse proxy](https://learn.microsoft.com/en-us/iis/extensions/url-rewrite-module/reverse-proxy-with-url-rewrite-v2-and-application-request-routing), and [DAB authentication](https://learn.microsoft.com/en-us/azure/data-api-builder/concept/security/authenticate-unauthenticated).
