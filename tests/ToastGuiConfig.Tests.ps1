BeforeDiscovery {
    Import-Module (Join-Path $PSScriptRoot '../src/Module/ToastGuiConfig.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '../src/Module/ToastSql.psm1') -Force
    Import-Module (Join-Path $PSScriptRoot '../src/Module/ToastMessageBrowser.psm1') -Force
}

Describe 'GUI XML configuration' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '../src/Module/ToastSql.psm1') -Force
    }

    BeforeEach {
        $xmlPath = Join-Path $TestDrive 'settings.xml'
        $settings = ConvertTo-ToastGuiConfig -SqlServer ' sql01.example.test ' -SqlDatabase 'Toast & More' `
            -SqlPort '1433' -BackgroundColor '#f4f6f8' -AccentColor '#145da0' -AdGroupsOu ' OU=Groups & Teams,DC=test '
    }

    It 'round trips XML, replaces an existing file, and supplies secure sender settings' {
        Save-ToastGuiConfig -Path $xmlPath -Config $settings
        $settings.SqlServer = 'sql02'
        Save-ToastGuiConfig -Path $xmlPath -Config $settings
        $loaded = Import-ToastGuiConfig -Path $xmlPath
        $loaded.SqlServer | Should -Be 'sql02'
        $loaded.SqlDatabase | Should -Be 'Toast & More'
        $loaded.SqlPort | Should -Be 1433
        $loaded.BackgroundColor | Should -Be '#F4F6F8'
        $loaded.AccentColor | Should -Be '#145DA0'
        $loaded.AdGroupsOu | Should -Be 'OU=Groups & Teams,DC=test'
        $loaded.UseIntegratedSecurity | Should -BeTrue
        $loaded.Encrypt | Should -BeTrue
        $loaded.TrustServerCertificate | Should -BeFalse
        $loaded.ContainsKey('SqlCredential') | Should -BeFalse
        $senderConfig = Import-ToastConfig -Path $xmlPath -RequiredProperties @('SqlServer','SqlDatabase','SqlPort','UseIntegratedSecurity','Encrypt','TrustServerCertificate','ConnectTimeoutSeconds','CommandTimeoutSeconds')
        $senderConfig.SqlServer | Should -Be 'sql02'
        $senderConfig.UseIntegratedSecurity | Should -BeTrue
        $connection = [System.Data.SqlClient.SqlConnectionStringBuilder]::new((Get-ToastConnectionString $senderConfig))
        $connection.DataSource | Should -Be 'tcp:sql02,1433'
        $connection.InitialCatalog | Should -Be 'Toast & More'
        $connection.IntegratedSecurity | Should -BeTrue
        $connection.Encrypt | Should -BeTrue
        $connection.TrustServerCertificate | Should -BeFalse
    }

    It 'persists opt-in server-certificate trust and applies it to the SQL connection' {
        $settings = ConvertTo-ToastGuiConfig -SqlServer 'sql01.example.test' -SqlDatabase 'Toast' `
            -SqlPort '1433' -BackgroundColor '#FFFFFF' -AccentColor '#000000' -TrustServerCertificate $true
        Save-ToastGuiConfig -Path $xmlPath -Config $settings
        $loaded = Import-ToastGuiConfig -Path $xmlPath
        $loaded.TrustServerCertificate | Should -BeTrue
        $senderConfig = Import-ToastConfig -Path $xmlPath -RequiredProperties @('SqlServer','SqlDatabase','SqlPort','UseIntegratedSecurity','Encrypt','TrustServerCertificate','ConnectTimeoutSeconds','CommandTimeoutSeconds')
        $connection = [System.Data.SqlClient.SqlConnectionStringBuilder]::new((Get-ToastConnectionString $senderConfig))
        $connection.TrustServerCertificate | Should -BeTrue
    }

    It 'defaults existing XML without TrustServerCertificate to certificate validation' {
        Set-Content -LiteralPath $xmlPath -Value '<ToastMessageGui version="1"><SqlServer>sql01</SqlServer><SqlDatabase>Toast</SqlDatabase><SqlPort>1433</SqlPort><BackgroundColor>#FFFFFF</BackgroundColor><AccentColor>#000000</AccentColor></ToastMessageGui>'
        $loaded = Import-ToastGuiConfig -Path $xmlPath
        $loaded.TrustServerCertificate | Should -BeFalse
        $loaded.AdGroupsOu | Should -BeNullOrEmpty
    }

    It 'rejects invalid <Field> without modifying an existing file' -ForEach @(
        @{ Field = 'SqlServer'; Value = ' ' }
        @{ Field = 'SqlDatabase'; Value = '' }
        @{ Field = 'SqlPort'; Value = '0' }
        @{ Field = 'SqlPort'; Value = '65536' }
        @{ Field = 'SqlPort'; Value = '1.5' }
        @{ Field = 'BackgroundColor'; Value = 'red' }
        @{ Field = 'AccentColor'; Value = '#12345678' }
    ) {
        Save-ToastGuiConfig -Path $xmlPath -Config $settings
        $before = Get-Content -LiteralPath $xmlPath -Raw
        $settings[$Field] = $Value
        { Save-ToastGuiConfig -Path $xmlPath -Config $settings } | Should -Throw
        Get-Content -LiteralPath $xmlPath -Raw | Should -Be $before
    }

    It 'rejects XML with DTDs, duplicate fields, unknown fields, or unsafe settings' -ForEach @(
        @{ Xml = '<!DOCTYPE ToastMessageGui [<!ENTITY x "x">]><ToastMessageGui version="1"><SqlServer>&x;</SqlServer></ToastMessageGui>' }
        @{ Xml = '<ToastMessageGui version="1"><SqlServer>a</SqlServer><SqlServer>b</SqlServer></ToastMessageGui>' }
        @{ Xml = '<ToastMessageGui version="1"><SqlServer>a</SqlServer><Password>x</Password></ToastMessageGui>' }
        @{ Xml = '<ToastMessageGui version="1"><SqlServer>a</SqlServer><SqlDatabase>b</SqlDatabase><SqlPort>1433</SqlPort><BackgroundColor>#FFFFFF</BackgroundColor><AccentColor>#000000</AccentColor><Encrypt>false</Encrypt></ToastMessageGui>' }
        @{ Xml = '<ToastMessageGui version="1"><SqlServer>a</SqlServer><SqlDatabase>b</SqlDatabase><SqlPort>1433</SqlPort><BackgroundColor>#FFFFFF</BackgroundColor><AccentColor>#000000</AccentColor><TrustServerCertificate>sometimes</TrustServerCertificate></ToastMessageGui>' }
        @{ Xml = '<ToastMessageGui version="2"></ToastMessageGui>' }
    ) {
        Set-Content -LiteralPath $xmlPath -Value $Xml
        { Import-ToastGuiConfig -Path $xmlPath } | Should -Throw
    }

    It 'rejects oversize XML and does not create non-XML output files' {
        Set-Content -LiteralPath $xmlPath -Value ('x' * 65537)
        { Import-ToastGuiConfig -Path $xmlPath } | Should -Throw '*64 KB*'
        { Save-ToastGuiConfig -Path (Join-Path $TestDrive 'settings.psd1') -Config $settings } | Should -Throw '*.xml*'
    }
}

Describe 'Existing message browser' {
    InModuleScope ToastMessageBrowser {
        BeforeEach {
            Mock Import-ToastConfig { @{ SqlServer = 'sql01'; SqlDatabase = 'Toast'; SqlPort = 1433; CommandTimeoutSeconds = 15 } }
            Mock Get-ToastConnectionString { 'test connection' }
            Mock Get-ToastSqlCredential { $null }
        }

        It 'reads a bounded newest-first list and preserves message data' {
            Mock Invoke-ToastSql {
                $table = [System.Data.DataTable]::new()
                foreach ($name in @('MessageId','GroupName','Title','Subtitle','Body','AcknowledgeButtonText','CreatedUtc','PublishUtc','ExpiresUtc','RepeatIntervalSeconds','RepeatCount','IsCancelled')) {
                    [void]$table.Columns.Add($name)
                }
                [void]$table.Rows.Add(@(42, 'Pilot', 'Title', [DBNull]::Value, "Line 1`nLine 2", 'OK', '2026-01-01', [DBNull]::Value, '2026-01-02', [DBNull]::Value, [DBNull]::Value, $false))
                Write-Output -NoEnumerate $table
            }

            $rows = @(Get-ToastQueuedMessage -ConfigPath 'admin.xml')
            $rows.Count | Should -Be 1
            $rows[0].GroupName | Should -Be 'Pilot'
            $rows[0].Body | Should -Be "Line 1`nLine 2"
            $rows[0].Subtitle | Should -Be ''
            $rows[0].RepeatCount | Should -BeNullOrEmpty
            Should -Invoke Invoke-ToastSql -Times 1 -Exactly -ParameterFilter {
                $CommandText -match 'SELECT TOP \(200\)' -and $CommandText -match 'ORDER BY m.MessageId DESC' -and
                $CommandText -match 'FROM dbo.ToastMessage AS m' -and $CommandText -notmatch '\b(INSERT|UPDATE|DELETE)\b' -and
                $CommandTimeoutSeconds -eq 15
            }
        }

        It 'loads active groups from SQL and propagates lookup errors' {
            Mock Invoke-ToastSql {
                $table = [System.Data.DataTable]::new()
                [void]$table.Columns.Add('GroupName', [string])
                [void]$table.Rows.Add('Pilot')
                [void]$table.Rows.Add(('g' * 128))
                Write-Output -NoEnumerate $table
            }
            $groups = @(Get-ToastMessageGroup -ConfigPath 'admin.xml')
            $groups.Count | Should -Be 2
            $groups[0] | Should -Be 'Pilot'
            $groups[1].Length | Should -Be 128
            Should -Invoke Invoke-ToastSql -Times 1 -Exactly -ParameterFilter {
                $CommandText -match 'WHERE IsActive = 1 ORDER BY GroupName'
            }
            Mock Invoke-ToastSql { throw 'Group lookup denied' }
            { Get-ToastMessageGroup -ConfigPath 'admin.xml' } | Should -Throw '*Group lookup denied*'
        }

        It 'returns no messages for an empty table and propagates SQL failures' {
            Mock Invoke-ToastSql { Write-Output -NoEnumerate ([System.Data.DataTable]::new()) }
            @(Get-ToastQueuedMessage -ConfigPath 'admin.xml').Count | Should -Be 0
            Mock Invoke-ToastSql { throw 'Read permission denied' }
            { Get-ToastQueuedMessage -ConfigPath 'admin.xml' } | Should -Throw '*Read permission denied*'
        }

        It 'deletes only the selected ID with audit identity and reports a missing row' {
            Mock Get-ToastDeletionIdentity { 'DOMAIN\admin' }
            Mock Invoke-ToastSql {
                $table = [System.Data.DataTable]::new()
                [void]$table.Columns.Add('Deleted', [int])
                [void]$table.Rows.Add(1)
                Write-Output -NoEnumerate $table
            }
            (Remove-ToastQueuedMessage -ConfigPath admin.xml -MessageId 42 -Confirm:$false).MessageId | Should -Be 42
            Should -Invoke Invoke-ToastSql -Times 1 -Exactly -ParameterFilter {
                $Parameters.MessageId -eq 42 -and $Parameters.DomainUser -eq 'DOMAIN\admin' -and
                $CommandText -match 'usp_DeleteToastMessage @MessageId = @MessageId' -and
                $CommandText -match 'sp_set_session_context'
            }
            Mock Invoke-ToastSql {
                $table = [System.Data.DataTable]::new()
                [void]$table.Columns.Add('Deleted', [int])
                [void]$table.Rows.Add(0)
                Write-Output -NoEnumerate $table
            }
            { Remove-ToastQueuedMessage -ConfigPath admin.xml -MessageId 42 -Confirm:$false } | Should -Throw '*no longer exists*'
        }

        It 'does not connect when deletion is previewed' {
            Remove-ToastQueuedMessage -ConfigPath admin.xml -MessageId 42 -WhatIf
            Should -Invoke Import-ToastConfig -Times 0
        }
    }
}
