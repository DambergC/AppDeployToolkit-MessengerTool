BeforeDiscovery {
    Import-Module (Join-Path $PSScriptRoot '../src/Module/ToastMessageTemplate.psm1') -Force
}

Describe 'Message template persistence' {
    InModuleScope ToastMessageTemplate {
        BeforeEach {
            Mock Import-ToastConfig { @{ CommandTimeoutSeconds = 15 } }
            Mock Get-ToastConnectionString { 'test' }
            Mock Get-ToastSqlCredential { $null }
            Mock Invoke-ToastSql {
                $table = [System.Data.DataTable]::new()
                foreach ($column in @('TemplateId','Name','Title','Subtitle','Body','AcknowledgeButtonText')) {
                    [void]$table.Columns.Add($column)
                }
                [void]$table.Rows.Add('42', "Maintenance's template", 'Maintenance', '', "Save your work.`nRestart.", 'OK')
                Write-Output -NoEnumerate $table
            }
            $template = @{
                ConfigPath = 'admin.xml'
                Name = " Maintenance's template "
                Title = 'Maintenance'
                Subtitle = ''
                Body = "Save your work.`nRestart."
                AcknowledgeButtonText = 'OK'
            }
        }

        It 'inserts content using SQL parameters and returns the persisted template without queueing' {
            $result = Save-ToastMessageTemplate @template
            $result.TemplateId | Should -Be 42
            $result.Name | Should -Be "Maintenance's template"
            $result.Body | Should -Be $template.Body
            Should -Invoke Invoke-ToastSql -Times 1 -Exactly -ParameterFilter {
                $CommandText -like 'INSERT dbo.ToastMessageTemplate*' -and
                $CommandText -notlike '*usp_QueueToastMessage*' -and
                $CommandText -notlike "*Maintenance*" -and
                $Parameters.Name -eq "Maintenance's template" -and
                $Parameters.Body -eq "Save your work.`nRestart." -and
                $Parameters.Subtitle -eq '' -and $Parameters.AcknowledgeButtonText -eq 'OK'
            }
        }

        It 'rejects invalid <Field> before SQL' -ForEach @(
            @{ Field = 'Name'; Value = ' ' }
            @{ Field = 'Name'; Value = ('n' * 201) }
            @{ Field = 'Title'; Value = ('t' * 51) }
            @{ Field = 'Title'; Value = ' ' }
            @{ Field = 'Subtitle'; Value = ('s' * 51) }
            @{ Field = 'Body'; Value = ('b' * 401) }
            @{ Field = 'Body'; Value = ' ' }
            @{ Field = 'AcknowledgeButtonText'; Value = 'Timeout' }
        ) {
            $template[$Field] = $Value
            { Save-ToastMessageTemplate @template } | Should -Throw
            Should -Invoke Invoke-ToastSql -Times 0
            Should -Invoke Import-ToastConfig -Times 0
        }

        It 'accepts boundaries and resolves the default button without group or expiry' {
            $template.Name = 'n' * 200
            $template.Title = 't' * 50
            $template.Subtitle = 's' * 50
            $template.Body = 'b' * 400
            $template.AcknowledgeButtonText = ''
            Save-ToastMessageTemplate @template | Out-Null
            Should -Invoke Invoke-ToastSql -Times 1 -Exactly -ParameterFilter {
                $Parameters.Name.Length -eq 200 -and $Parameters.Title.Length -eq 50 -and
                $Parameters.Subtitle.Length -eq 50 -and $Parameters.Body.Length -eq 400 -and
                $Parameters.AcknowledgeButtonText.Length -gt 0 -and
                -not $Parameters.ContainsKey('GroupName') -and -not $Parameters.ContainsKey('ExpiresUtc')
            }
        }

        It 'loads reusable content from SQL and normalizes nullable legacy fields' {
            Mock Invoke-ToastSql {
                $table = [System.Data.DataTable]::new()
                foreach ($column in @('TemplateId','Name','Title','Subtitle','Body','AcknowledgeButtonText')) {
                    [void]$table.Columns.Add($column)
                }
                [void]$table.Rows.Add('42', [DBNull]::Value, 'Maintenance', [DBNull]::Value, 'Body', 'OK')
                Write-Output -NoEnumerate $table
            }
            $result = @(Get-ToastMessageTemplate -ConfigPath admin.xml)
            $result.Count | Should -Be 1
            $result[0].Name | Should -Be ''
            $result[0].Subtitle | Should -Be ''
            $result[0].Body | Should -Be 'Body'
            Should -Invoke Invoke-ToastSql -Times 1 -Exactly -ParameterFilter {
                $CommandText -like '*FROM dbo.ToastMessageTemplate ORDER BY TemplateId DESC;'
            }
        }

        It 'updates only the selected template using validated parameters' {
            $result = Update-ToastMessageTemplate @template -TemplateId 42
            $result.TemplateId | Should -Be 42
            Should -Invoke Invoke-ToastSql -Times 1 -Exactly -ParameterFilter {
                $CommandText -like 'UPDATE dbo.ToastMessageTemplate*' -and
                $CommandText -like '*WHERE TemplateId = @TemplateId;*' -and
                $Parameters.TemplateId -eq 42 -and $Parameters.Name -eq "Maintenance's template" -and
                $Parameters.Body -eq "Save your work.`nRestart."
            }
        }

        It 'rejects invalid updates before connecting and reports a missing template' {
            $template.Title = ' '
            { Update-ToastMessageTemplate @template -TemplateId 42 } | Should -Throw
            Should -Invoke Invoke-ToastSql -Times 0
            $template.Title = 'Valid'
            Mock Invoke-ToastSql { Write-Output -NoEnumerate ([System.Data.DataTable]::new()) }
            { Update-ToastMessageTemplate @template -TemplateId 42 } | Should -Throw '*not found*'
        }

        It 'deletes by ID and reports a missing template' {
            (Remove-ToastMessageTemplate -ConfigPath admin.xml -TemplateId 42).TemplateId | Should -Be 42
            Should -Invoke Invoke-ToastSql -Times 1 -Exactly -ParameterFilter {
                $CommandText -like 'DELETE FROM dbo.ToastMessageTemplate*WHERE TemplateId = @TemplateId;' -and
                $Parameters.TemplateId -eq 42
            }
            Mock Invoke-ToastSql { Write-Output -NoEnumerate ([System.Data.DataTable]::new()) }
            { Remove-ToastMessageTemplate -ConfigPath admin.xml -TemplateId 42 } | Should -Throw '*not found*'
        }

        It 'rejects a missing save result and propagates SQL failures' {
            Mock Invoke-ToastSql { Write-Output -NoEnumerate ([System.Data.DataTable]::new()) }
            { Save-ToastMessageTemplate @template } | Should -Throw '*did not return*'
            @(Get-ToastMessageTemplate -ConfigPath admin.xml).Count | Should -Be 0
            Mock Invoke-ToastSql { throw 'SQL unavailable' }
            { Save-ToastMessageTemplate @template } | Should -Throw '*SQL unavailable*'
            { Get-ToastMessageTemplate -ConfigPath admin.xml } | Should -Throw '*SQL unavailable*'
        }
    }
}
