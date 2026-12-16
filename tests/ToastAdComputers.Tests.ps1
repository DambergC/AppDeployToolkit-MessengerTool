BeforeDiscovery {
    Import-Module (Join-Path $PSScriptRoot '../src/Module/ToastAdComputers.psm1') -Force
}

Describe 'AD computer import' {
    InModuleScope ToastAdComputers {
        BeforeAll {
            function Get-ADGroup { param($Identity, $LDAPFilter, $ResultSetSize, $SearchBase) }
            function Get-ADGroupMember { param($Identity, [switch]$Recursive) }
            function Get-ADComputer { param($Filter, $SearchBase) }
        }
        BeforeEach {
            Mock Import-Module {}
            Mock Get-ADGroup { [pscustomobject]@{ Name = 'Pilot'; DistinguishedName = 'CN=Pilot,DC=test' } }
            Mock Get-ADGroupMember {
                [pscustomobject]@{ ObjectClass = 'user'; Name = 'ExcludedUser' }
                [pscustomobject]@{ ObjectClass = 'computer'; Name = 'PC&1' }
                [pscustomobject]@{ ObjectClass = 'computer'; Name = 'PC&1' }
            }
            Mock Get-ADComputer {
                [pscustomobject]@{ Name = 'PC&1' }
                [pscustomobject]@{ Name = 'PC&1' }
            }
            Mock Import-ToastConfig { @{ CommandTimeoutSeconds = 15 } }
            Mock Get-ToastConnectionString { 'test' }
            Mock Get-ToastSqlCredential { $null }
            Mock Invoke-ToastSql {
                $table = [System.Data.DataTable]::new()
                [void]$table.Columns.Add('ComputerCount', [int])
                [void]$table.Rows.Add(1)
                Write-Output -NoEnumerate $table
            }
        }

        It 'finds groups using the supplied name and a bounded query' {
            @(Find-ToastADGroup -Name 'Pilot').Count | Should -Be 1
            Should -Invoke Get-ADGroup -Times 1 -Exactly -ParameterFilter {
                $LDAPFilter -eq '(name=*Pilot*)' -and $ResultSetSize -eq 200
            }
        }

        It 'limits group searches to the configured OU and propagates AD errors' {
            @(Find-ToastADGroup -Name 'Pilot' -SearchBase ' OU=Groups,DC=test ').Count | Should -Be 1
            Should -Invoke Get-ADGroup -Times 1 -Exactly -ParameterFilter {
                $LDAPFilter -eq '(name=*Pilot*)' -and $ResultSetSize -eq 200 -and $SearchBase -eq 'OU=Groups,DC=test'
            }
            Mock Get-ADGroup { throw 'Invalid search base' }
            { Find-ToastADGroup -SearchBase 'OU=Missing,DC=test' } | Should -Throw '*Invalid search base*'
        }

        It 'omits the search base when no OU is configured' {
            Mock Get-ADGroup {
                if ($PSBoundParameters.ContainsKey('SearchBase')) { throw 'Unexpected search base' }
                [pscustomobject]@{ Name = 'Pilot'; DistinguishedName = 'CN=Pilot,DC=test' }
            }
            Find-ToastADGroup -SearchBase ' ' | Out-Null
            Should -Invoke Get-ADGroup -Times 1 -Exactly -ParameterFilter { $LDAPFilter -eq '(name=*)' }
        }

        It 'escapes LDAP filter metacharacters in group names' {
            Find-ToastADGroup -Name (" A*()\B" + [char]0 + "C ") | Out-Null
            Should -Invoke Get-ADGroup -Times 1 -Exactly -ParameterFilter {
                $LDAPFilter -eq '(name=*A\2a\28\29\5cB\00C*)'
            }
        }

        It 'imports recursive computers with escaped XML into the specified SQL group' {
            $result = Import-ToastADComputers -ConfigPath admin.xml -GroupName ' IT ' -SearchBase 'CN=Pilot,DC=test'
            $result.GroupName | Should -Be 'IT'
            $result.ComputerCount | Should -Be 1
            Should -Invoke Get-ADGroupMember -Times 1 -Exactly -ParameterFilter { $Recursive -and $Identity -eq 'CN=Pilot,DC=test' }
            Should -Invoke Get-ADComputer -Times 0
            Should -Invoke Invoke-ToastSql -Times 1 -Exactly -ParameterFilter {
                $CommandText -eq 'EXEC dbo.usp_ImportToastComputers @GroupName, @Computers;' -and
                $Parameters.GroupName -eq 'IT' -and $Parameters.Computers -eq '<computers><computer name="PC&amp;1" /></computers>'
            }
        }

        It 'imports an OU search using the supplied AD filter' {
            $result = Import-ToastADComputers -ConfigPath admin.xml -GroupName IT -Mode Search `
                -SearchBase ' OU=Computers,DC=test ' -Filter "OperatingSystem -like 'Windows*'"
            $result.ComputerCount | Should -Be 1
            Should -Invoke Get-ADComputer -Times 1 -Exactly -ParameterFilter {
                $SearchBase -eq 'OU=Computers,DC=test' -and $Filter -eq "OperatingSystem -like 'Windows*'"
            }
            Should -Invoke Get-ADGroupMember -Times 0
            Should -Invoke Invoke-ToastSql -Times 1 -Exactly -ParameterFilter {
                $Parameters.GroupName -eq 'IT' -and $Parameters.Computers -eq '<computers><computer name="PC&amp;1" /></computers>'
            }
        }

        It 'searches the default domain with the default filter when no base is supplied' {
            Mock Get-ADComputer {
                if ($PSBoundParameters.ContainsKey('SearchBase')) { throw 'Unexpected search base' }
                [pscustomobject]@{ Name = 'PC01' }
            }
            Import-ToastADComputers -ConfigPath admin.xml -GroupName IT -Mode Search -SearchBase ' ' | Out-Null
            Should -Invoke Get-ADComputer -Times 1 -Exactly -ParameterFilter { $Filter -eq '*' }
        }

        It 'rejects invalid group options and blank search filters without writing to SQL' {
            { Import-ToastADComputers -ConfigPath admin.xml -GroupName IT } | Should -Throw '*Select an AD group*'
            { Import-ToastADComputers -ConfigPath admin.xml -GroupName IT -SearchBase 'CN=Pilot,DC=test' -Filter 'Name -like "*"' } | Should -Throw '*filter cannot be used*'
            { Import-ToastADComputers -ConfigPath admin.xml -GroupName IT -Mode Search -Filter ' ' } | Should -Throw '*filter*'
            Should -Invoke Invoke-ToastSql -Times 0
        }

        It 'does not modify SQL when a computer search is empty, fails, or contains an invalid name' {
            Mock Get-ADComputer {}
            { Import-ToastADComputers -ConfigPath admin.xml -GroupName IT -Mode Search } | Should -Throw '*no computers*'
            Mock Get-ADComputer { throw 'Invalid filter or search base' }
            { Import-ToastADComputers -ConfigPath admin.xml -GroupName IT -Mode Search } | Should -Throw '*Invalid filter or search base*'
            Mock Get-ADComputer { [pscustomobject]@{ Name = ' ' } }
            { Import-ToastADComputers -ConfigPath admin.xml -GroupName IT -Mode Search } | Should -Throw '*invalid name*'
            Should -Invoke Invoke-ToastSql -Times 0
        }

        It 'does not modify SQL when AD returns no computers or fails' {
            Mock Get-ADGroupMember { [pscustomobject]@{ ObjectClass = 'user'; Name = 'User' } }
            { Import-ToastADComputers -ConfigPath admin.xml -GroupName IT -SearchBase 'CN=Pilot,DC=test' } | Should -Throw '*no computers*'
            Mock Get-ADGroupMember { throw 'AD unavailable' }
            { Import-ToastADComputers -ConfigPath admin.xml -GroupName IT -SearchBase 'CN=Pilot,DC=test' } | Should -Throw '*AD unavailable*'
            Should -Invoke Invoke-ToastSql -Times 0
        }

        It 'rejects invalid computer names before writing to SQL' {
            Mock Get-ADGroupMember {
                [pscustomobject]@{ ObjectClass = 'computer'; Name = ' ' }
            }
            { Import-ToastADComputers -ConfigPath admin.xml -GroupName IT -SearchBase 'CN=Pilot,DC=test' } | Should -Throw '*invalid name*'
            Should -Invoke Invoke-ToastSql -Times 0
        }

        It 'propagates SQL errors' {
            Mock Invoke-ToastSql { throw 'SQL unavailable' }
            { Import-ToastADComputers -ConfigPath admin.xml -GroupName IT -SearchBase 'CN=Pilot,DC=test' } | Should -Throw '*SQL unavailable*'
        }

        It 'lists all saved computers for exactly one SQL group without accessing AD' {
            Mock Invoke-ToastSql {
                $table = [System.Data.DataTable]::new()
                [void]$table.Columns.Add('ComputerName', [string])
                [void]$table.Columns.Add('IsActive', [bool])
                foreach ($index in 1..250) {
                    [void]$table.Rows.Add("PC$index", ($index -ne 1))
                }
                Write-Output -NoEnumerate $table
            }
            $rows = @(Get-ToastGroupComputer -ConfigPath admin.xml -GroupName " Pilot'_% ")
            $rows.Count | Should -Be 250
            $rows[0].IsActive | Should -BeFalse
            Should -Invoke Invoke-ToastSql -Times 1 -Exactly -ParameterFilter {
                $Parameters.GroupName -eq "Pilot'_%" -and $CommandText -match 'g.GroupName = @GroupName' -and
                $CommandText -notmatch 'TOP|LIKE|IsActive\s*=' -and $CommandText -match 'ORDER BY c.ComputerName'
            }
            Should -Invoke Import-Module -Times 0
            Should -Invoke Get-ADGroup -Times 0
            Should -Invoke Get-ADComputer -Times 0
        }

        It 'reports no rows for an empty group and propagates lookup errors' {
            Mock Invoke-ToastSql { Write-Output -NoEnumerate ([System.Data.DataTable]::new()) }
            @(Get-ToastGroupComputer -ConfigPath admin.xml -GroupName IT).Count | Should -Be 0
            Mock Invoke-ToastSql { throw 'SQL unavailable' }
            { Get-ToastGroupComputer -ConfigPath admin.xml -GroupName IT } | Should -Throw '*SQL unavailable*'
        }

        It 'rejects a blank lookup group before SQL' {
            { Get-ToastGroupComputer -ConfigPath admin.xml -GroupName ' ' } | Should -Throw '*group name*'
            Should -Invoke Invoke-ToastSql -Times 0
        }

        It 'lists active and inactive SQL groups without accessing AD' {
            Mock Invoke-ToastSql {
                $table = [System.Data.DataTable]::new()
                [void]$table.Columns.Add('GroupId', [int])
                [void]$table.Columns.Add('GroupName', [string])
                [void]$table.Columns.Add('IsActive', [bool])
                [void]$table.Rows.Add(42, 'Pilot', $false)
                Write-Output -NoEnumerate $table
            }
            $groups = @(Get-ToastSqlGroup -ConfigPath admin.xml)
            $groups.Count | Should -Be 1
            $groups[0].IsActive | Should -BeFalse
            Should -Invoke Invoke-ToastSql -Times 1 -Exactly -ParameterFilter {
                $CommandText -eq 'SELECT GroupId, GroupName, IsActive FROM dbo.ToastGroup ORDER BY GroupName;'
            }
            Should -Invoke Import-Module -Times 0
        }

        It 'deletes a SQL group by ID and propagates errors' {
            Mock Invoke-ToastSql {
                $table = [System.Data.DataTable]::new()
                [void]$table.Columns.Add('GroupId', [int])
                [void]$table.Rows.Add(42)
                Write-Output -NoEnumerate $table
            }
            (Remove-ToastSqlGroup -ConfigPath admin.xml -GroupId 42).GroupId | Should -Be 42
            Should -Invoke Invoke-ToastSql -Times 1 -Exactly -ParameterFilter {
                $CommandText -eq 'EXEC dbo.usp_DeleteToastGroup @GroupId;' -and $Parameters.GroupId -eq 42
            }
            Mock Invoke-ToastSql { throw 'Group is referenced' }
            { Remove-ToastSqlGroup -ConfigPath admin.xml -GroupId 42 } | Should -Throw '*referenced*'
            Mock Invoke-ToastSql { Write-Output -NoEnumerate ([System.Data.DataTable]::new()) }
            { Remove-ToastSqlGroup -ConfigPath admin.xml -GroupId 42 } | Should -Throw '*did not return*'
        }
    }
}
