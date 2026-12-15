Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'ToastSql.psm1')

function Get-ToastStatistics {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ConfigPath)

    $config = Import-ToastConfig -Path $ConfigPath -RequiredProperties @(
        'SqlServer','SqlDatabase','SqlPort','UseIntegratedSecurity','Encrypt',
        'TrustServerCertificate','ConnectTimeoutSeconds','CommandTimeoutSeconds'
    )
    $connectionString = Get-ToastConnectionString $config
    $credential = Get-ToastSqlCredential $config
    $groupsQuery = @'
SELECT g.GroupName, g.IsActive AS IsGroupActive,
       COUNT(c.ClientId) AS ComputerCount,
       SUM(CASE WHEN c.IsActive = 1 THEN 1 ELSE 0 END) AS ActiveComputerCount,
       SUM(CASE WHEN c.IsActive = 0 THEN 1 ELSE 0 END) AS InactiveComputerCount
FROM dbo.ToastGroup AS g
LEFT JOIN dbo.ToastClientGroup AS cg ON cg.GroupId = g.GroupId
LEFT JOIN dbo.ToastClient AS c ON c.ClientId = cg.ClientId
GROUP BY g.GroupId, g.GroupName, g.IsActive
ORDER BY g.GroupName;
'@
    $groupRows = Invoke-ToastSql -ConnectionString $connectionString -SqlCredential $credential `
        -CommandText $groupsQuery -CommandTimeoutSeconds $config.CommandTimeoutSeconds
    $groups = @(
        foreach ($row in $groupRows.Rows) {
            [pscustomobject]@{
                GroupName = $row.GroupName
                IsActive = [bool]$row.IsGroupActive
                ComputerCount = [int]$row.ComputerCount
                ActiveComputerCount = [int]$row.ActiveComputerCount
                InactiveComputerCount = [int]$row.InactiveComputerCount
            }
        }
    )

    $messagesQuery = @'
SELECT TOP (200) m.MessageId, g.GroupName, m.Title, m.Subtitle, m.Body,
       m.AcknowledgeButtonText, m.ExpiresUtc, m.IsCancelled, g.IsActive AS IsGroupActive,
       CASE WHEN g.IsActive = 1 AND m.IsCancelled = 0 AND m.ExpiresUtc > SYSUTCDATETIME()
                      AND (m.PublishUtc IS NULL OR m.PublishUtc <= SYSUTCDATETIME())
            THEN ISNULL(recipients.ActiveComputerCount, 0)
            ELSE 0
       END AS EligibleComputerCount
FROM dbo.ToastMessage AS m
INNER JOIN dbo.ToastGroup AS g ON g.GroupId = m.GroupId
LEFT JOIN (
    SELECT cg.GroupId, COUNT(*) AS ActiveComputerCount
    FROM dbo.ToastClientGroup AS cg
    INNER JOIN dbo.ToastClient AS c ON c.ClientId = cg.ClientId
    WHERE c.IsActive = 1
    GROUP BY cg.GroupId
) AS recipients ON recipients.GroupId = g.GroupId
ORDER BY m.MessageId DESC;
'@
    $messageRows = Invoke-ToastSql -ConnectionString $connectionString -SqlCredential $credential `
        -CommandText $messagesQuery -CommandTimeoutSeconds $config.CommandTimeoutSeconds
    $messages = @(
        foreach ($row in $messageRows.Rows) {
            $textBytesPerComputer = 0L
            foreach ($field in @('Title','Subtitle','Body','AcknowledgeButtonText')) {
                if ($row[$field] -isnot [DBNull]) {
                    $textBytesPerComputer += [System.Text.Encoding]::Unicode.GetByteCount([string]$row[$field])
                }
            }
            $eligibleComputerCount = [int]$row.EligibleComputerCount
            [pscustomobject]@{
                MessageId = [long]$row.MessageId
                GroupName = $row.GroupName
                Title = $row.Title
                ExpiresUtc = $row.ExpiresUtc
                IsCancelled = [bool]$row.IsCancelled
                EligibleComputerCount = $eligibleComputerCount
                TextBytesPerComputer = $textBytesPerComputer
                EstimatedBytesPerPoll = $textBytesPerComputer * [long]$eligibleComputerCount
            }
        }
    )

    [pscustomobject]@{
        Groups = $groups
        Messages = $messages
    }
}

Export-ModuleMember -Function Get-ToastStatistics
