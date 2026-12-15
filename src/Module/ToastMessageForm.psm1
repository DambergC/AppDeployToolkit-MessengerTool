Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'ToastSql.psm1')

function ConvertFrom-ToastFormInteger {
    param([string]$Value, [string]$FieldName)

    $number = 0
    if (-not [int]::TryParse($Value.Trim(), [Globalization.NumberStyles]::None,
            [cultureinfo]::InvariantCulture, [ref]$number) -or $number -le 0) {
        throw "$FieldName must be a positive whole number no greater than $([int]::MaxValue)."
    }
    return $number
}

function ConvertFrom-ToastMessageForm {
    <#
    .SYNOPSIS
    Validates composer input without connecting to SQL and builds sender parameters.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][string]$ConfigPath,
        [Parameter(Mandatory)][string]$GroupName,
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Body,
        [string]$Subtitle,
        [string]$AcknowledgeButtonText,
        [ValidateSet('Duration','Timestamp')][string]$ExpiryMode = 'Duration',
        [string]$ActiveDuration,
        [string]$DurationUnit,
        [string]$ExpiresUtc,
        [AllowNull()]$PublishUtc,
        [switch]$RepeatEnabled,
        [string]$RepeatInterval,
        [ValidateSet('Seconds','Minutes')][string]$RepeatUnit = 'Minutes',
        [string]$RepeatCount,
        [bool]$CheckSqlPort = $true
    )

    $resolvedConfig = Get-Item -LiteralPath $ConfigPath -ErrorAction Stop
    if ($resolvedConfig.PSIsContainer -or $resolvedConfig.Extension -notin @('.psd1', '.xml')) {
        throw 'Select an administrator configuration .psd1 or GUI configuration .xml file.'
    }

    $group = $GroupName.Trim()
    if ([string]::IsNullOrWhiteSpace($group) -or $group.Length -gt 128) {
        throw 'Group name must contain 1-128 characters.'
    }
    Assert-ToastFormContent -Title $Title -Subtitle $Subtitle -Body $Body

    $parameters = @{
        ConfigPath = $resolvedConfig.FullName
        GroupName = $group
        Title = $Title
        Subtitle = $Subtitle
        Body = $Body
        AcknowledgeButtonText = Resolve-ToastAcknowledgeButtonText -AcknowledgeButtonText $AcknowledgeButtonText
        CheckSqlPort = $CheckSqlPort
    }
    if ($ExpiryMode -eq 'Timestamp') {
        $expiry = Resolve-ToastExpirySettings -ExpiresUtc $ExpiresUtc
        $parameters.ExpiresUtc = $expiry.ExpiresUtc
    }
    else {
        $duration = ConvertFrom-ToastFormInteger -Value $ActiveDuration -FieldName 'Active duration'
        $expiry = Resolve-ToastExpirySettings -ActiveDuration $duration -DurationUnit $DurationUnit
        $parameters.ActiveDuration = $expiry.ActiveDuration
        $parameters.DurationUnit = $expiry.DurationUnit
    }
    if ($null -ne $PublishUtc) {
        $publish = (Resolve-ToastExpirySettings -ExpiresUtc $PublishUtc).ExpiresUtc
        if ($parameters.ContainsKey('ExpiresUtc') -and $parameters.ExpiresUtc -le $publish) {
            throw 'Expiry must be after the scheduled publication time.'
        }
        $parameters.PublishUtc = $publish
    }
    if ($RepeatEnabled) {
        $repeatInput = @{ RepeatCount = ConvertFrom-ToastFormInteger -Value $RepeatCount -FieldName 'Repeat count' }
        $repeatInput["RepeatInterval$RepeatUnit"] = ConvertFrom-ToastFormInteger -Value $RepeatInterval -FieldName 'Repeat interval'
        $repeat = Resolve-ToastRepeatSettings @repeatInput
        $parameters.RepeatIntervalSeconds = $repeat.RepeatIntervalSeconds
        $parameters.RepeatCount = $repeat.RepeatCount
    }
    return $parameters
}

function Assert-ToastFormContent {
    param([string]$Title, [string]$Subtitle, [string]$Body)

    foreach ($field in @(
        @{ Name = 'Title'; Value = $Title; Limit = 50; Required = $true }
        @{ Name = 'Subtitle'; Value = $Subtitle; Limit = 50; Required = $false }
        @{ Name = 'Body'; Value = $Body; Limit = 400; Required = $true }
    )) {
        if ($field.Required -and [string]::IsNullOrWhiteSpace($field.Value)) {
            throw "$($field.Name) is required."
        }
        if ($field.Value.Length -gt $field.Limit) {
            throw "$($field.Name) must be $($field.Limit) characters or fewer."
        }
    }
}

function ConvertFrom-ToastTemplateForm {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Body,
        [string]$Subtitle,
        [string]$AcknowledgeButtonText
    )

    $name = $Name.Trim()
    if ([string]::IsNullOrWhiteSpace($name) -or $name.Length -gt 200) {
        throw 'Template name must contain 1-200 characters.'
    }
    Assert-ToastFormContent -Title $Title -Subtitle $Subtitle -Body $Body
    return @{
        Name = $name
        Title = $Title
        Subtitle = $Subtitle
        Body = $Body
        AcknowledgeButtonText = Resolve-ToastAcknowledgeButtonText -AcknowledgeButtonText $AcknowledgeButtonText
    }
}

function ConvertFrom-ToastExpirySelection {
    [CmdletBinding()]
    param(
        [AllowNull()][Nullable[datetime]]$Date,
        [string]$Hour,
        [string]$Minute
    )

    if ($null -eq $Date) { throw 'Select an expiry date (UTC).' }
    $hours = 0
    $minutes = 0
    if (-not [int]::TryParse($Hour, [ref]$hours) -or $hours -lt 0 -or $hours -gt 23 -or
        -not [int]::TryParse($Minute, [ref]$minutes) -or $minutes -lt 0 -or $minutes -gt 59) {
        throw 'Select an expiry time from 00:00 to 23:59 (UTC).'
    }
    $timestamp = [datetime]::SpecifyKind($Date.Date, [DateTimeKind]::Utc).AddHours($hours).AddMinutes($minutes)
    return (Resolve-ToastExpirySettings -ExpiresUtc $timestamp).ExpiresUtc
}

function ConvertFrom-ToastPublishSelection {
    [CmdletBinding()]
    param([AllowNull()][Nullable[datetime]]$Date, [string]$Hour, [string]$Minute)

    if ($null -eq $Date) { throw 'Select a publication date (UTC).' }
    $hours = 0
    $minutes = 0
    if (-not [int]::TryParse($Hour, [ref]$hours) -or $hours -lt 0 -or $hours -gt 23 -or
        -not [int]::TryParse($Minute, [ref]$minutes) -or $minutes -lt 0 -or $minutes -gt 59) {
        throw 'Select a publication time from 00:00 to 23:59 (UTC).'
    }
    $timestamp = [datetime]::SpecifyKind($Date.Date, [DateTimeKind]::Utc).AddHours($hours).AddMinutes($minutes)
    if ($timestamp -le [datetime]::UtcNow) { throw 'Publication time must be in the future.' }
    return $timestamp
}

Export-ModuleMember -Function ConvertFrom-ToastMessageForm, ConvertFrom-ToastTemplateForm, ConvertFrom-ToastExpirySelection, ConvertFrom-ToastPublishSelection
