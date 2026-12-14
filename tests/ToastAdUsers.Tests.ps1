BeforeDiscovery {
    Import-Module (Join-Path $PSScriptRoot '../src/Module/ToastAdUsers.psm1') -Force
}

Describe 'AD user import' {
    InModuleScope ToastAdUsers {
        BeforeAll {
            function Get-ADGroup { param($Identity, $LDAPFilter, $ResultSetSize, $SearchBase) }
            function Get-ADGroupMember { param($Identity, [switch]$Recursive) }
        }
        BeforeEach {
            Mock Import-Module {}
            Mock Get-ADGroup { [pscustomobject]@{ Name = 'Pilot'; DistinguishedName = 'CN=Pilot,DC=test' } }
            Mock Get-ADGroupMember {
                [pscustomobject]@{ ObjectClass = 'user'; SID = [pscustomobject]@{ Value = 'S-1-5-21-1' }; SamAccountName = 'a&b'; DistinguishedName = 'CN=A&B,DC=test' }
                [pscustomobject]@{ ObjectClass = 'computer'; SID = [pscustomobject]@{ Value = 'S-1-5-21-2' } }
            }
            Mock Import-ToastConfig { @{ CommandTimeoutSeconds = 15 } }
            Mock Get-ToastConnectionString { 'test' }
            Mock Get-ToastSqlCredential { $null }
            Mock Invoke-ToastSql {
                $table = [System.Data.DataTable]::new()
                [void]$table.Columns.Add('UserCount', [int])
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

        It 'imports recursive users with escaped XML into the specified SQL group' {
            $result = Import-ToastADUsers -ConfigPath admin.xml -GroupName ' IT ' -SearchBase 'CN=Pilot,DC=test'
            $result.GroupName | Should -Be 'IT'
            $result.UserCount | Should -Be 1
            Should -Invoke Get-ADGroupMember -Times 1 -Exactly -ParameterFilter { $Recursive -and $Identity -eq 'CN=Pilot,DC=test' }
            Should -Invoke Invoke-ToastSql -Times 1 -Exactly -ParameterFilter {
                $CommandText -eq 'EXEC dbo.usp_ImportToastUsers @GroupName, @Users;' -and
                $Parameters.GroupName -eq 'IT' -and $Parameters.Users -match 'a&amp;b' -and
                $Parameters.Users -notmatch 'S-1-5-21-2'
            }
        }

        It 'does not modify SQL when AD returns no users or fails' {
            Mock Get-ADGroupMember {}
            { Import-ToastADUsers -ConfigPath admin.xml -GroupName IT -SearchBase 'CN=Pilot,DC=test' } | Should -Throw '*no users*'
            Mock Get-ADGroupMember { throw 'AD unavailable' }
            { Import-ToastADUsers -ConfigPath admin.xml -GroupName IT -SearchBase 'CN=Pilot,DC=test' } | Should -Throw '*AD unavailable*'
            Should -Invoke Invoke-ToastSql -Times 0
        }

        It 'rejects invalid users before writing to SQL' {
            Mock Get-ADGroupMember {
                [pscustomobject]@{ ObjectClass = 'user'; SID = [pscustomobject]@{ Value = '' }; SamAccountName = 'user'; DistinguishedName = 'CN=User,DC=test' }
            }
            { Import-ToastADUsers -ConfigPath admin.xml -GroupName IT -SearchBase 'CN=Pilot,DC=test' } | Should -Throw '*invalid SID*'
            Should -Invoke Invoke-ToastSql -Times 0
        }

        It 'propagates SQL errors' {
            Mock Invoke-ToastSql { throw 'SQL unavailable' }
            { Import-ToastADUsers -ConfigPath admin.xml -GroupName IT -SearchBase 'CN=Pilot,DC=test' } | Should -Throw '*SQL unavailable*'
        }
    }
}
