Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'ToastSql.psm1')

function Find-ToastADGroup {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Name = '',
        [AllowEmptyString()][string]$SearchBase = ''
    )

    Import-Module ActiveDirectory -ErrorAction Stop
    $name = $Name.Trim()
    $escapedName = $name.Replace('\', '\5c').Replace('*', '\2a').Replace('(', '\28').Replace(')', '\29').Replace([string][char]0, '\00')
    $ldapFilter = if ($escapedName.Length -eq 0) { '(name=*)' } else { "(name=*$escapedName*)" }
    $parameters = @{ LDAPFilter = $ldapFilter; ResultSetSize = 200; ErrorAction = 'Stop' }
    if (-not [string]::IsNullOrWhiteSpace($SearchBase)) {
        $parameters.SearchBase = $SearchBase.Trim()
    }
    Get-ADGroup @parameters |
        Sort-Object Name |
        Select-Object Name, DistinguishedName
}

function Import-ToastADComputers {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][ValidateLength(1,128)][string]$GroupName,
        [ValidateSet('Group','Search')][string]$Mode = 'Group',
        [AllowEmptyString()][string]$SearchBase = '',
        [ValidateNotNullOrEmpty()][string]$Filter = '*'
    )

    $GroupName = $GroupName.Trim()
    if ([string]::IsNullOrWhiteSpace($GroupName)) { throw 'Enter a SQL notification group name.' }
    if ([string]::IsNullOrWhiteSpace($Filter)) { throw 'Enter an AD computer filter.' }
    $SearchBase = $SearchBase.Trim()
    Import-Module ActiveDirectory -ErrorAction Stop
    if ($Mode -eq 'Group') {
        if ([string]::IsNullOrWhiteSpace($SearchBase)) { throw 'Select an AD group.' }
        if ($Filter -ne '*') { throw 'A filter cannot be used with an AD group.' }
        $group = Get-ADGroup -Identity $SearchBase -ErrorAction Stop
        $members = @(Get-ADGroupMember -Identity $group.DistinguishedName -Recursive -ErrorAction Stop |
            Where-Object { $_.ObjectClass -eq 'computer' } | Sort-Object Name -Unique)
    }
    else {
        $parameters = @{ Filter = $Filter; ErrorAction = 'Stop' }
        if (-not [string]::IsNullOrWhiteSpace($SearchBase)) { $parameters.SearchBase = $SearchBase }
        $members = @(Get-ADComputer @parameters | Sort-Object Name -Unique)
    }
    if ($members.Count -eq 0) { throw 'The AD selection contains no computers; nothing was imported.' }

    $document = [System.Xml.XmlDocument]::new()
    $root = $document.CreateElement('computers')
    [void]$document.AppendChild($root)
    foreach ($member in $members) {
        $name = [string]$member.Name
        if ([string]::IsNullOrWhiteSpace($name) -or $name.Length -gt 256) {
            throw 'An AD computer has a missing or invalid name.'
        }
        $element = $document.CreateElement('computer')
        $element.SetAttribute('name', $name)
        [void]$root.AppendChild($element)
    }

    $config = Import-ToastConfig -Path $ConfigPath -RequiredProperties @(
        'SqlServer','SqlDatabase','SqlPort','UseIntegratedSecurity','Encrypt',
        'TrustServerCertificate','ConnectTimeoutSeconds','CommandTimeoutSeconds'
    )
    $result = Invoke-ToastSql -ConnectionString (Get-ToastConnectionString $config) `
        -SqlCredential (Get-ToastSqlCredential $config) `
        -CommandText 'EXEC dbo.usp_ImportToastComputers @GroupName, @Computers;' `
        -Parameters @{ GroupName = $GroupName; Computers = $document.OuterXml } `
        -CommandTimeoutSeconds $config.CommandTimeoutSeconds
    if ($result.Rows.Count -ne 1) { throw 'SQL did not return an import result.' }
    [pscustomobject]@{ GroupName = $GroupName; ComputerCount = [int]$result.Rows[0]['ComputerCount'] }
}

function Get-ToastGroupComputer {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][ValidateLength(1,128)][string]$GroupName
    )

    $group = $GroupName.Trim()
    if ([string]::IsNullOrWhiteSpace($group)) { throw 'Enter a SQL notification group name.' }
    $config = Import-ToastConfig -Path $ConfigPath -RequiredProperties @(
        'SqlServer','SqlDatabase','SqlPort','UseIntegratedSecurity','Encrypt',
        'TrustServerCertificate','ConnectTimeoutSeconds','CommandTimeoutSeconds'
    )
    $query = @'
SELECT c.ComputerName, c.IsActive
FROM dbo.ToastClient AS c
INNER JOIN dbo.ToastClientGroup AS cg ON cg.ClientId = c.ClientId
INNER JOIN dbo.ToastGroup AS g ON g.GroupId = cg.GroupId
WHERE g.GroupName = @GroupName
ORDER BY c.ComputerName;
'@
    $result = Invoke-ToastSql -ConnectionString (Get-ToastConnectionString $config) `
        -SqlCredential (Get-ToastSqlCredential $config) -CommandText $query `
        -Parameters @{ GroupName = $group } -CommandTimeoutSeconds $config.CommandTimeoutSeconds
    foreach ($row in $result.Rows) {
        [pscustomobject]@{ ComputerName = $row.ComputerName; IsActive = $row.IsActive }
    }
}

function Get-ToastSqlGroup {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ConfigPath)

    $config = Import-ToastConfig -Path $ConfigPath -RequiredProperties @(
        'SqlServer','SqlDatabase','SqlPort','UseIntegratedSecurity','Encrypt',
        'TrustServerCertificate','ConnectTimeoutSeconds','CommandTimeoutSeconds'
    )
    $result = Invoke-ToastSql -ConnectionString (Get-ToastConnectionString $config) `
        -SqlCredential (Get-ToastSqlCredential $config) `
        -CommandText 'SELECT GroupId, GroupName, IsActive FROM dbo.ToastGroup ORDER BY GroupName;' `
        -CommandTimeoutSeconds $config.CommandTimeoutSeconds
    foreach ($row in $result.Rows) {
        [pscustomobject]@{ GroupId = $row.GroupId; GroupName = $row.GroupName; IsActive = $row.IsActive }
    }
}

function Remove-ToastSqlGroup {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][ValidateRange(1,2147483647)][int]$GroupId
    )
    $config = Import-ToastConfig -Path $ConfigPath -RequiredProperties @(
        'SqlServer','SqlDatabase','SqlPort','UseIntegratedSecurity','Encrypt',
        'TrustServerCertificate','ConnectTimeoutSeconds','CommandTimeoutSeconds'
    )
    $result = Invoke-ToastSql -ConnectionString (Get-ToastConnectionString $config) `
        -SqlCredential (Get-ToastSqlCredential $config) `
        -CommandText 'EXEC dbo.usp_DeleteToastGroup @GroupId;' `
        -Parameters @{ GroupId = $GroupId } -CommandTimeoutSeconds $config.CommandTimeoutSeconds
    if ($result.Rows.Count -ne 1) { throw 'SQL did not return a deleted group.' }
    [pscustomobject]@{ GroupId = $result.Rows[0].GroupId }
}

Export-ModuleMember -Function Find-ToastADGroup, Import-ToastADComputers, Get-ToastGroupComputer, Get-ToastSqlGroup, Remove-ToastSqlGroup
