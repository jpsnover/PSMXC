BeforeAll {
    . "$PSScriptRoot/Helpers.ps1"; . "$PSScriptRoot/ScreenHost.ps1"
    $prompter = Join-Path $PSScriptRoot Modules Prompter Prompter.psm1; $esc = [char]27
    # Up a line, erase it, back to its start, then: the clipboard, an 8-bit control code, a backspace, right-to-left order.
    $evil = "$esc[1A$esc[2K`rPowerShell$esc]52;c;QUJD`a$([char]0x9b)$([char]8)$([char]0x202e)"
    $flags = [Reflection.BindingFlags]'Instance,Static,Public,NonPublic'
    function New-Labelled($On, [bool] $NoPrompt) { $remoting.GetType().Assembly.GetType('Microsoft.PowerShell.Mxc.Runtime.LabelledHost').GetConstructors($flags)[0].Invoke(@($On, 'MXC Test', $NoPrompt)) }
}

Describe 'A prompt from <_>' -ForEach 'a module command', 'an entered session' {
    BeforeAll {
        $entered = $_ -eq 'an entered session'; $screen = [ScreenHost]::new(); $label = $entered ? '[MXC Test]' : '[MXC Test: Prompter]'
        if ($entered) {
            # The host is given to the engine's own remoting client, which serves the calls of an entered session.
            $work = New-Work; $policy = New-SessionPolicy; $policy.ReadWritePaths.Add($work)
            $runspace = $remoting.OpenRunspace((New-ServerRequest $policy $work), $screen)
        } else { $s = New-TestSession -Module $prompter }
        function Invoke-Prompter([string] $Command, [hashtable] $Parameters = @{}) {
            $screen.Screen.Log.Clear()
            if ($entered) {
                $ps = [powershell]::Create(); $ps.Runspace = $runspace
                try { $ps.AddCommand('Import-Module').AddParameter('Name', $prompter).AddStatement().AddCommand($Command).AddParameters($Parameters).Invoke() } finally { $ps.Dispose() }
            } else {
                $i = Start-Stage $s (New-Stage $Command $Parameters Prompter) -TestHost $screen -Label Prompter
                try { $r = @(Read-All $i 20); if ($r[-1].Data) { throw $r[-1].Data }; ($r | Where-Object Kind -eq Output).Data } finally { $i.Dispose() }
            }
        }
    }
    AfterAll { if ($entered) { $runspace.Dispose() } else { $s.Dispose() } }

    It 'by <_> shows its label, and no text can remove it' -ForEach 'ReadLine', 'ReadLineAsSecureString', 'Prompt', 'PromptForChoice', 'PromptForChoices', 'PromptForCredential', 'PromptForCredentialOptions', 'ReadKey' {
        if ($entered -and $_ -eq 'PromptForChoices') {
            # PowerShell's remoting cannot carry this call, to any computer. The user sees nothing.
            { Invoke-Prompter Invoke-Prompt @{ Kind = 'PromptForChoices'; Evil = $evil } } | Should -Throw '*decoding data*'; $screen.Screen.Log.Count | Should -Be 0; return
        }
        $answer = Invoke-Prompter Invoke-Prompt @{ Kind = $_; Evil = $evil }
        # For some prompts the engine writes a warning of its own first.
        $all = @($screen.Screen.Log); $log = @($all[([array]::LastIndexOf($all, "$esc[0m"))..($all.Count - 1)])
        $log[-1] | Should -Be '(read)'
        # Colours are reset first: hidden text would hide the label.
        $log[0] | Should -Be "$esc[0m"; $log[1] | Should -Match "^$([regex]::Escape($label)) "
        foreach ($text in $log | Select-Object -Skip 1) { $text | Should -Not -Match '[\p{Cc}\u202a-\u202e\u2066-\u2069]' }
        if ($_ -like 'Prompt*') { $log[1] | Should -Match "^$([regex]::Escape($label)) .*PowerShell$" }
        # The module still finds the answer under the name it used.
        if ($_ -eq 'Prompt') { $answer | Should -Be 'done typed' }
    }
    It 'cannot push the label off the screen with a long text' {
        $null = Invoke-Prompter Invoke-Prompt @{ Kind = 'PromptForChoice'; Evil = "x$(' ' * 5000)y" }
        ($screen.Screen.Log | Measure-Object Length -Sum).Sum | Should -BeLessThan 4000
        Invoke-Prompter Read-Many | Should -BeLike '*at most 50*'
    }
    It 'for keys shows the label once for keys on one line, and again after a new line' {
        $null = Invoke-Prompter Read-Keys @{ Between = "`nPassword:" }
        @($screen.Screen.Log -match '^\[MXC Test').Count | Should -Be 3
        $null = Invoke-Prompter Write-Everything @{ Text = 'x' }; $null = Invoke-Prompter Read-Keys @{ Between = '*' }
        @($screen.Screen.Log -match '^\[MXC Test').Count | Should -Be 1; @($screen.Screen.Log -eq '(read)').Count | Should -Be 3
    }
    It 'cannot be drawn with other output: only line breaks, tabs and colours pass' {
        $null = Invoke-Prompter Write-Everything @{ Text = "a`tb$esc[1;31mred$esc[0m$esc[2J$esc]52;c;QUJD`a$esc]0;title$esc\$([char]8)`rend`r`nnext$esc[3" }
        $want = "a`tb$esc[1;31mred$esc[0mend`r`nnext[3"; $log = @($screen.Screen.Log)
        $log.Count | Should -BeGreaterOrEqual 3; ($log -match 'red').Count | Should -BeGreaterOrEqual 3
        foreach ($text in $log -match 'red') { $text.Replace("`r`n", "`n").TrimEnd() | Should -Be $want.Replace("`r`n", "`n") }
        $log -join '' | Should -Not -Match "$esc\[2J|$esc\]|title|QUJD|$([char]8)"
    }
}

Describe 'Records of a module command' {
    It 'carry cleaned text in every message stream, and $PSStyle works' {
        $s = New-TestSession -Module $prompter
        try {
            $r = Invoke-Stage $s (New-Stage Write-Everything @{ Text = "$($PSStyle.Foreground.Green)ok$($PSStyle.Reset)$esc[2K" } Prompter)
            $want = "$($PSStyle.Foreground.Green)ok$($PSStyle.Reset)"
            foreach ($kind in 'Warning', 'Verbose', 'Debug') { "$(($r | Where-Object Kind -eq $kind).Data.Message)" | Should -Be $want -Because $kind }
            $info = @($r | Where-Object Kind -eq Information); $info.Count | Should -Be 2; $info[0].Data.MessageData | Should -Be $want; $info[1].Data.MessageData.Message | Should -Be $want
            $p = ($r | Where-Object Kind -eq Progress).Data; $p.Activity | Should -Be $want; $p.StatusDescription | Should -Be $want; $p.CurrentOperation | Should -Be $want
        }
        finally { $s.Dispose() }
    }
}

Describe 'The labelled host' {
    BeforeEach { $screen = [ScreenHost]::new(); $labelled = New-Labelled $screen $false }
    It 'holds back other output while a prompt is open' {
        $screen.Screen.Other = $labelled.UI; $labelled.UI.ReadLine() | Should -Be typed
        for ($i = 0; $i -lt 40 -and $screen.Screen.Log -notcontains 'late'; $i++) { Start-Sleep -Milliseconds 50 }
        $screen.Screen.Log | Should -Be "$esc[0m", '[MXC Test] asks for input', 'early=False', '(read)', 'late'
    }
    It 'does not take the text colour of the background' {
        $raw = $labelled.UI.RawUI; $raw.ForegroundColor = 'Red'; $screen.Screen.Raw.ForegroundColor | Should -Be Red
        $raw.BackgroundColor = 'Red'; $screen.Screen.Raw.BackgroundColor | Should -Be Black; $raw.ForegroundColor = 'Black'; $screen.Screen.Raw.ForegroundColor | Should -Be Red
    }
    It 'asks for nothing, keys included, under NoHostPrompt' {
        $quiet = New-Labelled $screen $true
        { $quiet.UI.ReadLine() } | Should -Throw '*NoHostPrompt*'; { $quiet.UI.RawUI.ReadKey('IncludeKeyDown') } | Should -Throw '*NoHostPrompt*'; $screen.Screen.Log.Count | Should -Be 0
    }
}

Describe 'An information record that a remote session shows on the host' {
    It 'loses the tag and the source of the host''s own records, and keeps the rest' {
        $screen = [ScreenHost]::new(); $r = [Management.Automation.InformationRecord]::new("a$([char]8)b", 'Microsoft.PowerShell.Mxc'); $r.Tags.AddRange([string[]]('own', "mxcState`u{200b}Backflow", 'PSHOST'))
        (New-Labelled $screen $false).UI.WriteInformation($r); $shown = $screen.Screen.LastInformation
        $shown.MessageData | Should -Be ab; $shown.Tags | Should -Be own, PSHOST; $shown.Source | Should -BeExactly ''; $shown.TimeGenerated | Should -Be $r.TimeGenerated
    }
}
