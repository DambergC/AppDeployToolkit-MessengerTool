Set-StrictMode -Version Latest

function ConvertTo-ToastGuiConfig {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$SqlServer,
        [AllowEmptyString()][string]$SqlDatabase,
        [AllowEmptyString()][string]$SqlPort,
        [AllowEmptyString()][string]$BackgroundColor,
        [AllowEmptyString()][string]$AccentColor,
        [AllowEmptyString()][string]$AdGroupsOu = '',
        [bool]$TrustServerCertificate = $false
    )

    foreach ($field in @(@{ Name = 'SQL server'; Value = $SqlServer }, @{ Name = 'SQL database'; Value = $SqlDatabase })) {
        if ([string]::IsNullOrWhiteSpace($field.Value)) { throw "$($field.Name) is required." }
    }
    $port = 0
    if (-not [int]::TryParse($SqlPort, [Globalization.NumberStyles]::None, [cultureinfo]::InvariantCulture, [ref]$port) -or $port -lt 1 -or $port -gt 65535) {
        throw 'SQL port must be an integer between 1 and 65535.'
    }
    foreach ($field in @(@{ Name = 'Background'; Value = $BackgroundColor }, @{ Name = 'Accent'; Value = $AccentColor })) {
        if ($field.Value -notmatch '^#[0-9a-fA-F]{6}$') {
            throw "$($field.Name) color must be a #RRGGBB value."
        }
    }
    return @{
        SqlServer = $SqlServer.Trim()
        SqlDatabase = $SqlDatabase.Trim()
        SqlPort = $port
        UseIntegratedSecurity = $true
        Encrypt = $true
        TrustServerCertificate = $TrustServerCertificate
        ConnectTimeoutSeconds = 15
        CommandTimeoutSeconds = 15
        BackgroundColor = $BackgroundColor.ToUpperInvariant()
        AccentColor = $AccentColor.ToUpperInvariant()
        AdGroupsOu = $AdGroupsOu.Trim()
    }
}

function Import-ToastGuiConfig {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $item = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($item.PSIsContainer -or $item.Extension -ne '.xml' -or $item.Length -gt 65536) {
        throw 'Select a GUI configuration XML file no larger than 64 KB.'
    }
    $settings = [System.Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $reader = [System.Xml.XmlReader]::Create($item.FullName, $settings)
    try {
        $document = [System.Xml.XmlDocument]::new()
        $document.XmlResolver = $null
        $document.Load($reader)
    }
    finally { $reader.Dispose() }
    $root = $document.DocumentElement
    if ($null -eq $root -or $root.Name -ne 'ToastMessageGui' -or $root.NamespaceURI -ne '' -or $root.GetAttribute('version') -ne '1' -or $root.Attributes.Count -ne 1) {
        throw 'Invalid GUI configuration XML root or version.'
    }
    $names = @('SqlServer','SqlDatabase','SqlPort','BackgroundColor','AccentColor','TrustServerCertificate','AdGroupsOu')
    $values = @{}
    foreach ($node in $root.ChildNodes) {
        if ($node.NodeType -in @([System.Xml.XmlNodeType]::Whitespace, [System.Xml.XmlNodeType]::Comment)) { continue }
        if ($node.NodeType -ne [System.Xml.XmlNodeType]::Element -or $node.Name -cnotin $names -or
                $node.NamespaceURI -ne '' -or $node.Attributes.Count -ne 0 -or $values.ContainsKey($node.Name) -or
                @($node.ChildNodes | Where-Object { $_.NodeType -ne [System.Xml.XmlNodeType]::Text }).Count -gt 0) {
            throw 'Invalid or duplicate GUI configuration XML element.'
        }
        $values[$node.Name] = $node.InnerText
    }
    foreach ($name in @('SqlServer','SqlDatabase','SqlPort','BackgroundColor','AccentColor')) {
        if (-not $values.ContainsKey($name)) { throw "GUI configuration XML is missing $name." }
    }
    $trustServerCertificate = $false
    if ($values.ContainsKey('TrustServerCertificate') -and
            -not [bool]::TryParse([string]$values['TrustServerCertificate'], [ref]$trustServerCertificate)) {
        throw 'GUI configuration XML TrustServerCertificate must be true or false.'
    }
    $values['TrustServerCertificate'] = $trustServerCertificate
    return ConvertTo-ToastGuiConfig @values
}

function Save-ToastGuiConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][hashtable]$Config
    )
    $validated = ConvertTo-ToastGuiConfig -SqlServer $Config.SqlServer -SqlDatabase $Config.SqlDatabase `
        -SqlPort ([string]$Config.SqlPort) -BackgroundColor $Config.BackgroundColor -AccentColor $Config.AccentColor `
        -TrustServerCertificate $Config.TrustServerCertificate -AdGroupsOu $Config.AdGroupsOu
    $destination = [IO.Path]::GetFullPath($Path)
    if ([IO.Path]::GetExtension($destination) -ne '.xml') { throw 'GUI configuration must use an .xml extension.' }
    $directory = [IO.Path]::GetDirectoryName($destination)
    if (-not [IO.Directory]::Exists($directory)) { throw "Directory '$directory' does not exist." }
    $temporary = Join-Path $directory ('.toast-gui-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        $writerSettings = [System.Xml.XmlWriterSettings]::new()
        $writerSettings.Indent = $true
        $writerSettings.Encoding = [System.Text.UTF8Encoding]::new($false)
        $writer = [System.Xml.XmlWriter]::Create($temporary, $writerSettings)
        try {
            $writer.WriteStartDocument()
            $writer.WriteStartElement('ToastMessageGui')
            $writer.WriteAttributeString('version', '1')
            foreach ($name in @('SqlServer','SqlDatabase','SqlPort','BackgroundColor','AccentColor','TrustServerCertificate','AdGroupsOu')) {
                $writer.WriteElementString($name, [string]$validated[$name])
            }
            $writer.WriteEndElement()
            $writer.WriteEndDocument()
        }
        finally { $writer.Dispose() }
        if ([IO.File]::Exists($destination)) {
            $backup = Join-Path $directory ('.toast-gui-backup-' + [guid]::NewGuid().ToString('N') + '.tmp')
            [IO.File]::Replace($temporary, $destination, $backup)
            [IO.File]::Delete($backup)
        }
        else {
            [IO.File]::Move($temporary, $destination)
        }
    }
    finally {
        if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
    }
}

Export-ModuleMember -Function ConvertTo-ToastGuiConfig, Import-ToastGuiConfig, Save-ToastGuiConfig
