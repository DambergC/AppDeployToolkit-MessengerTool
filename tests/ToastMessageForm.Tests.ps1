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
        @{ Field = 'Title'; Value = ('t' * 51) }
        @{ Field = 'Subtitle'; Value = ('s' * 51) }
        @{ Field = 'Body'; Value = "`n " }
        @{ Field = 'Body'; Value = ('b' * 401) }
        @{ Field = 'ActiveDuration'; Value = '1.5' }
        @{ Field = 'ActiveDuration'; Value = '0' }
        @{ Field = 'DurationUnit'; Value = 'Weeks' }
        @{ Field = 'AcknowledgeButtonText'; Value = 'Timeout' }
    ) {
        $form[$Field] = $Value
        { ConvertFrom-ToastMessageForm @form } | Should -Throw
    }

    It 'accepts the GUI text length boundaries without truncating' {
        $form.GroupName = 'g' * 128
        $form.Title = 't' * 50
        $form.Subtitle = 's' * 50
        $form.Body = 'b' * 400
        $parameters = ConvertFrom-ToastMessageForm @form
        $parameters.GroupName.Length | Should -Be 128
        $parameters.Title.Length | Should -Be 50
        $parameters.Subtitle.Length | Should -Be 50
        $parameters.Body.Length | Should -Be 400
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

    It 'validates scheduled publication and requires an explicit expiry after publication' {
        $form.PublishUtc = [datetimeoffset]::UtcNow.AddDays(1).ToOffset([timespan]::FromHours(2)).ToString('o')
        $result = ConvertFrom-ToastMessageForm @form
        $result.PublishUtc | Should -Be ([datetimeoffset]::Parse($form.PublishUtc).UtcDateTime)
        $form.ExpiryMode = 'Timestamp'
        $form.ExpiresUtc = [datetimeoffset]::UtcNow.AddHours(1).ToString('o')
        { ConvertFrom-ToastMessageForm @form } | Should -Throw '*after*publication*'
        $form.ExpiresUtc = [datetimeoffset]::UtcNow.AddDays(2).ToString('o')
        (ConvertFrom-ToastMessageForm @form).ContainsKey('PublishUtc') | Should -BeTrue
        $form.PublishUtc = '2000-01-01T00:00:00Z'
        { ConvertFrom-ToastMessageForm @form } | Should -Throw '*future*'
        $form.PublishUtc = '2099-01-01T00:00:00'
        { ConvertFrom-ToastMessageForm @form } | Should -Throw '*timezone*'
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

Describe 'GUI expiry selection' {
    It 'combines the selected calendar date and time as UTC regardless of the date kind' {
        $date = [datetime]::SpecifyKind([datetime]::UtcNow.AddDays(1).Date, [DateTimeKind]::Local)
        $expiry = ConvertFrom-ToastExpirySelection -Date $date -Hour '17' -Minute '45'
        $expiry.Kind | Should -Be ([DateTimeKind]::Utc)
        $expiry.ToString('yyyy-MM-dd HH:mm') | Should -Be ($date.ToString('yyyy-MM-dd') + ' 17:45')
    }

    It 'rejects missing dates, past dates and invalid time selections' {
        { ConvertFrom-ToastExpirySelection -Date $null -Hour '12' -Minute '00' } | Should -Throw '*date*'
        { ConvertFrom-ToastExpirySelection -Date ([datetime]'2000-01-01') -Hour '12' -Minute '00' } | Should -Throw '*future*'
        $tomorrow = [datetime]::UtcNow.AddDays(1)
        { ConvertFrom-ToastExpirySelection -Date $tomorrow -Hour '24' -Minute '00' } | Should -Throw '*time*'
        { ConvertFrom-ToastExpirySelection -Date $tomorrow -Hour '12' -Minute '60' } | Should -Throw '*time*'
        { ConvertFrom-ToastExpirySelection -Date $tomorrow -Hour '' -Minute '00' } | Should -Throw '*time*'
    }
}

Describe 'GUI publication selection' {
    It 'combines date and time as UTC and rejects missing, past, and invalid selections' {
        $date = [datetime]::SpecifyKind([datetime]::UtcNow.AddDays(1).Date, [DateTimeKind]::Local)
        $value = ConvertFrom-ToastPublishSelection -Date $date -Hour '17' -Minute '45'
        $value.Kind | Should -Be ([DateTimeKind]::Utc)
        $value.ToString('yyyy-MM-dd HH:mm') | Should -Be ($date.ToString('yyyy-MM-dd') + ' 17:45')
        { ConvertFrom-ToastPublishSelection -Date $null -Hour '12' -Minute '00' } | Should -Throw '*date*'
        { ConvertFrom-ToastPublishSelection -Date ([datetime]'2000-01-01') -Hour '12' -Minute '00' } | Should -Throw '*future*'
        { ConvertFrom-ToastPublishSelection -Date $date -Hour '24' -Minute '00' } | Should -Throw '*time*'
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
                        if ($tabs.Items.Count -ne 6 -or $tabs.Items[4].Header -ne 'Configuration' -or
                            $tabs.Items[5].Header -ne 'Statistics') { throw 'Expected Statistics after Configuration.' }
                        $composer.Width = $composer.MinWidth
                        $composer.Height = $composer.MinHeight
                        $composer.FindName('Status').Text = ("A long validation error message.`n" * 12)
                        $composer.UpdateLayout()
                        $tabs.SelectedIndex = 1
                        if ($null -eq $composer.FindName('RefreshMessages') -or $null -eq $composer.FindName('Messages') -or
                            $null -eq $composer.FindName('DeleteMessage')) {
                            throw 'Message browser controls were not found.'
                        }
                        $tabs.SelectedIndex = 2
                        if ($composer.FindName('AdGroups') -isnot [Windows.Controls.ComboBox] -or
                            $null -eq $composer.FindName('ImportComputers') -or
                            $null -eq $composer.FindName('ShowGroupComputers') -or
                            $null -eq $composer.FindName('GroupComputers')) {
                            throw 'AD computer import controls were not found.'
                        }
                        $composer.FindName('AdGroups').ItemsSource = @([pscustomobject]@{ DistinguishedName = 'CN=Pilot,OU=Groups,DC=test' })
                        $composer.FindName('AdGroupsOu').Text = 'OU=Other,DC=test'
                        if ($null -ne $composer.FindName('AdGroups').ItemsSource) {
                            throw 'Changing the AD groups OU did not clear the previous results.'
                        }
                        if ($composer.FindName('ImportGroupName').MaxLength -ne 20) {
                            throw 'AD import group names must allow up to 20 characters.'
                        }
                        $importGrid = $tabs.Items[2].Content
                        if ($importGrid -isnot [Windows.Controls.Grid] -or $importGrid.ColumnDefinitions.Count -ne 3) {
                            throw 'AD import must use two columns.'
                        }
                        $composer.UpdateLayout()
                        foreach ($name in @('ImportGroupName','AdImportMode','AdGroups','ImportComputers','ShowGroupComputers','GroupComputers')) {
                            $field = $composer.FindName($name)
                            $origin = $field.TranslatePoint([Windows.Point]::new(0,0), $importGrid)
                            if ($origin.Y -lt 0 -or $origin.Y + $field.ActualHeight -gt $importGrid.ActualHeight + 1) {
                                throw "AD import field $name is clipped at the minimum window size."
                            }
                        }
                        $tabs.SelectedIndex = 3
                        if ($null -eq $composer.FindName('SaveTemplate') -or $null -eq $composer.FindName('Templates')) {
                            throw 'Template controls were not found.'
                        }
                        $composer.FindName('Templates').ItemsSource = @([pscustomobject]@{
                            TemplateId = 42; Name = 'Test'; Title = 'Template title'; Subtitle = 'Subtitle'
                            Body = "Saved body`nSecond line"; AcknowledgeButtonText = 'OK'
                        })
                        $composer.FindName('MessageTemplate').ItemsSource = $composer.FindName('Templates').ItemsSource
                        $composer.FindName('Templates').SelectedIndex = 0
                        $composer.FindName('UseTemplate').RaiseEvent(
                            [Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
                        if ($tabs.SelectedIndex -ne 0 -or $composer.FindName('MessageTitle').Text -ne 'Template title' -or
                            $composer.FindName('Body').Text -ne "Saved body`nSecond line" -or
                            $composer.FindName('MessageTemplate').SelectedItem.TemplateId -ne 42) {
                            throw 'Selected template was not loaded into the composer.'
                        }
                        $tabs.SelectedIndex = 4
                        if ($null -eq $composer.FindName('SaveSettings') -or $null -eq $composer.FindName('SqlServer')) {
                            throw 'Configuration controls were not found.'
                        }
                        $tabs.SelectedIndex = 0
                        if ($null -ne $composer.FindName('RepeatEnabled') -or $null -ne $composer.FindName('RepeatPanel')) {
                            throw 'Repeat controls must not be present.'
                        }
                        if ($composer.FindName('ExpiryDate') -isnot [Windows.Controls.DatePicker] -or
                            $composer.FindName('ExpiryHour').Items.Count -ne 24 -or
                            $composer.FindName('ExpiryMinute').Items.Count -ne 60) {
                            throw 'UTC date/time selectors were not initialized.'
                        }
                        if ($composer.FindName('ExpiryMode').Items.Count -ne 3) {
                            throw 'Expected date, minutes-after-publishing, and hours-after-publishing expiry modes.'
                        }
                        if ($composer.FindName('GroupName') -isnot [Windows.Controls.ComboBox] -or
                            $composer.FindName('PublishHour').Items.Count -ne 24 -or
                            $composer.FindName('PublishMinute').Items.Count -ne 60) {
                            throw 'Group and publication selectors were not initialized.'
                        }
                        $composer.FindName('PublishMode').SelectedIndex = 1
                        if ($composer.FindName('PublishTimestampPanel').Visibility -ne [Windows.Visibility]::Visible) {
                            throw 'Scheduled publication selectors were not shown.'
                        }
                        $composer.FindName('PublishMode').SelectedIndex = 0
                        $composer.FindName('ExpiryMode').SelectedIndex = 1
                        if ($composer.FindName('ExpiryTimestampPanel').Visibility -ne [Windows.Visibility]::Collapsed -or
                            $composer.FindName('ExpiryDurationPanel').Visibility -ne [Windows.Visibility]::Visible) {
                            throw 'Selecting a duration expiry did not show its duration input.'
                        }
                        $composer.FindName('ExpiryMode').SelectedIndex = 0
                        $composer.UpdateLayout()
                        $form = $composer.FindName('Form')
                        if ($form -isnot [Windows.Controls.Grid] -or $form.ColumnDefinitions.Count -ne 3) {
                            throw 'Expected two form columns separated by a gutter.'
                        }
                        foreach ($name in @('GroupName','MessageTemplate','MessageTitle','Subtitle','Body')) {
                            $field = $composer.FindName($name)
                            $origin = $field.TranslatePoint([Windows.Point]::new(0,0), $form)
                            if ($origin.Y -lt 0 -or $origin.Y + $field.ActualHeight -gt $form.ActualHeight + 1) {
                                throw "Field $name is clipped at the minimum window size."
                            }
                        }
                        $configurationGrid = $tabs.Items[4].Content
                        $configurationColumns = $configurationGrid.Children[1]
                        if ($configurationColumns -isnot [Windows.Controls.Grid] -or $configurationColumns.ColumnDefinitions.Count -ne 3) {
                            throw 'Configuration must use two columns.'
                        }
                        $tabs.SelectedIndex = 4
                        $composer.UpdateLayout()
                        foreach ($name in @('ConfigPath','SqlServer','SqlDatabase','SqlPort','TrustServerCertificate','AdGroupsOu','BackgroundColor','AccentColor','SaveSettings')) {
                            $field = $composer.FindName($name)
                            $origin = $field.TranslatePoint([Windows.Point]::new(0,0), $configurationGrid)
                            if ($origin.Y -lt 0 -or $origin.Y + $field.ActualHeight -gt $configurationGrid.ActualHeight + 1) {
                                throw "Configuration field $name is clipped at the minimum window size."
                            }
                        }
                        $tabs.SelectedIndex = 0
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
