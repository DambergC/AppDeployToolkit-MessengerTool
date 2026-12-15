BeforeDiscovery {
    Import-Module (Join-Path $PSScriptRoot '../src/Module/ToastStatistics.psm1') -Force
}

Describe 'GUI statistics' {
    InModuleScope ToastStatistics {
        BeforeEach {
            Mock Import-ToastConfig {
                @{ SqlServer = 'sql01'; SqlDatabase = 'Toast'; SqlPort = 1433; CommandTimeoutSeconds = 15 }
            }
            Mock Get-ToastConnectionString { 'test connection' }
            Mock Get-ToastSqlCredential { $null }
        }

        It 'counts group membership and estimates UTF-16 text bytes per eligible recipient per poll' {
            Mock Invoke-ToastSql {
                $table = [System.Data.DataTable]::new()
                if ($CommandText -like 'SELECT g.GroupName*') {
                    [void]$table.Columns.Add('GroupName', [string])
                    [void]$table.Columns.Add('IsGroupActive', [bool])
                    foreach ($name in @('ComputerCount','ActiveComputerCount','InactiveComputerCount')) {
                        [void]$table.Columns.Add($name, [int])
                    }
                    [void]$table.Rows.Add('Pilot', $true, 3, 2, 1)
                    [void]$table.Rows.Add('Empty', $false, 0, 0, 0)
                }
                else {
                    [void]$table.Columns.Add('MessageId', [long])
                    foreach ($name in @('GroupName','Title','Subtitle','Body','AcknowledgeButtonText')) {
                        [void]$table.Columns.Add($name, [string])
                    }
                    [void]$table.Columns.Add('ExpiresUtc', [datetime])
                    [void]$table.Columns.Add('IsCancelled', [bool])
                    [void]$table.Columns.Add('IsGroupActive', [bool])
                    [void]$table.Columns.Add('EligibleComputerCount', [int])
                    $supplementaryCharacter = [char]::ConvertFromUtf32(0x1F600)
                    [void]$table.Rows.Add(42L, 'Pilot', 'A', ([char]0x00E5), $supplementaryCharacter, 'OK', [datetime]'2026-01-02', $false, $true, 2)
                    [void]$table.Rows.Add(43L, 'Empty', 'Old', [DBNull]::Value, 'Message', 'OK', [datetime]'2020-01-02', $true, $false, 0)
                }
                Write-Output -NoEnumerate $table
            }

            $statistics = Get-ToastStatistics -ConfigPath 'admin.xml'
            $statistics.Groups.Count | Should -Be 2
            $statistics.Groups[0].ComputerCount | Should -Be 3
            $statistics.Groups[0].ActiveComputerCount | Should -Be 2
            $statistics.Groups[0].InactiveComputerCount | Should -Be 1
            $statistics.Messages.Count | Should -Be 2
            $currentMessage = $statistics.Messages | Where-Object MessageId -eq 42
            $inactiveMessage = $statistics.Messages | Where-Object MessageId -eq 43
            $currentMessage.TextBytesPerComputer | Should -Be 12
            $currentMessage.EligibleComputerCount | Should -Be 2
            $currentMessage.EstimatedBytesPerPoll | Should -Be 24
            $inactiveMessage.EstimatedBytesPerPoll | Should -Be 0
            Should -Invoke Invoke-ToastSql -Times 2 -Exactly
            Should -Invoke Invoke-ToastSql -Times 1 -Exactly -ParameterFilter {
                $CommandText -like 'SELECT g.GroupName*' -and
                $CommandText -notmatch '\b(INSERT|UPDATE|DELETE)\b' -and $CommandTimeoutSeconds -eq 15
            }
            Should -Invoke Invoke-ToastSql -Times 1 -Exactly -ParameterFilter {
                $CommandText -match 'SELECT TOP \(200\)' -and
                $CommandText -match 'SYSUTCDATETIME\(\)' -and
                $CommandText -notmatch '\b(INSERT|UPDATE|DELETE)\b'
            }
        }

        It 'propagates SQL errors instead of returning partial statistics' {
            Mock Invoke-ToastSql {
                if ($CommandText -like 'SELECT g.GroupName*') {
                    $table = [System.Data.DataTable]::new()
                    [void]$table.Columns.Add('GroupName', [string])
                    [void]$table.Columns.Add('IsGroupActive', [bool])
                    foreach ($name in @('ComputerCount','ActiveComputerCount','InactiveComputerCount')) {
                        [void]$table.Columns.Add($name, [int])
                    }
                    Write-Output -NoEnumerate $table
                }
                else {
                    throw 'Message statistics permission denied'
                }
            }

            { Get-ToastStatistics -ConfigPath 'admin.xml' } | Should -Throw '*Message statistics permission denied*'
        }
    }
}
