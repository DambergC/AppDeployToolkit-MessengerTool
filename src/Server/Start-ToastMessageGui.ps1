<#
.SYNOPSIS
Opens a WPF composer for group-targeted client messages.
.DESCRIPTION
Requires interactive 64-bit Windows PowerShell 5.1 or PowerShell 7 on Windows,
running in STA mode. Uses the existing sender for SQL, validation and logging.
No connection is made until a message is confirmed for queueing.
.PARAMETER ConfigPath
Initial administrator configuration path. Can also be selected in the window.
.EXAMPLE
powershell.exe -NoProfile -STA -File .\Start-ToastMessageGui.ps1 -ConfigPath C:\Toast\admin.local.psd1
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\..\config\admin.local.psd1')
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
$controls.ConfigPath.Text = $ConfigPath
$state = @{ Worker = $null; Pending = $null }
$adminModulePath = Join-Path $PSScriptRoot '..\Module\ToastAdmin.psm1'
$timer = [Windows.Threading.DispatcherTimer]::new()
$timer.Interval = [timespan]::FromMilliseconds(150)

$controls.Browse.Add_Click({
    try {
        $dialog = [Microsoft.Win32.OpenFileDialog]::new()
        $dialog.Title = 'Select administrator configuration'
        $dialog.Filter = 'PowerShell data files (*.psd1)|*.psd1'
        if ($dialog.ShowDialog($window)) {
            $controls.ConfigPath.Text = $dialog.FileName
        }
    }
    catch {
        $controls.Status.Text = "Cannot select configuration: $($_.Exception.Message)"
    }
})
$controls.ExpiryMode.Add_SelectionChanged({
    $timestamp = $controls.ExpiryMode.SelectedItem.Tag -eq 'Timestamp'
    $controls.DurationPanel.Visibility = if ($timestamp) { 'Collapsed' } else { 'Visible' }
    $controls.TimestampPanel.Visibility = if ($timestamp) { 'Visible' } else { 'Collapsed' }
})
$controls.RepeatEnabled.Add_Click({
    $controls.RepeatPanel.IsEnabled = [bool]$controls.RepeatEnabled.IsChecked
})
$controls.Close.Add_Click({ $window.Close() })
$window.Add_Closing({
    param($closingWindow, $closingEvent)
    if ($null -ne $state.Worker) {
        $closingEvent.Cancel = $true
        $closingWindow.FindName('Status').Text = 'Queue operation is still running. Wait for its result before closing.'
    }
})

$controls.Queue.Add_Click({
    if ($null -ne $state.Worker) { return }
    try {
        $formParameters = @{
            ConfigPath = $controls.ConfigPath.Text
            GroupName = $controls.GroupName.Text
            Title = $controls.MessageTitle.Text
            Subtitle = $controls.Subtitle.Text
            Body = $controls.Body.Text
            AcknowledgeButtonText = $controls.AcknowledgeButtonText.Text
            ExpiryMode = [string]$controls.ExpiryMode.SelectedItem.Tag
            ActiveDuration = $controls.ActiveDuration.Text
            DurationUnit = [string]$controls.DurationUnit.SelectedItem.Content
            ExpiresUtc = $controls.ExpiresUtc.Text
            RepeatEnabled = [bool]$controls.RepeatEnabled.IsChecked
            RepeatInterval = $controls.RepeatInterval.Text
            RepeatUnit = [string]$controls.RepeatUnit.SelectedItem.Content
            RepeatCount = $controls.RepeatCount.Text
            CheckSqlPort = [bool]$controls.CheckSqlPort.IsChecked
        }
        $sendParameters = ConvertFrom-ToastMessageForm @formParameters
    }
    catch {
        $controls.Status.Text = "Please correct the form: $($_.Exception.Message)"
        return
    }

    $confirmation = "Queue '$($sendParameters.Title)' for SQL group '$($sendParameters.GroupName)'?`n`nConfiguration: $($sendParameters.ConfigPath)`n`nThis does not confirm delivery or acknowledgement."
    if ([Windows.MessageBox]::Show($window, $confirmation, 'Confirm queue operation',
            [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Question,
            [Windows.MessageBoxResult]::No) -ne [Windows.MessageBoxResult]::Yes) {
        return
    }

    try {
        $controls.Form.IsEnabled = $false
        $controls.Queue.IsEnabled = $false
        $controls.Close.IsEnabled = $false
        $controls.Status.Text = 'Queueing message. Please wait...'
        $state.Worker = [PowerShell]::Create()
        [void]$state.Worker.AddScript({
            param($ModulePath, $Parameters)
            $ErrorActionPreference = 'Stop'
            Import-Module $ModulePath -Force
            Send-ToastMessage @Parameters -Confirm:$false
        }).AddArgument($adminModulePath).AddArgument($sendParameters)
        $state.Pending = $state.Worker.BeginInvoke()
        $timer.Start()
    }
    catch {
        $controls.Status.Text = "Could not start queue operation: $($_.Exception.Message)"
        if ($null -ne $state.Worker) { $state.Worker.Dispose() }
        $state.Worker = $null
        $state.Pending = $null
        $controls.Form.IsEnabled = $true
        $controls.Queue.IsEnabled = $true
        $controls.Close.IsEnabled = $true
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
        if ($results.Count -ne 1 -or $null -eq $results[0].PSObject.Properties['MessageId']) {
            throw 'The sender did not return a single queued message ID.'
        }
        $controls.Status.Text = "Queued message $($results[0].MessageId) for group '$($results[0].GroupName)'. Delivery and acknowledgement are not confirmed."
        if ($state.Worker.Streams.Warning.Count -gt 0) {
            $controls.Status.Text += "`nWarnings: $($state.Worker.Streams.Warning -join '; ')"
        }
    }
    catch {
        $controls.Status.Text = "Queueing failed or its outcome is unknown: $($_.Exception.Message)`nCheck the server log and SQL queue before retrying to avoid duplicate messages."
    }
    finally {
        $state.Worker.Dispose()
        $state.Worker = $null
        $state.Pending = $null
        $controls.Form.IsEnabled = $true
        $controls.Queue.IsEnabled = $true
        $controls.Close.IsEnabled = $true
    }
})

try {
    [void]$window.ShowDialog()
}
finally {
    $timer.Stop()
    if ($null -ne $state.Worker) { $state.Worker.Dispose() }
}
