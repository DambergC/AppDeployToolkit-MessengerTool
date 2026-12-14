BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../src/Module/ToastMessageForm.psm1') -Force
}

Describe 'Message composer form' {
    BeforeEach {
        $config = Join-Path $TestDrive 'admin.local.psd1'
        Set-Content -LiteralPath $config -Value '@{}'
        $form = @{
            ConfigPath = $config
            GroupName = ' Pilot '
            Title = 'Maintenance'
            Subtitle = ''
            Body = "Save your work.`nRestart later."
            ActiveDuration = '2'
            DurationUnit = 'Hours'
        }
    }

    It 'maps a duration to sender parameters and preserves plain text without reading config or SQL' {
        Set-Content -LiteralPath $config -Value 'Not valid configuration; must not be evaluated here'
        $parameters = ConvertFrom-ToastMessageForm @form
        $parameters.ConfigPath | Should -Be $config
        $parameters.GroupName | Should -Be 'Pilot'
        $parameters.Body | Should -Be $form.Body
        $parameters.Subtitle | Should -Be ''
        $parameters.ActiveDuration | Should -Be 2
        $parameters.DurationUnit | Should -Be 'Hours'
        $parameters.AcknowledgeButtonText | Should -Not -BeNullOrEmpty
        $parameters.CheckSqlPort | Should -BeTrue
        $parameters.ContainsKey('ExpiresUtc') | Should -BeFalse
        $parameters.ContainsKey('RepeatCount') | Should -BeFalse
    }

    It 'uses only the selected expiry mode and normalizes explicit timezone offsets to UTC' {
        $form.ExpiryMode = 'Timestamp'
        $form.ExpiresUtc = [datetimeoffset]::UtcNow.AddDays(1).ToOffset([timespan]::FromHours(2)).ToString('o')
        $parameters = ConvertFrom-ToastMessageForm @form
        $parameters.ExpiresUtc.Kind | Should -Be ([DateTimeKind]::Utc)
        $parameters.ExpiresUtc | Should -Be ([datetimeoffset]::Parse($form.ExpiresUtc).UtcDateTime)
        $parameters.ContainsKey('ActiveDuration') | Should -BeFalse
        $parameters.ContainsKey('DurationUnit') | Should -BeFalse
    }

    It 'ignores stale inactive expiry and repeat fields' {
        $parameters = ConvertFrom-ToastMessageForm @form -ExpiresUtc invalid -RepeatInterval invalid -RepeatCount invalid
        $parameters.ActiveDuration | Should -Be 2
        $parameters.ContainsKey('ExpiresUtc') | Should -BeFalse
        $parameters.ContainsKey('RepeatIntervalSeconds') | Should -BeFalse
    }

    It 'maps enabled repeats in <Unit> and forwards the port check and custom label' -ForEach @(
        @{ Unit = 'Minutes'; ExpectedSeconds = 300 }
        @{ Unit = 'Seconds'; ExpectedSeconds = 5 }
    ) {
        $parameters = ConvertFrom-ToastMessageForm @form -RepeatEnabled -RepeatInterval 5 -RepeatUnit $Unit -RepeatCount 3 -CheckSqlPort:$false -AcknowledgeButtonText ' OK '
        $parameters.RepeatIntervalSeconds | Should -Be $ExpectedSeconds
        $parameters.RepeatCount | Should -Be 3
        $parameters.CheckSqlPort | Should -BeFalse
        $parameters.AcknowledgeButtonText | Should -Be 'OK'
    }

    It 'rejects invalid <Field> input before queueing' -ForEach @(
        @{ Field = 'GroupName'; Value = ' ' }
        @{ Field = 'GroupName'; Value = ('g' * 129) }
        @{ Field = 'Title'; Value = ' ' }
        @{ Field = 'Title'; Value = ('t' * 201) }
        @{ Field = 'Subtitle'; Value = ('s' * 201) }
        @{ Field = 'Body'; Value = "`n " }
        @{ Field = 'Body'; Value = ('b' * 4001) }
        @{ Field = 'ActiveDuration'; Value = '1.5' }
        @{ Field = 'ActiveDuration'; Value = '0' }
        @{ Field = 'DurationUnit'; Value = 'Weeks' }
        @{ Field = 'AcknowledgeButtonText'; Value = 'Timeout' }
    ) {
        $form[$Field] = $Value
        { ConvertFrom-ToastMessageForm @form } | Should -Throw
    }

    It 'accepts the SQL text length boundaries without truncating' {
        $form.GroupName = 'g' * 128
        $form.Title = 't' * 200
        $form.Subtitle = 's' * 200
        $form.Body = 'b' * 4000
        $parameters = ConvertFrom-ToastMessageForm @form
        $parameters.GroupName.Length | Should -Be 128
        $parameters.Title.Length | Should -Be 200
        $parameters.Subtitle.Length | Should -Be 200
        $parameters.Body.Length | Should -Be 4000
    }

    It 'rejects missing configuration files and directories' {
        $form.ConfigPath = Join-Path $TestDrive 'missing.psd1'
        { ConvertFrom-ToastMessageForm @form } | Should -Throw
        $form.ConfigPath = $TestDrive
        { ConvertFrom-ToastMessageForm @form } | Should -Throw
    }

    It 'accepts an existing XML configuration path for the sender' {
        $form.ConfigPath = Join-Path $TestDrive 'gui.xml'
        Set-Content -LiteralPath $form.ConfigPath -Value '<ToastMessageGui />'
        $parameters = ConvertFrom-ToastMessageForm @form
        $parameters.ConfigPath | Should -Be $form.ConfigPath
    }

    It 'rejects timestamps without timezones or in the past' {
        $form.ExpiryMode = 'Timestamp'
        $form.ExpiresUtc = '2099-01-01T12:00:00'
        { ConvertFrom-ToastMessageForm @form } | Should -Throw '*timezone*'
        $form.ExpiresUtc = '2000-01-01T12:00:00Z'
        { ConvertFrom-ToastMessageForm @form } | Should -Throw '*future*'
    }

    It 'rejects incomplete or invalid enabled repeat settings' -ForEach @(
        @{ Interval = ''; Count = '2' }
        @{ Interval = '0'; Count = '2' }
        @{ Interval = '5'; Count = '' }
        @{ Interval = '5'; Count = '1' }
        @{ Interval = '5'; Count = '2.5' }
        @{ Interval = '35791395'; Count = '2' }
    ) {
        { ConvertFrom-ToastMessageForm @form -RepeatEnabled -RepeatInterval $Interval -RepeatCount $Count } | Should -Throw
    }
}

Describe 'WPF composer layout' {
    It 'opens the real composer, validates a submission without SQL and closes on Windows' -Skip:([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        Import-Module (Join-Path $PSScriptRoot '../src/Module/ToastGuiConfig.psm1') -Force
        $guiPath = Join-Path $TestDrive 'smoke-gui.xml'
        $guiSettings = ConvertTo-ToastGuiConfig -SqlServer 'sql.example.test' -SqlDatabase 'Toast' `
            -SqlPort '1433' -BackgroundColor '#000000' -AccentColor '#123456' -AdGroupsOu 'OU=Groups,DC=test'
        Save-ToastGuiConfig -Path $guiPath -Config $guiSettings
        $powerShell = [PowerShell]::Create()
        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.ApartmentState = 'STA'
        $runspace.ThreadOptions = 'ReuseThread'
        $runspace.Open()
        $powerShell.Runspace = $runspace
        try {
            [void]$powerShell.AddScript({
                param($LauncherPath, $GuiPath)
                $ErrorActionPreference = 'Stop'
                Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
                $probeState = @{ Error = $null; Visited = $false }
                $probeTimer = [Windows.Threading.DispatcherTimer]::new()
                $probeTimer.Interval = [timespan]::FromMilliseconds(300)
                $probeTimer.Add_Tick({
                    $probeTimer.Stop()
                    $composer = $null
                    try {
                        $composer = [Windows.PresentationSource]::CurrentSources |
                            ForEach-Object { $_.RootVisual } |
                            Where-Object { $_ -is [Windows.Window] -and $_.Title -eq 'Client message composer' } |
                            Select-Object -First 1
                        if ($null -eq $composer) { throw 'Composer did not open.' }
                        $probeState.Visited = $true
                        if ($composer.FindName('SqlServer').Text -ne 'sql.example.test' -or
                            $composer.FindName('AdGroupsOu').Text -ne 'OU=Groups,DC=test' -or
                            $composer.Background.Color.ToString() -ne '#FF000000' -or
                            $composer.FindName('HeaderTitle').Foreground.Color.ToString() -ne '#FFFFFFFF') {
                            throw 'Saved configuration and dark theme were not applied.'
                        }
                        $tabs = $composer.FindName('Tabs')
                        if ($tabs.Items.Count -ne 4) { throw 'Expected four administration tabs.' }
                        $tabs.SelectedIndex = 1
                        if ($null -eq $composer.FindName('RefreshMessages') -or $null -eq $composer.FindName('Messages') -or
                            $null -eq $composer.FindName('DeleteMessage')) {
                            throw 'Message browser controls were not found.'
                        }
                        $tabs.SelectedIndex = 2
                        if ($composer.FindName('AdGroups') -isnot [Windows.Controls.ComboBox] -or $null -eq $composer.FindName('ImportComputers')) {
                            throw 'AD computer import controls were not found.'
                        }
                        $composer.FindName('AdGroups').ItemsSource = @([pscustomobject]@{ DistinguishedName = 'CN=Pilot,OU=Groups,DC=test' })
                        $composer.FindName('AdGroupsOu').Text = 'OU=Other,DC=test'
                        if ($null -ne $composer.FindName('AdGroups').ItemsSource) {
                            throw 'Changing the AD groups OU did not clear the previous results.'
                        }
                        $tabs.SelectedIndex = 3
                        if ($null -eq $composer.FindName('SaveSettings') -or $null -eq $composer.FindName('SqlServer')) {
                            throw 'Configuration controls were not found.'
                        }
                        $tabs.SelectedIndex = 0
                        $composer.FindName('ExpiryMode').SelectedIndex = 1
                        if ($composer.FindName('TimestampPanel').Visibility -ne 'Visible') {
                            throw 'Timestamp mode did not reveal the timestamp input.'
                        }
                        $composer.FindName('ConfigPath').Text = Join-Path ([IO.Path]::GetDirectoryName($GuiPath)) 'missing-toast-config.psd1'
                        $composer.FindName('Queue').RaiseEvent(
                            [Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
                        if ($composer.FindName('Status').Text -notlike 'Please correct the form:*') {
                            throw 'Invalid submission did not show a validation error.'
                        }
                        if (-not $composer.FindName('Queue').IsEnabled) {
                            throw 'Validation failure left the form disabled.'
                        }
                    }
                    catch {
                        $probeState.Error = $_
                    }
                    finally {
                        if ($null -ne $composer) { $composer.Close() }
                    }
                }.GetNewClosure())
                try {
                    $probeTimer.Start()
                    & $LauncherPath -ConfigPath $GuiPath
                }
                finally {
                    $probeTimer.Stop()
                }
                if ($null -ne $probeState.Error) { throw $probeState.Error }
                if (-not $probeState.Visited) { throw 'Composer was not exercised.' }
            }).AddArgument((Join-Path $PSScriptRoot '../src/Server/Start-ToastMessageGui.ps1')).AddArgument($guiPath)
            $powerShell.Invoke()
            $powerShell.Streams.Error.Count | Should -Be 0
        }
        finally {
            $powerShell.Dispose()
            $runspace.Dispose()
        }
    }
}
