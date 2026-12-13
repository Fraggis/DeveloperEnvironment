function Write-ConfigurationSyncHeading {
    param(
        [Parameter(Mandatory)][string]$Heading,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Direction
    )

    $value = $Direction
    if ($Host.UI.SupportsVirtualTerminal -and $PSStyle.OutputRendering -ne 'PlainText') {
        $colour = switch ($Direction) {
            'ToSource' { $PSStyle.Foreground.Cyan }
            'ToDestinations' { $PSStyle.Foreground.Green }
            'All' { $PSStyle.Foreground.Magenta }
            'bidirectional' { $PSStyle.Foreground.Magenta }
        }
        if ($colour) {
            # Reset only the foreground; PSStyle.Reset would also clear other terminal styles.
            $foregroundReset = "`e[39m"
            $value = "$colour$Direction$foregroundReset"
        }
    }
    Write-Information -MessageData "${Heading}: $value" -InformationAction Continue
}

function Write-ConfigurationTreeRow {
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows, [switch]$ForceInformation)

    $labelWidth = 0
    foreach ($row in $Rows) {
        if ($row.Contains('Label') -and $null -ne $row['Label']) {
            $labelWidth = [Math]::Max($labelWidth, ([string]$row['Label']).Length)
        }
    }
    for ($index = 0; $index -lt $Rows.Count; $index++) {
        $last = $index -eq $Rows.Count - 1
        $branch = if ($last) { '└─' } else { '├─' }
        $row = $Rows[$index]
        if ($row.Contains('Text')) {
            $text = $row['Text']
        }
        elseif (-not $row.Contains('Value') -or $null -eq $row['Value']) {
            $text = $row['Label']
        }
        else {
            $label = [string]$row['Label']
            $padding = ' ' * ($labelWidth - $label.Length)
            $text = "${label}:$padding $($row['Value'])"
        }
        $message = "  $branch $text"
        if ($ForceInformation) { Write-Information -MessageData $message -InformationAction Continue }
        else { Write-Information -MessageData $message }
        if ($row.Contains('Children')) {
            $children = @($row['Children'])
            for ($childIndex = 0; $childIndex -lt $children.Count; $childIndex++) {
                $continuation = if ($last) { ' ' } else { '│' }
                $childBranch = if ($childIndex -eq $children.Count - 1) { '└─' } else { '├─' }
                $message = "  $continuation  $childBranch $($children[$childIndex])"
                if ($ForceInformation) { Write-Information -MessageData $message -InformationAction Continue }
                else { Write-Information -MessageData $message }
            }
        }
    }
}

function Write-ConfigurationFileTree {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Files,
        [switch]$ForceInformation
    )

    $rows = @(
        foreach ($group in @($Files | Group-Object Directory | Sort-Object Name)) {
            @{ Text = $group.Name; Children = @($group.Group | ForEach-Object { $_.Text }) }
        }
    )
    if ($rows.Count -eq 0) { $rows = @(@{ Text = '(none)' }) }
    Write-ConfigurationTreeRow -Rows $rows -ForceInformation:$ForceInformation
}
