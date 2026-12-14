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
        [Parameter(Mandatory)][string]$SearchBase
    )

    $GroupName = $GroupName.Trim()
    if ([string]::IsNullOrWhiteSpace($GroupName)) { throw 'Enter a SQL notification group name.' }
    if ([string]::IsNullOrWhiteSpace($SearchBase)) { throw 'Select an AD group.' }
    Import-Module ActiveDirectory -ErrorAction Stop
    $group = Get-ADGroup -Identity $SearchBase -ErrorAction Stop
    $members = @(Get-ADGroupMember -Identity $group.DistinguishedName -Recursive -ErrorAction Stop |
        Where-Object { $_.ObjectClass -eq 'computer' } | Sort-Object Name -Unique)
    if ($members.Count -eq 0) { throw 'The AD group contains no computers; nothing was imported.' }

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

Export-ModuleMember -Function Find-ToastADGroup, Import-ToastADComputers
