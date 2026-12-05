# SQL Server REST API example

This standalone example uses [Microsoft Data API builder (DAB)](https://learn.microsoft.com/en-us/azure/data-api-builder/) to expose two approved SQL Server stored procedures to Windows PowerShell. It is independent of the MessengerTool database and does not change the existing client or server scripts. Replace the sample contracts with your own reviewed procedures before using real data. The example is not a general SQL query endpoint.

## Security boundary

Run DAB on the same trusted Windows Server as IIS, listening **only on loopback**. IIS terminates HTTPS, requires Windows authentication and permits only the configured AD group. IIS forwards only `GET /api/ExampleRead` and `POST /api/ExampleWrite` to DAB. The sample grants both operations to the same group; use separate gateways or explicitly tested route-specific authorization if read and write users must differ.

DAB's `Unauthenticated` provider treats **every** request as anonymous, even after IIS authenticates it. The `anonymous` execute permissions in the DAB configuration are intentional and safe only while every path to DAB is controlled. A firewall alone does not stop local users or processes from bypassing IIS through loopback: restrict interactive access and other workloads on this server to trusted administrators, and verify isolation. Do not publish DAB directly, or bind it to a network interface. DAB and SQL see the service identity, not the Windows caller; this example cannot enforce per-user SQL permissions or trustworthy per-user SQL audit attribution.

## Configure

1. Install a supported [.NET SDK and DAB CLI](https://learn.microsoft.com/en-us/azure/data-api-builder/command-line/install) on the Windows server. This example was checked with DAB 2.1.7; verify compatibility when upgrading. Install IIS Windows Authentication, URL Authorization, URL Rewrite and Application Request Routing (ARR); enable ARR proxying. Use a dedicated IIS site with a trusted HTTPS certificate and DNS name, without an HTTP binding. Configure Windows authentication enabled, anonymous authentication disabled, and restrict network access to intended clients. Configure SPNs/Kerberos as needed for the IIS identity.
2. In a disposable, non-system SQL database, have a DBA execute `example-database.sql` once, e.g. `sqlcmd -S sql.example.test -d SqlApiExample -E -b -i example-database.sql`. The script refuses conflicting example objects. It does not create or grant a login.
3. Run DAB under a dedicated domain service identity. Create its SQL login and database user using your organization's provisioning process. Grant that database user `EXECUTE` and `VIEW DEFINITION` on `dbo.usp_ExampleApiRead` and `dbo.usp_ExampleApiWrite`; do not grant direct table access or use `db_owner`. Verify the DAB version can discover procedure result metadata with those grants. Both procedures and the table must retain compatible ownership for SQL Server ownership chaining.
4. Configure the service process environment with `SQL_API_CONNECTION_STRING=Server=tcp:sql.example.test,1433;Database=SqlApiExample;Integrated Security=true;Encrypt=true;TrustServerCertificate=false;` and `ASPNETCORE_URLS=http://127.0.0.1:5000`. Substitute the SQL server, database, and port. Install and trust the SQL Server certificate with a matching DNS name; do not bypass certificate validation. Start `dab start --config C:\path\to\dab-config.json` under that service identity using your approved Windows service host. Restrict modification of the executable, configuration, service configuration, and environment to administrators. A user-level environment variable is not automatically inherited by a service.
5. Copy `iis-web.config` to the dedicated IIS site's physical root as `web.config`. Replace `EXAMPLE\SqlApiUsers` with the actual domain and AD group, and verify IIS URL Authorization is enabled. Confirm the site has no inherited rewrite rules or additional applications that allow bypassing these restrictions. Configure IIS logging without sensitive query strings if inputs are sensitive.
6. Before enabling production access, verify from an authorized client that both calls below work. Check an unauthorized domain account and an anonymous caller are denied, all other paths and methods are rejected, and the backend port is unreachable remotely. Test local access restrictions, SQL least privilege, valid HTTPS and SQL certificates, logging, service startup and monitoring. Perform these checks against the actual Windows, AD, IIS and SQL deployment.

For example, after creating the SQL login and database user, a DBA can grant the required object permissions in the example database (replace the principal):

```sql
GRANT EXECUTE, VIEW DEFINITION ON OBJECT::dbo.usp_ExampleApiRead TO [EXAMPLE\SqlApiService];
GRANT EXECUTE, VIEW DEFINITION ON OBJECT::dbo.usp_ExampleApiWrite TO [EXAMPLE\SqlApiService];
```

## PowerShell client

Run as an authorized domain user on Windows 11. Replace the hostname; use a new positive ID for each write. SQL rejects duplicate IDs.

```powershell
$base = 'https://api.example.test'
$body = @{ Id = 123; ItemText = 'Hello from PowerShell' } | ConvertTo-Json
Invoke-RestMethod -Uri "$base/api/ExampleWrite" -Method Post `
    -UseDefaultCredentials -ContentType 'application/json' -Body $body

Invoke-RestMethod -Uri "$base/api/ExampleRead?Id=123" -Method Get `
    -UseDefaultCredentials
```

`Invoke-RestMethod` throws on HTTP errors; handle those errors in calling scripts. Avoid placing sensitive input in GET query strings because URLs may be logged. DAB returns only the first result set of a stored procedure, and requires discoverable result metadata. See [DAB stored procedures](https://learn.microsoft.com/en-us/azure/data-api-builder/concept/rest/stored-procedures), [IIS reverse proxy](https://learn.microsoft.com/en-us/iis/extensions/url-rewrite-module/reverse-proxy-with-url-rewrite-v2-and-application-request-routing), and [DAB authentication](https://learn.microsoft.com/en-us/azure/data-api-builder/concept/security/authenticate-unauthenticated).
