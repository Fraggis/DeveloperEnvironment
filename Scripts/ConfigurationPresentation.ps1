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

    $writeChildren = {
        param([object[]]$Children, [string]$Prefix)

        for ($childIndex = 0; $childIndex -lt $Children.Count; $childIndex++) {
            $child = $Children[$childIndex]
            $childLast = $childIndex -eq $Children.Count - 1
            $childBranch = if ($childLast) { '└─' } else { '├─' }
            $text = if ($child -is [System.Collections.IDictionary]) { $child.Text } else { $child }
            $message = "$Prefix$childBranch $text"
            if ($ForceInformation) { Write-Information -MessageData $message -InformationAction Continue }
            else { Write-Information -MessageData $message }
            if ($child -is [System.Collections.IDictionary] -and $child.Contains('Children')) {
                $continuation = if ($childLast) { '   ' } else { '│  ' }
                & $writeChildren @($child.Children) "$Prefix$continuation"
            }
        }
    }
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
            $continuation = if ($last) { ' ' } else { '│' }
            & $writeChildren @($row['Children']) "  $continuation  "
        }
    }
}

function Write-ConfigurationFileTree {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Files,
        [switch]$GroupByProject,
        [switch]$GroupByScope,
        [switch]$ForceInformation
    )

    $directoryRows = {
        param([object[]]$ProjectFiles)
        foreach ($group in @($ProjectFiles | Group-Object Directory | Sort-Object Name)) {
            @{ Text = $group.Name; Children = @($group.Group | ForEach-Object { $_.Text }) }
        }
    }
    $rows = @(if ($GroupByProject) {
        $projects = @($Files | Group-Object ProjectRoot | Sort-Object Name)
        $names = @($projects | ForEach-Object {
                [IO.Path]::GetFileName([IO.Path]::TrimEndingDirectorySeparator($_.Name))
            })
        for ($index = 0; $index -lt $projects.Count; $index++) {
            $name = $names[$index]
            if ([string]::IsNullOrEmpty($name)) { $name = $projects[$index].Name }
            if (@($names | Where-Object { $_ -eq $name }).Count -gt 1) {
                $name += " [$($index + 1)]"
            }
            Write-Verbose "Project ${name}: $($projects[$index].Name)"
            @{ Text = $name; Children = @(& $directoryRows $projects[$index].Group) }
        }
    }
    elseif ($GroupByScope) {
        foreach ($group in @($Files | Group-Object Scope | Sort-Object Name)) {
            @{ Text = $group.Name; Children = @(& $directoryRows $group.Group) }
        }
    }
    else { & $directoryRows $Files })
    if ($rows.Count -eq 0) { $rows = @(@{ Text = '(none)' }) }
    if ($GroupByProject) { $rows = @(@{ Text = 'Files (proposed):'; Children = @($rows) }) }
    Write-ConfigurationTreeRow -Rows $rows -ForceInformation:$ForceInformation
}
