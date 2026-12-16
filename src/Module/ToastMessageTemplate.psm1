Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'ToastSql.psm1')
Import-Module (Join-Path $PSScriptRoot 'ToastMessageForm.psm1')

function Get-ToastMessageTemplate {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ConfigPath)

    $config = Import-ToastConfig -Path $ConfigPath -RequiredProperties @(
        'SqlServer','SqlDatabase','SqlPort','UseIntegratedSecurity','Encrypt',
        'TrustServerCertificate','ConnectTimeoutSeconds','CommandTimeoutSeconds'
    )
    $result = Invoke-ToastSql -ConnectionString (Get-ToastConnectionString $config) `
        -SqlCredential (Get-ToastSqlCredential $config) `
        -CommandText 'SELECT TemplateId, Name, Title, Subtitle, Body, AcknowledgeButtonText FROM dbo.ToastMessageTemplate ORDER BY TemplateId DESC;' `
        -CommandTimeoutSeconds $config.CommandTimeoutSeconds
    foreach ($row in $result.Rows) {
        [pscustomobject]@{
            TemplateId = $row.TemplateId
            Name = if ($row.Name -is [DBNull]) { '' } else { $row.Name }
            Title = $row.Title
            Subtitle = if ($row.Subtitle -is [DBNull]) { '' } else { $row.Subtitle }
            Body = $row.Body
            AcknowledgeButtonText = $row.AcknowledgeButtonText
        }
    }
}

function Save-ToastMessageTemplate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Body,
        [string]$Subtitle,
        [string]$AcknowledgeButtonText
    )

    $parameters = ConvertFrom-ToastTemplateForm -Name $Name -Title $Title -Subtitle $Subtitle `
        -Body $Body -AcknowledgeButtonText $AcknowledgeButtonText
    $config = Import-ToastConfig -Path $ConfigPath -RequiredProperties @(
        'SqlServer','SqlDatabase','SqlPort','UseIntegratedSecurity','Encrypt',
        'TrustServerCertificate','ConnectTimeoutSeconds','CommandTimeoutSeconds'
    )
    $query = @'
INSERT dbo.ToastMessageTemplate (Name, Title, Subtitle, Body, AcknowledgeButtonText)
OUTPUT inserted.TemplateId, inserted.Name, inserted.Title, inserted.Subtitle, inserted.Body, inserted.AcknowledgeButtonText
VALUES (@Name, @Title, @Subtitle, @Body, @AcknowledgeButtonText);
'@
    $result = Invoke-ToastSql -ConnectionString (Get-ToastConnectionString $config) `
        -SqlCredential (Get-ToastSqlCredential $config) -CommandText $query -Parameters $parameters `
        -CommandTimeoutSeconds $config.CommandTimeoutSeconds
    if ($result.Rows.Count -ne 1) { throw 'SQL did not return a saved template.' }
    $row = $result.Rows[0]
    [pscustomobject]@{
        TemplateId = $row.TemplateId
        Name = $row.Name
        Title = $row.Title
        Subtitle = $row.Subtitle
        Body = $row.Body
        AcknowledgeButtonText = $row.AcknowledgeButtonText
    }
}

function Update-ToastMessageTemplate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][ValidateRange(1,2147483647)][int]$TemplateId,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Body,
        [string]$Subtitle,
        [string]$AcknowledgeButtonText
    )

    $parameters = ConvertFrom-ToastTemplateForm -Name $Name -Title $Title -Subtitle $Subtitle `
        -Body $Body -AcknowledgeButtonText $AcknowledgeButtonText
    $parameters.TemplateId = $TemplateId
    $config = Import-ToastConfig -Path $ConfigPath -RequiredProperties @(
        'SqlServer','SqlDatabase','SqlPort','UseIntegratedSecurity','Encrypt',
        'TrustServerCertificate','ConnectTimeoutSeconds','CommandTimeoutSeconds'
    )
    $query = @'
UPDATE dbo.ToastMessageTemplate
SET Name = @Name, Title = @Title, Subtitle = @Subtitle, Body = @Body, AcknowledgeButtonText = @AcknowledgeButtonText
OUTPUT inserted.TemplateId, inserted.Name, inserted.Title, inserted.Subtitle, inserted.Body, inserted.AcknowledgeButtonText
WHERE TemplateId = @TemplateId;
'@
    $result = Invoke-ToastSql -ConnectionString (Get-ToastConnectionString $config) `
        -SqlCredential (Get-ToastSqlCredential $config) -CommandText $query -Parameters $parameters `
        -CommandTimeoutSeconds $config.CommandTimeoutSeconds
    if ($result.Rows.Count -ne 1) { throw 'Template was not found or SQL did not return the updated template.' }
    $row = $result.Rows[0]
    [pscustomobject]@{
        TemplateId = $row.TemplateId
        Name = $row.Name
        Title = $row.Title
        Subtitle = $row.Subtitle
        Body = $row.Body
        AcknowledgeButtonText = $row.AcknowledgeButtonText
    }
}

function Remove-ToastMessageTemplate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][ValidateRange(1,2147483647)][int]$TemplateId
    )
    $config = Import-ToastConfig -Path $ConfigPath -RequiredProperties @(
        'SqlServer','SqlDatabase','SqlPort','UseIntegratedSecurity','Encrypt',
        'TrustServerCertificate','ConnectTimeoutSeconds','CommandTimeoutSeconds'
    )
    $result = Invoke-ToastSql -ConnectionString (Get-ToastConnectionString $config) `
        -SqlCredential (Get-ToastSqlCredential $config) `
        -CommandText 'DELETE FROM dbo.ToastMessageTemplate OUTPUT deleted.TemplateId WHERE TemplateId = @TemplateId;' `
        -Parameters @{ TemplateId = $TemplateId } -CommandTimeoutSeconds $config.CommandTimeoutSeconds
    if ($result.Rows.Count -ne 1) { throw 'Template was not found or SQL did not return the deleted template.' }
    [pscustomobject]@{ TemplateId = $result.Rows[0].TemplateId }
}

Export-ModuleMember -Function Get-ToastMessageTemplate, Save-ToastMessageTemplate, Update-ToastMessageTemplate, Remove-ToastMessageTemplate
