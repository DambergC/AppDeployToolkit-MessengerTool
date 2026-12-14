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
    foreach ($field in @(
        @{ Name = 'Title'; Value = $Title; Limit = 200; Required = $true }
        @{ Name = 'Subtitle'; Value = $Subtitle; Limit = 200; Required = $false }
        @{ Name = 'Body'; Value = $Body; Limit = 4000; Required = $true }
    )) {
        if ($field.Required -and [string]::IsNullOrWhiteSpace($field.Value)) {
            throw "$($field.Name) is required."
        }
        if ($field.Value.Length -gt $field.Limit) {
            throw "$($field.Name) must be $($field.Limit) characters or fewer."
        }
    }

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
    if ($RepeatEnabled) {
        $repeatInput = @{ RepeatCount = ConvertFrom-ToastFormInteger -Value $RepeatCount -FieldName 'Repeat count' }
        $repeatInput["RepeatInterval$RepeatUnit"] = ConvertFrom-ToastFormInteger -Value $RepeatInterval -FieldName 'Repeat interval'
        $repeat = Resolve-ToastRepeatSettings @repeatInput
        $parameters.RepeatIntervalSeconds = $repeat.RepeatIntervalSeconds
        $parameters.RepeatCount = $repeat.RepeatCount
    }
    return $parameters
}

Export-ModuleMember -Function ConvertFrom-ToastMessageForm
