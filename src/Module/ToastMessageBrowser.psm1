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
       m.AcknowledgeButtonText, m.CreatedUtc, m.PublishUtc, m.ExpiresUtc, m.RepeatIntervalSeconds,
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
            PublishUtc = if ($row.PublishUtc -is [DBNull]) { $null } else { $row.PublishUtc }
            ExpiresUtc = $row.ExpiresUtc
            RepeatIntervalSeconds = if ($row.RepeatIntervalSeconds -is [DBNull]) { $null } else { $row.RepeatIntervalSeconds }
            RepeatCount = if ($row.RepeatCount -is [DBNull]) { $null } else { $row.RepeatCount }
            IsCancelled = $row.IsCancelled
        }
    }
}

function Get-ToastMessageGroup {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ConfigPath)

    $config = Import-ToastConfig -Path $ConfigPath -RequiredProperties @(
        'SqlServer','SqlDatabase','SqlPort','UseIntegratedSecurity','Encrypt',
        'TrustServerCertificate','ConnectTimeoutSeconds','CommandTimeoutSeconds'
    )
    $result = Invoke-ToastSql -ConnectionString (Get-ToastConnectionString $config) `
        -SqlCredential (Get-ToastSqlCredential $config) `
        -CommandText 'SELECT GroupName FROM dbo.ToastGroup WHERE IsActive = 1 ORDER BY GroupName;' `
        -CommandTimeoutSeconds $config.CommandTimeoutSeconds
    foreach ($row in $result.Rows) { [string]$row.GroupName }
}

function Get-ToastDeletionIdentity {
    [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
}

function Remove-ToastQueuedMessage {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][ValidateRange(1,[long]::MaxValue)][long]$MessageId
    )
    if (-not $PSCmdlet.ShouldProcess("Message $MessageId", 'Permanently delete queued message')) { return }
    $config = Import-ToastConfig -Path $ConfigPath -RequiredProperties @(
        'SqlServer','SqlDatabase','SqlPort','UseIntegratedSecurity','Encrypt',
        'TrustServerCertificate','ConnectTimeoutSeconds','CommandTimeoutSeconds'
    )
    $domainUser = Get-ToastDeletionIdentity
    if ([string]::IsNullOrWhiteSpace($domainUser) -or $domainUser.Length -gt 256) {
        throw 'The current Windows identity must have a non-empty name of at most 256 characters.'
    }
    $query = @'
BEGIN TRY
    EXEC sys.sp_set_session_context @key = N'DomainUser', @value = @DomainUser;
    EXEC dbo.usp_DeleteToastMessage @MessageId = @MessageId;
    EXEC sys.sp_set_session_context @key = N'DomainUser', @value = NULL;
END TRY
BEGIN CATCH
    EXEC sys.sp_set_session_context @key = N'DomainUser', @value = NULL;
    THROW;
END CATCH;
'@
    $result = Invoke-ToastSql -ConnectionString (Get-ToastConnectionString $config) `
        -SqlCredential (Get-ToastSqlCredential $config) -CommandText $query `
        -Parameters @{ MessageId = $MessageId; DomainUser = $domainUser } `
        -CommandTimeoutSeconds $config.CommandTimeoutSeconds
    if ($result.Rows.Count -ne 1) { throw 'SQL did not return a deletion result.' }
    if ([int]$result.Rows[0]['Deleted'] -ne 1) { throw "Message $MessageId no longer exists." }
    [pscustomobject]@{ MessageId = $MessageId }
}

Export-ModuleMember -Function Get-ToastQueuedMessage, Get-ToastMessageGroup, Remove-ToastQueuedMessage
