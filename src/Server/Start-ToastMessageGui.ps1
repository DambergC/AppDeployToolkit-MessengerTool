<#
.SYNOPSIS
Opens a WPF composer for group-targeted client messages.
.DESCRIPTION
Requires interactive 64-bit Windows PowerShell 5.1 or PowerShell 7 on Windows,
running in STA mode. Uses the existing sender for SQL, validation and logging.
No SQL or AD connection is made until an operation is explicitly requested.
.PARAMETER ConfigPath
Initial administrator .psd1 or GUI .xml path. Can also be selected in the window.
.EXAMPLE
powershell.exe -NoProfile -STA -File .\Start-ToastMessageGui.ps1 -ConfigPath C:\Toast\admin.local.psd1
#>
[CmdletBinding()]
param(
    [string]$ConfigPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT -or -not [Environment]::Is64BitProcess) {
    throw 'The message composer requires 64-bit PowerShell on Windows.'
}
if ([Threading.Thread]::CurrentThread.ApartmentState -ne [Threading.ApartmentState]::STA) {
    throw 'Start the message composer with powershell.exe -STA -File or pwsh.exe -STA -File.'
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
Import-Module (Join-Path $PSScriptRoot '..\Module\ToastMessageForm.psm1') -Force
Import-Module (Join-Path $PSScriptRoot '..\Module\ToastGuiConfig.psm1') -Force
[xml]$layout = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Start-ToastMessageGui.xaml') -Raw
$reader = [System.Xml.XmlNodeReader]::new($layout)
try {
    $window = [Windows.Markup.XamlReader]::Load($reader)
}
finally {
    $reader.Dispose()
}
$controls = @{}
$namespaces = [System.Xml.XmlNamespaceManager]::new($layout.NameTable)
$namespaces.AddNamespace('x', 'http://schemas.microsoft.com/winfx/2006/xaml')
foreach ($node in $layout.SelectNodes('//*[@x:Name]', $namespaces)) {
    $name = $node.GetAttribute('Name', 'http://schemas.microsoft.com/winfx/2006/xaml')
    $controls[$name] = $window.FindName($name)
}
$defaultGuiConfig = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'ToastMessageGui.xml'
if (-not $PSBoundParameters.ContainsKey('ConfigPath')) {
    $ConfigPath = if (Test-Path -LiteralPath $defaultGuiConfig -PathType Leaf) {
        $defaultGuiConfig
    } else {
        Join-Path $PSScriptRoot '..\..\config\admin.local.psd1'
    }
}
$state = @{ Worker = $null; Pending = $null; Operation = $null; GroupsLoaded = $false; OpenGroups = $false; MessageGroupsLoaded = $false; OpenMessageGroups = $false; ImportSqlGroupsLoaded = $false; OpenImportSqlGroups = $false; TemplatesLoaded = $false; OpenTemplates = $false }
$adminModulePath = Join-Path $PSScriptRoot '..\Module\ToastAdmin.psm1'
$browserModulePath = Join-Path $PSScriptRoot '..\Module\ToastMessageBrowser.psm1'
$statisticsModulePath = Join-Path $PSScriptRoot '..\Module\ToastStatistics.psm1'
$adComputersModulePath = Join-Path $PSScriptRoot '..\Module\ToastAdComputers.psm1'
$templateModulePath = Join-Path $PSScriptRoot '..\Module\ToastMessageTemplate.psm1'
$timer = [Windows.Threading.DispatcherTimer]::new()
$timer.Interval = [timespan]::FromMilliseconds(150)
$controls.ExpiryHour.ItemsSource = @(0..23 | ForEach-Object { $_.ToString('00') })
$controls.ExpiryMinute.ItemsSource = @(0..59 | ForEach-Object { $_.ToString('00') })
$controls.PublishHour.ItemsSource = @(0..23 | ForEach-Object { $_.ToString('00') })
$controls.PublishMinute.ItemsSource = @(0..59 | ForEach-Object { $_.ToString('00') })
$initialPublish = [datetime]::UtcNow.AddHours(1)
$controls.PublishDate.SelectedDate = $initialPublish.Date
$controls.PublishHour.SelectedIndex = $initialPublish.Hour
$controls.PublishMinute.SelectedIndex = $initialPublish.Minute
$initialExpiry = [datetime]::UtcNow.AddHours(2)
$controls.ExpiryDate.SelectedDate = $initialExpiry.Date
$controls.ExpiryHour.SelectedIndex = $initialExpiry.Hour
$controls.ExpiryMinute.SelectedIndex = $initialExpiry.Minute

function Set-ToastGuiConfigControls {
    param([hashtable]$Settings)
    $controls.SqlServer.Text = $Settings.SqlServer
    $controls.SqlDatabase.Text = $Settings.SqlDatabase
    $controls.SqlPort.Text = [string]$Settings.SqlPort
    $controls.TrustServerCertificate.IsChecked = $Settings.TrustServerCertificate
    $controls.BackgroundColor.Text = $Settings.BackgroundColor
    $controls.AccentColor.Text = $Settings.AccentColor
    $controls.AdGroupsOu.Text = $Settings.AdGroupsOu
    $window.Background = [Windows.Media.BrushConverter]::new().ConvertFromString($Settings.BackgroundColor)
    $controls.Queue.Background = [Windows.Media.BrushConverter]::new().ConvertFromString($Settings.AccentColor)
    $color = $window.Background.Color
    $brightness = (299 * [int]$color.R + 587 * [int]$color.G + 114 * [int]$color.B) / 1000
    $textBrush = if ($brightness -ge 150) { [Windows.Media.Brushes]::Black } else { [Windows.Media.Brushes]::White }
    foreach ($name in @('HeaderTitle','HeaderDescription','FooterNotice','Status')) {
        $controls[$name].Foreground = $textBrush
    }
}

function Clear-ToastGuiData {
    $controls.Messages.ItemsSource = $null
    $controls.Templates.ItemsSource = $null
    $controls.MessageTemplate.ItemsSource = $null
    $controls.GroupName.ItemsSource = $null
    $state.MessageGroupsLoaded = $false
    $controls.GroupComputers.ItemsSource = $null
    $controls.ImportSqlGroups.ItemsSource = $null
    $state.ImportSqlGroupsLoaded = $false
    $controls.GroupComputersSummary.Text = 'Enter a SQL group name above to list its saved computer memberships.'
    $controls.StatisticsGroups.ItemsSource = $null
    $controls.StatisticsMessages.ItemsSource = $null
    $controls.StatisticsSummary.Text = 'Refresh to load groups and message estimates.'
    $controls.AdGroups.ItemsSource = $null
    $state.GroupsLoaded = $false
    $state.TemplatesLoaded = $false
}
$controls.ConfigPath.Add_TextChanged({ Clear-ToastGuiData })
$controls.ConfigPath.Text = $ConfigPath
if ([IO.Path]::GetExtension($ConfigPath) -eq '.xml') {
    try {
        Set-ToastGuiConfigControls -Settings (Import-ToastGuiConfig -Path $ConfigPath)
    }
    catch {
        $controls.Status.Text = "Could not load GUI configuration: $($_.Exception.Message)"
        $controls.ConfigurationTab.IsSelected = $true
    }
}

$controls.Browse.Add_Click({
    try {
        $dialog = [Microsoft.Win32.OpenFileDialog]::new()
        $dialog.Title = 'Select administrator configuration'
        $dialog.Filter = 'Configuration files (*.xml;*.psd1)|*.xml;*.psd1|GUI XML (*.xml)|*.xml|PowerShell data files (*.psd1)|*.psd1'
        if ($dialog.ShowDialog($window)) {
            if ([IO.Path]::GetExtension($dialog.FileName) -eq '.xml') {
                $settings = Import-ToastGuiConfig -Path $dialog.FileName
                Set-ToastGuiConfigControls -Settings $settings
            }
            else {
                $controls.AdGroupsOu.Text = ''
            }
            $controls.ConfigPath.Text = $dialog.FileName
            $controls.Status.Text = "Active configuration: $($dialog.FileName)"
        }
    }
    catch {
        $controls.Status.Text = "Cannot select configuration: $($_.Exception.Message)"
    }
})
$controls.SaveSettings.Add_Click({
    try {
        $settings = ConvertTo-ToastGuiConfig -SqlServer $controls.SqlServer.Text -SqlDatabase $controls.SqlDatabase.Text `
            -SqlPort $controls.SqlPort.Text -BackgroundColor $controls.BackgroundColor.Text -AccentColor $controls.AccentColor.Text `
            -TrustServerCertificate ([bool]$controls.TrustServerCertificate.IsChecked) -AdGroupsOu $controls.AdGroupsOu.Text
        $dialog = [Microsoft.Win32.SaveFileDialog]::new()
        $dialog.Title = 'Save GUI configuration'
        $dialog.Filter = 'GUI XML (*.xml)|*.xml'
        $dialog.DefaultExt = '.xml'
        $dialog.AddExtension = $true
        $dialog.OverwritePrompt = $true
        $dialog.FileName = if ([IO.Path]::GetExtension($controls.ConfigPath.Text) -eq '.xml') {
            $controls.ConfigPath.Text
        } else { $defaultGuiConfig }
        if ($dialog.ShowDialog($window)) {
            Save-ToastGuiConfig -Path $dialog.FileName -Config $settings
            Set-ToastGuiConfigControls -Settings $settings
            $controls.ConfigPath.Text = $dialog.FileName
            Clear-ToastGuiData
            $controls.Status.Text = "Saved and activated GUI configuration: $($dialog.FileName)"
        }
    }
    catch {
        $controls.Status.Text = "Could not save GUI configuration: $($_.Exception.Message)"
    }
})
$controls.Close.Add_Click({ $window.Close() })
$window.Add_Closing({
    param($closingWindow, $closingEvent)
    if ($null -ne $state.Worker) {
        $closingEvent.Cancel = $true
        $closingWindow.FindName('Status').Text = 'An operation is still running. Wait for its result before closing.'
    }
})

function Start-ToastGuiWorker {
    param([string]$Operation, [string]$ModulePath, [hashtable]$Parameters)
    $state.Operation = $Operation
    $controls.Tabs.IsEnabled = $false
    $controls.Close.IsEnabled = $false
    try {
        $state.Worker = [PowerShell]::Create()
        [void]$state.Worker.AddScript({
            param($Operation, $ModulePath, $Parameters)
            $ErrorActionPreference = 'Stop'
            Import-Module $ModulePath -Force
            switch ($Operation) {
                'Queue' { Send-ToastMessage @Parameters -Confirm:$false }
                'Read' { Get-ToastQueuedMessage @Parameters }
                'ReadMessageGroups' { Get-ToastMessageGroup @Parameters }
                'Delete' { Remove-ToastQueuedMessage @Parameters -Confirm:$false }
                'Statistics' { Get-ToastStatistics @Parameters }
                'FindGroups' { Find-ToastADGroup @Parameters }
                'ImportComputers' { Import-ToastADComputers @Parameters }
                'GroupComputers' { Get-ToastGroupComputer @Parameters }
                'ReadImportSqlGroups' { Get-ToastSqlGroup @Parameters }
                'DeleteSqlGroup' { Remove-ToastSqlGroup @Parameters }
                'ReadTemplates' { Get-ToastMessageTemplate @Parameters }
                'SaveTemplate' { Save-ToastMessageTemplate @Parameters }
                'UpdateTemplate' { Update-ToastMessageTemplate @Parameters }
                'DeleteTemplate' { Remove-ToastMessageTemplate @Parameters }
                default { throw "Unknown GUI operation: $Operation" }
            }
        }).AddArgument($Operation).AddArgument($ModulePath).AddArgument($Parameters)
        $state.Pending = $state.Worker.BeginInvoke()
        $timer.Start()
    }
    catch {
        if ($null -ne $state.Worker) { $state.Worker.Dispose() }
        $state.Worker = $null
        $state.Pending = $null
        $state.Operation = $null
        $controls.Tabs.IsEnabled = $true
        $controls.Close.IsEnabled = $true
        throw
    }
}

$controls.RefreshMessages.Add_Click({
    if ($null -ne $state.Worker) { return }
    $controls.Messages.ItemsSource = $null
    try {
        $controls.Status.Text = 'Reading existing messages from SQL. Please wait...'
        Start-ToastGuiWorker -Operation 'Read' -ModulePath $browserModulePath `
            -Parameters @{ ConfigPath = $controls.ConfigPath.Text }
    }
    catch {
        $controls.Status.Text = "Could not start message read: $($_.Exception.Message)"
    }
})

$controls.RefreshStatistics.Add_Click({
    if ($null -ne $state.Worker) { return }
    $controls.StatisticsGroups.ItemsSource = $null
    $controls.StatisticsMessages.ItemsSource = $null
    try {
        $controls.StatisticsSummary.Text = 'Reading group membership and message estimates from SQL. Please wait...'
        $controls.Status.Text = $controls.StatisticsSummary.Text
        Start-ToastGuiWorker -Operation 'Statistics' -ModulePath $statisticsModulePath `
            -Parameters @{ ConfigPath = $controls.ConfigPath.Text }
    }
    catch {
        $controls.StatisticsSummary.Text = "Could not start statistics read: $($_.Exception.Message)"
        $controls.Status.Text = $controls.StatisticsSummary.Text
    }
})

$controls.DeleteMessage.Add_Click({
    if ($null -ne $state.Worker) { return }
    $selected = $controls.Messages.SelectedItem
    if ($null -eq $selected) {
        $controls.Status.Text = 'Select a message to delete.'
        return
    }
    $confirmation = "Permanently delete message $($selected.MessageId) ('$($selected.Title)') for '$($selected.GroupName)'?`n`nConfiguration: $($controls.ConfigPath.Text)`n`nThis cannot be undone. An already displayed dialog may remain open."
    if ([Windows.MessageBox]::Show($window, $confirmation, 'Confirm deletion',
            [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Warning,
            [Windows.MessageBoxResult]::No) -ne [Windows.MessageBoxResult]::Yes) { return }
    try {
        $controls.Status.Text = 'Deleting message. Please wait...'
        Start-ToastGuiWorker -Operation 'Delete' -ModulePath $browserModulePath `
            -Parameters @{ ConfigPath = $controls.ConfigPath.Text; MessageId = [long]$selected.MessageId }
    }
    catch {
        $controls.Status.Text = "Could not start deletion: $($_.Exception.Message)"
    }
})

function Start-ToastGuiGroupSearch {
    param([bool]$OpenDropdown)
    if ($null -ne $state.Worker) { return }
    $controls.AdGroups.ItemsSource = $null
    $state.GroupsLoaded = $false
    $state.OpenGroups = $OpenDropdown
    try {
        $controls.Status.Text = 'Searching Active Directory. Please wait...'
        Start-ToastGuiWorker -Operation 'FindGroups' -ModulePath $adComputersModulePath `
            -Parameters @{ Name = $controls.AdGroupSearch.Text; SearchBase = $controls.AdGroupsOu.Text }
    }
    catch {
        $state.OpenGroups = $false
        $controls.Status.Text = "Could not start AD group search: $($_.Exception.Message)"
    }
}

$controls.AdGroupsOu.Add_TextChanged({
    $controls.AdGroups.ItemsSource = $null
    $state.GroupsLoaded = $false
})
$controls.AdGroupSearch.Add_TextChanged({
    $controls.AdGroups.ItemsSource = $null
    $state.GroupsLoaded = $false
})
$controls.AdGroups.Add_DropDownOpened({
    if (-not $state.GroupsLoaded) {
        $controls.AdGroups.IsDropDownOpen = $false
        Start-ToastGuiGroupSearch -OpenDropdown $true
    }
})
$controls.SearchAdGroups.Add_Click({
    Start-ToastGuiGroupSearch -OpenDropdown $false
})

$controls.ExpiryMode.Add_SelectionChanged({
    $mode = [string]$controls.ExpiryMode.SelectedItem.Tag
    $controls.ExpiryTimestampPanel.Visibility = if ($mode -eq 'Timestamp') { 'Visible' } else { 'Collapsed' }
    $controls.ExpiryDurationPanel.Visibility = if ($mode -eq 'Timestamp') { 'Collapsed' } else { 'Visible' }
    if ($mode -eq 'Minutes') {
        $controls.ExpiryDuration.ToolTip = 'Number of minutes after publishing.'
    }
    elseif ($mode -eq 'Hours') {
        $controls.ExpiryDuration.ToolTip = 'Number of hours after publishing.'
    }
})

$controls.PublishMode.Add_SelectionChanged({
    $controls.PublishTimestampPanel.Visibility = if ($controls.PublishMode.SelectedItem.Tag -eq 'Scheduled') { 'Visible' } else { 'Collapsed' }
})

function Start-ToastGuiMessageGroupRead {
    param([bool]$OpenDropdown = $false)
    if ($null -ne $state.Worker) { return }
    $controls.GroupName.ItemsSource = $null
    $state.MessageGroupsLoaded = $false
    $state.OpenMessageGroups = $OpenDropdown
    try {
        $controls.Status.Text = 'Reading active SQL groups. Please wait...'
        Start-ToastGuiWorker -Operation 'ReadMessageGroups' -ModulePath $browserModulePath `
            -Parameters @{ ConfigPath = $controls.ConfigPath.Text }
    }
    catch {
        $state.OpenMessageGroups = $false
        $controls.Status.Text = "Could not start SQL group lookup: $($_.Exception.Message)"
    }
}

$controls.GroupName.Add_DropDownOpened({
    if (-not $state.MessageGroupsLoaded) {
        $controls.GroupName.IsDropDownOpen = $false
        Start-ToastGuiMessageGroupRead -OpenDropdown $true
    }
})
$controls.RefreshMessageGroups.Add_Click({ Start-ToastGuiMessageGroupRead })

function Start-ToastGuiImportSqlGroupRead {
    param([bool]$OpenDropdown = $false)
    if ($null -ne $state.Worker) { return }
    $controls.ImportSqlGroups.ItemsSource = $null
    $state.ImportSqlGroupsLoaded = $false
    $state.OpenImportSqlGroups = $OpenDropdown
    try {
        $controls.Status.Text = 'Reading SQL groups. Please wait...'
        Start-ToastGuiWorker -Operation 'ReadImportSqlGroups' -ModulePath $adComputersModulePath `
            -Parameters @{ ConfigPath = $controls.ConfigPath.Text }
    }
    catch {
        $state.OpenImportSqlGroups = $false
        $controls.Status.Text = "Could not start SQL group lookup: $($_.Exception.Message)"
    }
}
$controls.ImportSqlGroups.Add_DropDownOpened({
    if (-not $state.ImportSqlGroupsLoaded) {
        $controls.ImportSqlGroups.IsDropDownOpen = $false
        Start-ToastGuiImportSqlGroupRead -OpenDropdown $true
    }
})
$controls.RefreshImportSqlGroups.Add_Click({ Start-ToastGuiImportSqlGroupRead })
$controls.ImportSqlGroups.Add_SelectionChanged({
    if ($null -ne $controls.ImportSqlGroups.SelectedItem) {
        $controls.ImportGroupName.Text = [string]$controls.ImportSqlGroups.SelectedItem.GroupName
    }
})
$controls.DeleteSqlGroup.Add_Click({
    if ($null -ne $state.Worker) { return }
    $selected = $controls.ImportSqlGroups.SelectedItem
    if ($null -eq $selected) {
        $controls.Status.Text = 'Select an existing SQL group to delete.'
        return
    }
    $confirmation = "Delete SQL group '$($selected.GroupName)'?`n`nConfiguration: $($controls.ConfigPath.Text)`n`nIts computer memberships will be removed, but computers and AD are unchanged. Groups referenced by messages or other records cannot be deleted."
    if ([Windows.MessageBox]::Show($window, $confirmation, 'Confirm SQL group deletion',
            [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Warning,
            [Windows.MessageBoxResult]::No) -ne [Windows.MessageBoxResult]::Yes) { return }
    try {
        $controls.Status.Text = 'Deleting SQL group. Please wait...'
        Start-ToastGuiWorker -Operation 'DeleteSqlGroup' -ModulePath $adComputersModulePath `
            -Parameters @{ ConfigPath = $controls.ConfigPath.Text; GroupId = [int]$selected.GroupId }
    }
    catch {
        $controls.Status.Text = "Could not start SQL group deletion: $($_.Exception.Message)"
    }
})

$controls.AdImportMode.Add_SelectionChanged({
    $isGroup = $controls.AdImportMode.SelectedItem.Tag -eq 'Group'
    $controls.AdGroupPanel.Visibility = if ($isGroup) { 'Visible' } else { 'Collapsed' }
    $controls.AdComputerSearchPanel.Visibility = if ($isGroup) { 'Collapsed' } else { 'Visible' }
})

$controls.ImportComputers.Add_Click({
    if ($null -ne $state.Worker) { return }
    $groupName = $controls.ImportGroupName.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($groupName) -or $groupName.Length -gt 128) {
        $controls.Status.Text = 'Enter a SQL notification group name of 1-128 characters.'
        return
    }
    $mode = [string]$controls.AdImportMode.SelectedItem.Tag
    $parameters = @{ ConfigPath = $controls.ConfigPath.Text; GroupName = $groupName; Mode = $mode }
    if ($mode -eq 'Group') {
        $selected = $controls.AdGroups.SelectedItem
        if ($null -eq $selected) {
            $controls.Status.Text = 'Select an AD group.'
            return
        }
        $parameters.SearchBase = [string]$selected.DistinguishedName
        $selection = "recursively from AD group '$($parameters.SearchBase)'"
    }
    else {
        $parameters.SearchBase = $controls.AdComputerSearchBase.Text.Trim()
        $parameters.Filter = $controls.AdComputerFilter.Text
        if ([string]::IsNullOrWhiteSpace($parameters.Filter)) {
            $controls.Status.Text = 'Enter an AD computer filter; use * to select all computers.'
            return
        }
        $scope = if ([string]::IsNullOrWhiteSpace($parameters.SearchBase)) { 'the default domain' } else { "'$($parameters.SearchBase)'" }
        $selection = "from $scope using filter '$($parameters.Filter)'"
    }
    $confirmation = "Import computers $selection into SQL group '$groupName'?`n`nConfiguration: $($controls.ConfigPath.Text)`n`nThis adds memberships and does not remove existing members."
    if ([Windows.MessageBox]::Show($window, $confirmation, 'Confirm computer import',
            [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Question,
            [Windows.MessageBoxResult]::No) -ne [Windows.MessageBoxResult]::Yes) { return }
    try {
        $controls.Status.Text = 'Importing AD computers. Please wait...'
        Start-ToastGuiWorker -Operation 'ImportComputers' -ModulePath $adComputersModulePath `
            -Parameters $parameters
    }
    catch {
        $controls.Status.Text = "Could not start computer import: $($_.Exception.Message)"
    }
})

$controls.ImportGroupName.Add_TextChanged({
    if ($null -ne $controls.ImportSqlGroups.SelectedItem -and
            $controls.ImportGroupName.Text -ne [string]$controls.ImportSqlGroups.SelectedItem.GroupName) {
        $controls.ImportSqlGroups.SelectedItem = $null
    }
    $controls.GroupComputers.ItemsSource = $null
    $controls.GroupComputersSummary.Text = 'Enter a SQL group name above to list its saved computer memberships.'
})
$controls.ShowGroupComputers.Add_Click({
    if ($null -ne $state.Worker) { return }
    $controls.GroupComputers.ItemsSource = $null
    $controls.GroupComputersSummary.Text = 'No results loaded.'
    try {
        $groupName = $controls.ImportGroupName.Text.Trim()
        if ([string]::IsNullOrWhiteSpace($groupName) -or $groupName.Length -gt 128) {
            throw 'Enter a SQL notification group name of 1-128 characters.'
        }
        $controls.Status.Text = "Reading computers in SQL group '$groupName'. Please wait..."
        Start-ToastGuiWorker -Operation 'GroupComputers' -ModulePath $adComputersModulePath `
            -Parameters @{ ConfigPath = $controls.ConfigPath.Text; GroupName = $groupName }
    }
    catch {
        $controls.Status.Text = "Could not start group computer lookup: $($_.Exception.Message)"
    }
})

function Set-ToastGuiTemplateItems {
    param([object[]]$Items)
    $controls.Templates.ItemsSource = @($Items)
    $controls.MessageTemplate.ItemsSource = @($Items)
}

function Set-ToastGuiTemplate {
    param([Parameter(Mandatory)]$Template)
    # Older database templates can exceed the current GUI limits; never truncate them.
    $parameters = ConvertFrom-ToastTemplateForm -Name 'Selected template' -Title $Template.Title `
        -Subtitle $Template.Subtitle -Body $Template.Body -AcknowledgeButtonText $Template.AcknowledgeButtonText
    $controls.MessageTitle.Text = $parameters.Title
    $controls.Subtitle.Text = $parameters.Subtitle
    $controls.Body.Text = $parameters.Body
    $controls.AcknowledgeButtonText.Text = $parameters.AcknowledgeButtonText
    $controls.Status.Text = "Loaded template $($Template.TemplateId). Review the SQL group and expiry before queueing."
}

function Start-ToastGuiTemplateRead {
    param([bool]$OpenDropdown = $false)
    if ($null -ne $state.Worker) { return }
    Set-ToastGuiTemplateItems -Items @()
    $state.OpenTemplates = $OpenDropdown
    try {
        $controls.Status.Text = 'Reading message templates from SQL. Please wait...'
        Start-ToastGuiWorker -Operation 'ReadTemplates' -ModulePath $templateModulePath `
            -Parameters @{ ConfigPath = $controls.ConfigPath.Text }
    }
    catch {
        $state.OpenTemplates = $false
        $controls.Status.Text = "Could not start template read: $($_.Exception.Message)"
    }
}

$controls.MessageTemplate.Add_DropDownOpened({
    if (-not $state.TemplatesLoaded) {
        $controls.MessageTemplate.IsDropDownOpen = $false
        Start-ToastGuiTemplateRead -OpenDropdown $true
    }
})
$controls.MessageTemplate.Add_SelectionChanged({
    $selected = $controls.MessageTemplate.SelectedItem
    if ($null -eq $selected) { return }
    try {
        Set-ToastGuiTemplate -Template $selected
    }
    catch {
        $controls.Status.Text = "Cannot use this template in the composer: $($_.Exception.Message)"
    }
})

$controls.RefreshTemplates.Add_Click({
    if ($null -ne $state.Worker) { return }
    Start-ToastGuiTemplateRead
})
$controls.Templates.Add_SelectionChanged({
    $selected = $controls.Templates.SelectedItem
    if ($null -eq $selected) { return }
    $controls.TemplateName.Text = [string]$selected.Name
    $controls.TemplateTitle.Text = [string]$selected.Title
    $controls.TemplateSubtitle.Text = [string]$selected.Subtitle
    $controls.TemplateBody.Text = [string]$selected.Body
    $controls.TemplateButtonText.Text = [string]$selected.AcknowledgeButtonText
})
$controls.SaveTemplate.Add_Click({
    if ($null -ne $state.Worker) { return }
    try {
        $parameters = ConvertFrom-ToastTemplateForm -Name $controls.TemplateName.Text `
            -Title $controls.TemplateTitle.Text -Subtitle $controls.TemplateSubtitle.Text `
            -Body $controls.TemplateBody.Text -AcknowledgeButtonText $controls.TemplateButtonText.Text
        $parameters.ConfigPath = $controls.ConfigPath.Text
        $controls.Status.Text = 'Saving new message template to SQL. Please wait...'
        Start-ToastGuiWorker -Operation 'SaveTemplate' -ModulePath $templateModulePath -Parameters $parameters
    }
    catch {
        $controls.Status.Text = "Could not save template: $($_.Exception.Message)"
    }
})
$controls.UpdateTemplate.Add_Click({
    if ($null -ne $state.Worker) { return }
    $selected = $controls.Templates.SelectedItem
    if ($null -eq $selected) {
        $controls.Status.Text = 'Select a template to update.'
        return
    }
    try {
        $parameters = ConvertFrom-ToastTemplateForm -Name $controls.TemplateName.Text `
            -Title $controls.TemplateTitle.Text -Subtitle $controls.TemplateSubtitle.Text `
            -Body $controls.TemplateBody.Text -AcknowledgeButtonText $controls.TemplateButtonText.Text
        $parameters.ConfigPath = $controls.ConfigPath.Text
        $parameters.TemplateId = [int]$selected.TemplateId
        $controls.Status.Text = 'Updating message template. Please wait...'
        Start-ToastGuiWorker -Operation 'UpdateTemplate' -ModulePath $templateModulePath -Parameters $parameters
    }
    catch {
        $controls.Status.Text = "Could not update template: $($_.Exception.Message)"
    }
})
$controls.DeleteTemplate.Add_Click({
    if ($null -ne $state.Worker) { return }
    $selected = $controls.Templates.SelectedItem
    if ($null -eq $selected) {
        $controls.Status.Text = 'Select a template to delete.'
        return
    }
    $confirmation = "Delete template $($selected.TemplateId) ('$($selected.Name)')?`n`nConfiguration: $($controls.ConfigPath.Text)`n`nThis cannot be undone. Queued messages are unchanged."
    if ([Windows.MessageBox]::Show($window, $confirmation, 'Confirm template deletion',
            [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Warning,
            [Windows.MessageBoxResult]::No) -ne [Windows.MessageBoxResult]::Yes) { return }
    try {
        $controls.Status.Text = 'Deleting message template. Please wait...'
        Start-ToastGuiWorker -Operation 'DeleteTemplate' -ModulePath $templateModulePath `
            -Parameters @{ ConfigPath = $controls.ConfigPath.Text; TemplateId = [int]$selected.TemplateId }
    }
    catch {
        $controls.Status.Text = "Could not start template deletion: $($_.Exception.Message)"
    }
})
$controls.UseTemplate.Add_Click({
    $selected = $controls.Templates.SelectedItem
    if ($null -eq $selected) {
        $controls.Status.Text = 'Select a template to use.'
        return
    }
    try {
        $controls.MessageTemplate.SelectedItem = $selected
        Set-ToastGuiTemplate -Template $selected
        $controls.Tabs.SelectedIndex = 0
    }
    catch {
        $controls.Status.Text = "Cannot use this template in the composer: $($_.Exception.Message)"
    }
})

$controls.Queue.Add_Click({
    if ($null -ne $state.Worker) { return }
    try {
        $formParameters = @{
            ConfigPath = $controls.ConfigPath.Text
            GroupName = [string]$controls.GroupName.SelectedItem
            Title = $controls.MessageTitle.Text
            Subtitle = $controls.Subtitle.Text
            Body = $controls.Body.Text
            AcknowledgeButtonText = $controls.AcknowledgeButtonText.Text
            CheckSqlPort = [bool]$controls.CheckSqlPort.IsChecked
        }
        if ($controls.PublishMode.SelectedItem.Tag -eq 'Scheduled') {
            $formParameters.PublishUtc = ConvertFrom-ToastPublishSelection -Date $controls.PublishDate.SelectedDate `
                -Hour $controls.PublishHour.SelectedItem -Minute $controls.PublishMinute.SelectedItem
        }
        $expiryMode = [string]$controls.ExpiryMode.SelectedItem.Tag
        if ($expiryMode -eq 'Timestamp') {
            $formParameters.ExpiryMode = 'Timestamp'
            $formParameters.ExpiresUtc = (ConvertFrom-ToastExpirySelection -Date $controls.ExpiryDate.SelectedDate `
                -Hour $controls.ExpiryHour.SelectedItem -Minute $controls.ExpiryMinute.SelectedItem).ToString('o')
        }
        else {
            $formParameters.ExpiryMode = 'Duration'
            $formParameters.ActiveDuration = $controls.ExpiryDuration.Text
            $formParameters.DurationUnit = $expiryMode
        }
        $sendParameters = ConvertFrom-ToastMessageForm @formParameters
    }
    catch {
        $controls.Status.Text = "Please correct the form: $($_.Exception.Message)"
        return
    }

    $expirySummary = if ($sendParameters.ContainsKey('ExpiresUtc')) {
        "Expires UTC: $($sendParameters.ExpiresUtc.ToString('u'))"
    } else {
        "Expires $($sendParameters.ActiveDuration) $($sendParameters.DurationUnit.ToLowerInvariant()) after publishing"
    }
    $publishSummary = if ($sendParameters.ContainsKey('PublishUtc')) {
        "Publish UTC: $($sendParameters.PublishUtc.ToString('u'))"
    } else { 'Publish immediately' }
    $confirmation = "Queue '$($sendParameters.Title)' for SQL group '$($sendParameters.GroupName)'?`n`n$publishSummary`n$expirySummary`n`nConfiguration: $($sendParameters.ConfigPath)`n`nThis does not confirm delivery or acknowledgement."
    if ([Windows.MessageBox]::Show($window, $confirmation, 'Confirm queue operation',
            [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Question,
            [Windows.MessageBoxResult]::No) -ne [Windows.MessageBoxResult]::Yes) {
        return
    }

    try {
        $controls.Status.Text = 'Queueing message. Please wait...'
        Start-ToastGuiWorker -Operation 'Queue' -ModulePath $adminModulePath -Parameters $sendParameters
    }
    catch {
        $controls.Status.Text = "Could not start queue operation: $($_.Exception.Message)"
    }
})

$timer.Add_Tick({
    if ($null -eq $state.Pending -or -not $state.Pending.IsCompleted) { return }
    $timer.Stop()
    try {
        $results = @($state.Worker.EndInvoke($state.Pending))
        if ($state.Worker.HadErrors) {
            throw ($state.Worker.Streams.Error | Out-String)
        }
        if ($state.Operation -eq 'Queue') {
            if ($results.Count -ne 1 -or $null -eq $results[0].PSObject.Properties['MessageId']) {
                throw 'The sender did not return a single queued message ID.'
            }
            $controls.Status.Text = "Queued message $($results[0].MessageId) for group '$($results[0].GroupName)'. Delivery and acknowledgement are not confirmed."
        }
        elseif ($state.Operation -eq 'Read') {
            $controls.Messages.ItemsSource = $results
            $controls.Status.Text = "Loaded $($results.Count) existing message(s), newest first (maximum 200). Times are UTC."
        }
        elseif ($state.Operation -eq 'ReadMessageGroups') {
            $controls.GroupName.ItemsSource = $results
            $state.MessageGroupsLoaded = $true
            $controls.Status.Text = "Loaded $($results.Count) active SQL group(s)."
        }
        elseif ($state.Operation -eq 'Delete') {
            if ($results.Count -ne 1 -or $null -eq $results[0].PSObject.Properties['MessageId']) {
                throw 'SQL did not return a deleted message ID.'
            }
            $deletedId = $results[0].MessageId
            $controls.Messages.ItemsSource = @($controls.Messages.ItemsSource | Where-Object { $_.MessageId -ne $deletedId })
            $controls.Status.Text = "Deleted message $deletedId. An already displayed dialog may remain open."
        }
        elseif ($state.Operation -eq 'FindGroups') {
            $controls.AdGroups.ItemsSource = $results
            $state.GroupsLoaded = $true
            $controls.Status.Text = "Found $($results.Count) AD group(s) (maximum 200). Select one to import."
        }
        elseif ($state.Operation -eq 'ImportComputers') {
            if ($results.Count -ne 1 -or $null -eq $results[0].PSObject.Properties['ComputerCount']) {
                throw 'SQL did not return a computer import result.'
            }
            $controls.Status.Text = "Imported $($results[0].ComputerCount) computer(s) into '$($results[0].GroupName)'."
            $controls.GroupComputers.ItemsSource = $null
            $controls.GroupName.ItemsSource = $null
            $state.MessageGroupsLoaded = $false
            $controls.ImportSqlGroups.ItemsSource = $null
            $state.ImportSqlGroupsLoaded = $false
            $controls.GroupComputersSummary.Text = 'Memberships changed. Select Show computers in SQL group to refresh.'
        }
        elseif ($state.Operation -eq 'GroupComputers') {
            $controls.GroupComputers.ItemsSource = $results
            $controls.GroupComputersSummary.Text = "$($results.Count) computer(s) in SQL group '$($controls.ImportGroupName.Text.Trim())', including inactive computers."
            $controls.Status.Text = $controls.GroupComputersSummary.Text
        }
        elseif ($state.Operation -eq 'ReadImportSqlGroups') {
            $controls.ImportSqlGroups.ItemsSource = $results
            $state.ImportSqlGroupsLoaded = $true
            $controls.Status.Text = "Loaded $($results.Count) SQL group(s), including inactive groups."
        }
        elseif ($state.Operation -eq 'DeleteSqlGroup') {
            if ($results.Count -ne 1 -or $null -eq $results[0].PSObject.Properties['GroupId']) {
                throw 'SQL did not return a deleted group ID.'
            }
            $controls.ImportSqlGroups.ItemsSource = @($controls.ImportSqlGroups.ItemsSource | Where-Object { $_.GroupId -ne $results[0].GroupId })
            $controls.ImportGroupName.Text = ''
            $controls.GroupName.ItemsSource = $null
            $state.MessageGroupsLoaded = $false
            $controls.StatisticsGroups.ItemsSource = $null
            $controls.StatisticsMessages.ItemsSource = $null
            $controls.StatisticsSummary.Text = 'Groups changed. Refresh statistics.'
            $controls.Status.Text = "Deleted SQL group $($results[0].GroupId); computers were retained."
        }
        elseif ($state.Operation -eq 'Statistics') {
            if ($results.Count -ne 1 -or $null -eq $results[0].PSObject.Properties['Groups'] -or
                    $null -eq $results[0].PSObject.Properties['Messages']) {
                throw 'The statistics query did not return a complete result.'
            }
            $statistics = $results[0]
            $controls.StatisticsGroups.ItemsSource = @($statistics.Groups)
            $controls.StatisticsMessages.ItemsSource = @($statistics.Messages)
            $controls.StatisticsSummary.Text = "Loaded $(@($statistics.Groups).Count) group(s) and $(@($statistics.Messages).Count) message(s). Traffic values estimate message text bytes per poll."
            $controls.Status.Text = $controls.StatisticsSummary.Text
        }
        elseif ($state.Operation -eq 'ReadTemplates') {
            Set-ToastGuiTemplateItems -Items $results
            $state.TemplatesLoaded = $true
            $controls.Status.Text = "Loaded $($results.Count) message template(s) from SQL."
        }
        elseif ($state.Operation -eq 'SaveTemplate') {
            if ($results.Count -ne 1 -or $null -eq $results[0].PSObject.Properties['TemplateId']) {
                throw 'SQL did not return a single saved template ID.'
            }
            elseif ($state.Operation -eq 'UpdateTemplate') {
                if ($results.Count -ne 1 -or $null -eq $results[0].PSObject.Properties['TemplateId']) {
                    throw 'SQL did not return an updated template ID.'
                }
                $updated = $results[0]
                $templateItems = @($controls.Templates.ItemsSource | ForEach-Object {
                    if ($_.TemplateId -eq $updated.TemplateId) { $updated } else { $_ }
                })
                Set-ToastGuiTemplateItems -Items $templateItems
                $controls.Templates.SelectedItem = $updated
                $controls.Status.Text = "Updated template $($updated.TemplateId). No message was queued."
            }
            elseif ($state.Operation -eq 'DeleteTemplate') {
                if ($results.Count -ne 1 -or $null -eq $results[0].PSObject.Properties['TemplateId']) {
                    throw 'SQL did not return a deleted template ID.'
                }
                $deletedId = $results[0].TemplateId
                Set-ToastGuiTemplateItems -Items @($controls.Templates.ItemsSource | Where-Object { $_.TemplateId -ne $deletedId })
                $controls.Status.Text = "Deleted template $deletedId. Queued messages are unchanged."
            }
            $templateItems = @($results[0]) + @($controls.Templates.ItemsSource | Where-Object { $null -ne $_ })
            Set-ToastGuiTemplateItems -Items $templateItems
            $controls.Templates.SelectedIndex = 0
            $controls.Status.Text = "Saved new template $($results[0].TemplateId) to SQL. No message was queued."
        }
        if ($state.Worker.Streams.Warning.Count -gt 0) {
            $controls.Status.Text += "`nWarnings: $($state.Worker.Streams.Warning -join '; ')"
        }
    }
    catch {
        if ($state.Operation -eq 'Queue') {
            $controls.Status.Text = "Queueing failed or its outcome is unknown: $($_.Exception.Message)`nCheck the server log and SQL queue before retrying to avoid duplicate messages."
        }
        elseif ($state.Operation -eq 'Read') {
            $controls.Status.Text = "Could not read existing messages: $($_.Exception.Message)"
        }
        elseif ($state.Operation -eq 'ReadMessageGroups') {
            $state.OpenMessageGroups = $false
            $state.MessageGroupsLoaded = $false
            $controls.Status.Text = "Could not read SQL groups: $($_.Exception.Message)"
        }
        elseif ($state.Operation -eq 'Delete') {
            $controls.Messages.ItemsSource = $null
            $controls.Status.Text = "Deletion failed or its outcome is unknown: $($_.Exception.Message)`nRefresh the list before retrying."
        }
        elseif ($state.Operation -eq 'FindGroups') {
            $state.OpenGroups = $false
            $controls.Status.Text = "Could not browse AD groups: $($_.Exception.Message)"
        }
        elseif ($state.Operation -eq 'GroupComputers') {
            $controls.GroupComputers.ItemsSource = $null
            $controls.GroupComputersSummary.Text = 'Lookup failed. No results loaded.'
            $controls.Status.Text = "Could not read group computers: $($_.Exception.Message)"
        }
        elseif ($state.Operation -eq 'ReadImportSqlGroups' -or $state.Operation -eq 'DeleteSqlGroup') {
            $controls.ImportSqlGroups.ItemsSource = $null
            $state.ImportSqlGroupsLoaded = $false
            $state.OpenImportSqlGroups = $false
            $controls.GroupComputers.ItemsSource = $null
            $controls.GroupComputersSummary.Text = 'Refresh the SQL group list before retrying.'
            $controls.GroupName.ItemsSource = $null
            $state.MessageGroupsLoaded = $false
            $controls.Status.Text = "SQL group operation failed or its outcome is unknown: $($_.Exception.Message)`nRefresh the group list before retrying."
        }
        elseif ($state.Operation -eq 'Statistics') {
            $controls.StatisticsGroups.ItemsSource = $null
            $controls.StatisticsMessages.ItemsSource = $null
            $controls.StatisticsSummary.Text = 'Statistics lookup failed. No results loaded.'
            $controls.Status.Text = "Could not read statistics: $($_.Exception.Message)"
        }
        elseif ($state.Operation -eq 'ReadTemplates') {
            Set-ToastGuiTemplateItems -Items @()
            $state.TemplatesLoaded = $false
            $state.OpenTemplates = $false
            $controls.Status.Text = "Could not read message templates: $($_.Exception.Message)"
        }
        elseif ($state.Operation -in @('SaveTemplate', 'UpdateTemplate', 'DeleteTemplate')) {
            Set-ToastGuiTemplateItems -Items @()
            $state.TemplatesLoaded = $false
            $controls.Status.Text = "Template operation failed or its outcome is unknown: $($_.Exception.Message)`nRefresh templates before retrying."
        }
        else {
            $controls.Status.Text = "Computer import failed or its outcome is unknown: $($_.Exception.Message)`nCheck SQL before retrying."
        }
    }
    finally {
        $state.Worker.Dispose()
        $state.Worker = $null
        $state.Pending = $null
        $state.Operation = $null
        $controls.Tabs.IsEnabled = $true
        $controls.Close.IsEnabled = $true
        if ($state.OpenGroups) {
            $state.OpenGroups = $false
            $controls.AdGroups.IsDropDownOpen = $true
        }
        if ($state.OpenTemplates) {
            $state.OpenTemplates = $false
            $controls.MessageTemplate.IsDropDownOpen = $true
        }
        if ($state.OpenMessageGroups) {
            $state.OpenMessageGroups = $false
            $controls.GroupName.IsDropDownOpen = $true
        }
        if ($state.OpenImportSqlGroups) {
            $state.OpenImportSqlGroups = $false
            $controls.ImportSqlGroups.IsDropDownOpen = $true
        }
    }
})

try {
    [void]$window.ShowDialog()
}
finally {
    $timer.Stop()
    if ($null -ne $state.Worker) { $state.Worker.Dispose() }
}
