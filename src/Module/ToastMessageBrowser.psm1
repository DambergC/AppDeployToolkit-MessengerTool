Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'ToastSql.psm1')

function Get-ToastQueuedMessage {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ConfigPath)

    $config = Import-ToastConfig -Path $ConfigPath -RequiredProperties @(
        'SqlServer','SqlDatabase','SqlPort','UseIntegratedSecurity','Encrypt',
        'TrustServerCertificate','ConnectTimeoutSeconds','CommandTimeoutSeconds'
    )
    $query = @'
SELECT TOP (200) m.MessageId, g.GroupName, m.Title, m.Subtitle, m.Body,
       m.AcknowledgeButtonText, m.CreatedUtc, m.ExpiresUtc, m.RepeatIntervalSeconds,
       m.RepeatCount, m.IsCancelled
FROM dbo.ToastMessage AS m
INNER JOIN dbo.ToastGroup AS g ON g.GroupId = m.GroupId
ORDER BY m.MessageId DESC;
'@
    $result = Invoke-ToastSql -ConnectionString (Get-ToastConnectionString $config) `
        -SqlCredential (Get-ToastSqlCredential $config) -CommandText $query `
        -CommandTimeoutSeconds $config.CommandTimeoutSeconds
    foreach ($row in $result.Rows) {
        [pscustomobject]@{
            MessageId = $row.MessageId
            GroupName = $row.GroupName
            Title = $row.Title
            Subtitle = if ($row.Subtitle -is [DBNull]) { '' } else { $row.Subtitle }
            Body = $row.Body
            AcknowledgeButtonText = $row.AcknowledgeButtonText
            CreatedUtc = $row.CreatedUtc
            ExpiresUtc = $row.ExpiresUtc
            RepeatIntervalSeconds = if ($row.RepeatIntervalSeconds -is [DBNull]) { $null } else { $row.RepeatIntervalSeconds }
            RepeatCount = if ($row.RepeatCount -is [DBNull]) { $null } else { $row.RepeatCount }
            IsCancelled = $row.IsCancelled
        }
    }
}

Export-ModuleMember -Function Get-ToastQueuedMessage
