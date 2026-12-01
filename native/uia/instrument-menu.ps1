# The soft-synth picker is a separate JUCE HWND. The parent menu becomes
# inaccessible while its submenu is open, so resolve one level at a time.
function Get-InstrumentMenuRows([IntPtr]$popup) {
    $element = [Windows.Automation.AutomationElement]::FromHandle($popup)
    foreach ($row in (Get-All $element)) {
        if ($row.Current.ControlType -eq [Windows.Automation.ControlType]::MenuItem -and
            $row.Current.Name -and $row.Current.Name -notmatch '^(插件布局|Plug-?in Layout)') { $row }
    }
}

function Wait-InstrumentPopup([int]$sonarPid, [IntPtr[]]$previous, [switch]$parkCursor) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        $fresh = @([InstrumentMenu]::Popups($sonarPid) | Where-Object { $_ -notin $previous })
        if ($fresh.Count -gt 1) { throw 'More than one SONAR popup opened' }
        if ($fresh.Count -eq 1) {
            if ($parkCursor) {
                # The menu opens at the pointer. Park it immediately outside
                # its edge to avoid automatically hovering into a category.
                $box = New-Object Mouse+RECT
                if ([Mouse]::GetWindowRect($fresh[0], [ref]$box) ) {
                    $x = if ($box.L -gt 30) { $box.L - 24 } else { $box.R + 24 }
                    [void][Mouse]::SetCursorPos($x, $box.T + 10)
                }
            }
            return $fresh[0]
        }
        Start-Sleep -Milliseconds 15
    } while ($timer.ElapsedMilliseconds -lt 2500)
    throw 'The SONAR soft-synth picker did not open'
}

function Test-InstrumentDocument([IntPtr]$frame, [IntPtr]$document, [string]$name) {
    return $document -ne [IntPtr]::Zero -and
        [InstrumentMenu]::ActiveDocument($frame) -eq $document -and
        [InstrumentMenu]::Caption($document).TrimEnd('*') -ceq $name
}

function Get-InstrumentTracks($root) {
    $tracks = @{}
    foreach ($element in (Get-All $root)) {
        $current = $element.Current
        if ($current.Name -notmatch '^(.*) on Track (\d+)$') { continue }
        $label = $Matches[1]
        $number = [int]$Matches[2]
        if (-not $tracks.ContainsKey($number)) {
            $tracks[$number] = @{ number = $number; name = ''; synth = $false; midi = $false }
        }
        if ($current.AutomationId -eq '100596' -and $current.ControlType -eq [Windows.Automation.ControlType]::Custom) {
            $tracks[$number].name = $label
        }
        if ($current.AutomationId -eq '100605' -and $label -match '^(冻结软音源|Freeze (Soft )?Synth)$') {
            $tracks[$number].synth = $true
        }
        if ($current.AutomationId -eq '100614' -and $label -match '^(MIDI 通道|MIDI Channel)$') {
            $tracks[$number].midi = $true
        }
    }
    return $tracks
}

function Invoke-InstrumentMenu($root, $request) {
    $frame = [IntPtr]$root.Current.NativeWindowHandle
    $sonarPid = $root.Current.ProcessId
    $doc = [InstrumentMenu]::ActiveDocument($frame)
    $name = [string]$request.project
    if ($root.Current.ClassName -ne 'Sonar' -or -not (Test-InstrumentDocument $frame $doc $name)) {
        throw 'The expected project is not the active SONAR document'
    }
    if ([InstrumentMenu]::IsIconic($frame) -or -not [InstrumentMenu]::IsWindowEnabled($frame) -or
        @([InstrumentMenu]::Dialogs($frame)).Count) {
        throw 'Restore SONAR and resolve its open dialog before using the instrument picker'
    }
    if ([Mouse]::GetForegroundWindow() -ne $frame) { [void][Mouse]::SetForegroundWindow($frame) }
    if ([Mouse]::GetForegroundWindow() -ne $frame) {
        throw 'Bring the SONAR project to the foreground before using the instrument picker'
    }

    $mutex = New-Object Threading.Mutex($false, "Local\CakewalkMcp-InstrumentMenu-$sonarPid")
    $locked = $false
    $opened = New-Object 'System.Collections.Generic.List[System.IntPtr]'
    $submitted = $false
    try {
        try { $locked = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] {
            $locked = $true
            throw 'A previous instrument request was interrupted. Inspect the active project before continuing.'
        }
        if (-not $locked) { throw 'Another instrument request is in progress' }
        $previous = @([InstrumentMenu]::Popups($sonarPid))
        foreach ($popup in $previous) {
            if (@(Get-InstrumentMenuRows $popup).Count) { throw 'Close the existing SONAR menu before continuing' }
        }
        $before = if ($request.insert) { Get-InstrumentTracks $root } else { @{} }
        if (-not (Test-InstrumentDocument $frame $doc $name) -or
            -not [InstrumentMenu]::IsWindowEnabled($frame) -or [Mouse]::GetForegroundWindow() -ne $frame) {
            throw 'The active project or focus changed before opening the picker'
        }
        [void][Mouse]::SetProcessDPIAware()
        if (-not [InstrumentMenu]::Open($frame)) { throw 'Could not open the SONAR soft-synth picker' }
        $popup = Wait-InstrumentPopup $sonarPid $previous -parkCursor
        $opened.Add($popup)
        $path = @($request.path)
        for ($i = 0; $i -le $path.Count; $i++) {
            $rows = @(Get-InstrumentMenuRows $popup)
            if (-not $rows.Count) { throw 'The live soft-synth picker did not expose menu items' }
            if ($i -eq $path.Count) {
                return @{ ok = $true; project = $name; path = $path; entries = @(foreach ($row in $rows) {
                    @{ name = $row.Current.Name; enabled = $row.Current.IsEnabled
                       folder = [bool]$row.GetCurrentPropertyValue([Windows.Automation.AutomationElement]::IsExpandCollapsePatternAvailableProperty) }
                }) }
            }
            $part = [string]$path[$i]
            $hits = @($rows | Where-Object { [string]::Equals($_.Current.Name, $part, [StringComparison]::Ordinal) })
            if ($hits.Count -ne 1 -or -not $hits[0].Current.IsEnabled) {
                throw "Expected one enabled menu entry named '$part'; found $($hits.Count). Use cw_list_instruments to inspect the exact path."
            }
            $row = $hits[0]
            $folder = $row.GetCurrentPropertyValue([Windows.Automation.AutomationElement]::IsExpandCollapsePatternAvailableProperty)
            if (-not (Test-InstrumentDocument $frame $doc $name) -or -not [InstrumentMenu]::IsWindowEnabled($frame) -or [Mouse]::PidOf([Mouse]::GetForegroundWindow()) -ne $sonarPid) {
                throw 'The active document changed while traversing the picker'
            }
            if ($request.insert -and $i -eq $path.Count - 1) {
                if ($folder) { throw "'$part' is a category. Include the instrument name as the final path component." }
                $submitted = $true
                $row.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
                break
            }
            if (-not $folder) { throw "'$part' is not an instrument category" }
            $previous = @([InstrumentMenu]::Popups($sonarPid))
            $row.GetCurrentPattern([Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
            $popup = Wait-InstrumentPopup $sonarPid $previous
            $opened.Add($popup)
        }

        $timer = [Diagnostics.Stopwatch]::StartNew()
        $confirmed = $false
        do {
            if (-not (Test-InstrumentDocument $frame $doc $name)) { throw 'The active document changed after instrument selection' }
            $dialogs = @([InstrumentMenu]::Dialogs($frame))
            if ($dialogs.Count) {
                if ($confirmed -or $dialogs.Count -ne 1 -or
                    [InstrumentMenu]::Caption($dialogs[0]) -notmatch '^(插入软音源选项|Insert Soft Synth Options)$') {
                    throw 'SONAR displayed an unexpected dialog after instrument selection'
                }
                $dialog = [Windows.Automation.AutomationElement]::FromHandle($dialogs[0])
                $controls = Get-All $dialog
                $simple = @($controls | Where-Object { $_.Current.AutomationId -eq '2740' -and
                    $_.Current.ControlType -eq [Windows.Automation.ControlType]::CheckBox })
                $button = @($controls | Where-Object { $_.Current.AutomationId -eq '1' -and
                    $_.Current.ControlType -eq [Windows.Automation.ControlType]::Button })
                if ($simple.Count -ne 1 -or $button.Count -ne 1 -or -not $button[0].Current.IsEnabled) {
                    throw 'The expected Single Instrument Track / OK controls could not be identified'
                }
                $toggle = $simple[0].GetCurrentPattern([Windows.Automation.TogglePattern]::Pattern)
                if ($toggle.Current.ToggleState -ne [Windows.Automation.ToggleState]::On) { $toggle.Toggle() }
                if ($toggle.Current.ToggleState -ne [Windows.Automation.ToggleState]::On -or
                    -not (Test-InstrumentDocument $frame $doc $name) -or
                    [InstrumentMenu]::Caption($dialogs[0]) -notmatch '^(插入软音源选项|Insert Soft Synth Options)$') {
                    throw 'Could not verify the single-instrument-track option and target document'
                }
                $confirmed = $true
                $button[0].GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
                Start-Sleep -Milliseconds 350
                continue
            }
            $after = Get-InstrumentTracks $root
            $added = @($after.Values | Where-Object { -not $before.ContainsKey($_.number) })
            $missing = @($before.Keys | Where-Object { -not $after.ContainsKey($_) })
            $expected = '^' + [regex]::Escape($part) + '(?: \d+)?$'
            if ($added.Count -eq 1 -and $missing.Count -eq 0 -and $added[0].synth -and
                $added[0].midi -and $added[0].name -match $expected -and
                (Test-InstrumentDocument $frame $doc $name)) {
                return @{ ok = $true; verified = $true; project = $name; plugin = $part; track = $added[0] }
            }
            Start-Sleep -Milliseconds 300
        } while ($timer.ElapsedMilliseconds -lt 8500)
        throw 'Could not read back a single new MIDI-capable synth track with the requested instrument name'
    } catch {
        if (-not $submitted) { throw }
        return @{ ok = $true; verified = $false; project = $name; plugin = $part
                  warning = $_.Exception.Message
                  hint = 'Inspect the current track, Synth Rack and any dialog before issuing another insert.' }
    } finally {
        if (-not $submitted) {
            for ($i = $opened.Count - 1; $i -ge 0; $i--) {
                $popup = $opened[$i]
                if ($popup -in @([InstrumentMenu]::Popups($sonarPid))) { [InstrumentMenu]::Dismiss($popup) }
            }
        }
        if ($locked) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}
