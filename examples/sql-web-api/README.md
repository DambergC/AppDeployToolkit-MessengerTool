# SQL Server REST API example

This example exposes two sample SQL Server stored procedures through [Data API builder (DAB)](https://learn.microsoft.com/en-us/azure/data-api-builder/) and IIS. It is independent of the MessengerTool database. Use a disposable database for this walkthrough and replace the sample procedures with your own reviewed procedures before using real data. It is not a general SQL query endpoint.

## Before you begin

You need:

- A domain-joined Windows Server for IIS and DAB, and access to a SQL Server 2016 or later instance.
- Administrator access to the IIS server and DBA access to SQL Server.
- A dedicated domain service account for DAB, an AD group for API users, and an HTTPS certificate trusted by clients.
- A SQL Server TLS certificate trusted by the IIS server and matching the SQL Server DNS name.
- The files in this directory on the IIS server. Run the file-copy and `sqlcmd` commands below from this directory.

Replace the example names throughout: `EXAMPLE\SqlApiService` is the DAB service account, `EXAMPLE\SqlApiUsers` is the allowed group, `sql.example.test` is the SQL Server, and `api.example.test` is the IIS hostname. The examples use SQL port `1433`; use your actual port.

**Security:** DAB must listen only on `127.0.0.1:5000`, behind IIS with HTTPS and Windows authentication. DAB's `Unauthenticated` provider treats every request as anonymous; the sample's anonymous permissions are safe only if all access to DAB is controlled. Local users and processes can bypass IIS through loopback, so restrict interactive access and other workloads on this server to trusted administrators. Never expose the DAB port to remote clients. Both operations are available to the same AD group; use separate, tested authorization gates if read and write access must differ. SQL sees the service account, not the Windows caller.

## 1. Create the database

As a DBA, create a disposable database in SQL Server:

```sql
CREATE DATABASE [SqlApiExample];
GO
```

From a machine with `sqlcmd` and a connection to SQL Server, run this from the example directory using a DBA account. Replace the server and port:

```powershell
sqlcmd -S 'sql.example.test,1433' -d 'SqlApiExample' -E -b -i '.\example-database.sql'
if ($LASTEXITCODE -ne 0) { throw 'Example database schema installation failed.' }
```

The script creates a table and two procedures. It stops rather than overwriting existing example objects.

Create a SQL login and database user for the DAB service account. Replace `EXAMPLE\SqlApiService` with the actual domain account:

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

Do not grant direct table access, `db_owner`, or server administrator rights. Confirm DAB can discover procedure result metadata with these grants. The procedures and table must retain compatible ownership for SQL Server ownership chaining.

## 2. Install DAB

On the IIS server, download and install the [.NET 10 SDK for Windows](https://dotnet.microsoft.com/download/dotnet/10.0) (normally x64). The sample is tested with DAB **2.1.7**, which targets .NET 10.

Open a new PowerShell session **as the domain service account that will run DAB**. A .NET global tool is installed per user, so installing it as an administrator does not install it for a different service account. Follow your organization's policy for temporarily signing in as the service account.

```powershell
dotnet --version
dotnet tool list --global
```

If `Microsoft.DataApiBuilder` is not listed, install it:

```powershell
dotnet tool install --global Microsoft.DataApiBuilder --version 2.1.7
if ($LASTEXITCODE -ne 0) { throw 'DAB installation failed.' }
```

If it is already installed at a different version, use `dotnet tool update --global Microsoft.DataApiBuilder --version 2.1.7` instead, or validate and pin the version you intend to deploy.

Find and test the installed command. The Windows installation may provide `dab.cmd` rather than `dab.exe`; do not assume `dab.exe` exists or that the tools directory is on `PATH`.

```powershell
$tools = Join-Path $env:USERPROFILE '.dotnet\tools'
$dab = Join-Path $tools 'dab.cmd'
if (-not (Test-Path -LiteralPath $dab)) {
    $dab = Join-Path $tools 'dab.exe'
}
if (-not (Test-Path -LiteralPath $dab)) {
    throw "DAB was not found in $tools. Check the installation and the current account."
}
& $dab --version
if ($LASTEXITCODE -ne 0) { throw 'DAB failed to start.' }
$dab
```

Record the full path printed by the last command for step 3. If you deliberately installed DAB with `--tool-path`, look in that directory instead. For other installation options, see Microsoft's [DAB CLI instructions](https://learn.microsoft.com/en-us/azure/data-api-builder/command-line/install).

## 3. Prepare the configuration and startup script

As an administrator, run the following from the example directory on the IIS server:

```powershell
$installRoot = 'C:\Program Files\SqlApiExample'
New-Item -ItemType Directory -Path $installRoot -Force | Out-Null
Copy-Item '.\dab-config.json' $installRoot
Copy-Item '.\iis-web.config' (Join-Path $installRoot 'web.config')
```

Restrict changes to this directory and the startup script to administrators. Grant the DAB service account read/execute access, not write access. The DAB configuration enables only the two sample procedures and disables GraphQL; review any changes to routes or permissions.

Create `C:\Program Files\SqlApiExample\Start-Dab.ps1` with the following content. Replace the SQL server, port, database, and `$dab` path with your values from steps 1 and 2. The connection string uses Windows integrated authentication and contains no SQL password.

```powershell
$ErrorActionPreference = 'Stop'
$env:SQL_API_CONNECTION_STRING = 'Server=tcp:sql.example.test,1433;Database=SqlApiExample;Integrated Security=true;Encrypt=true;TrustServerCertificate=false;'
$env:ASPNETCORE_URLS = 'http://127.0.0.1:5000'

$dab = 'C:\Users\SqlApiService\.dotnet\tools\dab.cmd'
$config = 'C:\Program Files\SqlApiExample\dab-config.json'
if (-not (Test-Path -LiteralPath $dab)) { throw "DAB command not found: $dab" }
if (-not (Test-Path -LiteralPath $config)) { throw "DAB configuration not found: $config" }

& $dab start --config $config
exit $LASTEXITCODE
```

Keep the listener on `127.0.0.1` and use the exact `.cmd` or `.exe` path found under the service account. Trust the SQL Server certificate and use its matching DNS name; do not disable certificate validation.

## 4. Start DAB with Task Scheduler

Create a task on the IIS server:

1. On **General**, select the dedicated DAB service account and **Run whether user is logged on or not**. Give the account the **Log on as a batch job** right, but not local administrator rights.
2. On **Triggers**, add **At startup**. Add a short delay if the network is not ready immediately.
3. On **Actions**, choose **Start a program**. Set the program to `powershell.exe`, the arguments to `-NoLogo -NoProfile -NonInteractive -ExecutionPolicy AllSigned -File "C:\Program Files\SqlApiExample\Start-Dab.ps1"`, and **Start in** to `C:\Program Files\SqlApiExample`.
4. On **Settings**, allow restart after failure, set **If the task is already running** to **Do not start a new instance**, and do not set a time limit that stops the long-running task.

Sign the startup script with your organization's code-signing certificate for `AllSigned`, or follow your organization's PowerShell signing policy.

Start the task manually once. Verify that it stays running and that port `5000` listens only on `127.0.0.1`, for example with `Get-NetTCPConnection -State Listen -LocalPort 5000`. If it fails, check Task Scheduler history and the last-run result; during controlled troubleshooting, run the script interactively as the task account to see startup errors. Do not open the DAB port in the firewall.

## 5. Configure IIS

On the IIS server, run elevated PowerShell:

```powershell
Install-WindowsFeature Web-Server, Web-Windows-Auth, Web-Url-Auth, Web-Http-Logging, Web-Mgmt-Console
```

Install the Microsoft IIS extensions separately, in this order: [URL Rewrite](https://www.iis.net/downloads/microsoft/url-rewrite), then [Application Request Routing (ARR) 3.0](https://www.iis.net/downloads/microsoft/application-request-routing). Check compatibility with your Windows Server and IIS version.

1. In IIS Manager, select the **server** node. Open **Application Request Routing Cache** → **Server Proxy Settings**, select **Enable proxy**, and apply.
2. Under **Sites** → **Add Website**, create a dedicated site. Set its physical path to `C:\Program Files\SqlApiExample` and grant its application-pool identity read, not write, access.
3. Add an **https** binding for your API hostname, such as `api.example.test`, and select the trusted certificate. Do not add an HTTP binding. Restrict inbound network access to intended clients.
4. In the site's **Authentication**, enable **Windows Authentication** and disable **Anonymous Authentication**. Configure SPNs/Kerberos as required by your environment.
5. Edit `C:\Program Files\SqlApiExample\web.config` and replace `EXAMPLE\SqlApiUsers` with the actual AD group. The sample clears inherited authorization rules, allows that group, forwards only `GET /api/ExampleRead` and `POST /api/ExampleWrite`, and rejects other paths and methods. Check that inherited rules, child applications, alternate bindings, or other sites do not bypass these controls.

Configure IIS logging and retention according to policy. Avoid logging sensitive query strings. The firewall does not prevent local processes from reaching the loopback DAB listener.

## 6. Verify end to end

From a domain user's Windows PowerShell session on a client, replace the URL with your IIS hostname and run:

```powershell
$base = 'https://api.example.test'
$body = @{ Id = 123; ItemText = 'Hello from PowerShell' } | ConvertTo-Json

Invoke-RestMethod -Uri "$base/api/ExampleWrite" -Method Post `
    -UseDefaultCredentials -ContentType 'application/json' -Body $body

Invoke-RestMethod -Uri "$base/api/ExampleRead?Id=123" -Method Get `
    -UseDefaultCredentials
```

The write inserts the item and the read returns it. Use a new positive ID for each write; SQL rejects duplicates. `Invoke-RestMethod` throws on HTTP errors. DAB returns only the first result set of a stored procedure and requires discoverable result metadata.

Before production use, verify that:

- An authorized group member can call both operations over HTTPS, while an unauthorized user and an anonymous caller cannot.
- Unapproved routes and methods are rejected, and a remote client cannot reach port `5000`.
- DAB listens only on loopback, SQL TLS validation succeeds, and the service account has only the required SQL permissions.
- The task starts after a server restart and recovers according to policy. Certificates, DNS, authentication, firewall rules, file permissions, and log retention match your environment.

## Troubleshooting

- **`dab.exe` not recognized:** Run the path lookup in step 2. The command may be `dab.cmd`; the global tools directory may also be missing from the current `PATH`. Check that the tool is installed for the account running it.
- **Task does not start:** Check its account, the exact DAB path, script signature, Task Scheduler history, and SQL connectivity. Test the script as the task account.
- **401 / 403:** Check IIS Windows authentication and the user's AD group membership.
- **404:** Expected for unapproved paths or methods; otherwise check the URL and IIS rewrite rules.
- **502 or DAB error:** Check the backend task, loopback listener, SQL connection, certificate, and procedure permissions. Avoid recording sensitive request data in logs.

See also [DAB stored procedures](https://learn.microsoft.com/en-us/azure/data-api-builder/concept/rest/stored-procedures), [IIS reverse proxy](https://learn.microsoft.com/en-us/iis/extensions/url-rewrite-module/reverse-proxy-with-url-rewrite-v2-and-application-request-routing), and [DAB authentication](https://learn.microsoft.com/en-us/azure/data-api-builder/concept/security/authenticate-unauthenticated).
