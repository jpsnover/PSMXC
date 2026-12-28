# Mechanical enforcement of docs/error-messages.md. Scans shipped C# under src/** for the unambiguous
# structural rules; the content rules (the four parts, actionable next steps) are a /code-review job.
#
# Windows-only: the Linux test copy (tools/Test-Linux.ps1) ships only tools, tests and src/*/tests, not the
# component *.cs, so there is no source tree to scan there. The rules are OS-independent, so Windows covers them.

Describe 'Error messages follow docs/error-messages.md (shipped src/**)' -Skip:(-not $IsWindows) {

    BeforeAll {
        $repoRoot = Split-Path -Parent $PSScriptRoot
        $sourceFiles = if (Test-Path (Join-Path $repoRoot 'src')) {
            Get-ChildItem -Path (Join-Path $repoRoot 'src') -Recurse -Filter *.cs -File |
                Where-Object { $_.FullName -notmatch '[\\/](tests|bin|obj)[\\/]' }
        } else { @() }

        function Get-SourceViolations {
            param([scriptblock] $Test)
            $hits = foreach ($file in $sourceFiles) {
                $rel = $file.FullName.Substring($repoRoot.Length + 1) -replace '\\', '/'
                $lines = [System.IO.File]::ReadAllLines($file.FullName)
                for ($i = 0; $i -lt $lines.Count; $i++) {
                    if (& $Test $lines[$i] $i $lines) { "{0}:{1}  {2}" -f $rel, ($i + 1), $lines[$i].Trim() }
                }
            }
            @($hits)
        }
    }

    It 'the scan found the source tree' {
        $sourceFiles.Count | Should -BeGreaterThan 0 -Because 'the Windows gate runs in-place with the full src tree'
    }

    It 'throws no bare base-type exception (throw new Exception/ApplicationException/SystemException)' {
        $bad = Get-SourceViolations {
            param($line) $line -match 'throw\s+new\s+(Exception|ApplicationException|SystemException)\s*\('
        }
        $bad | Should -BeNullOrEmpty -Because "a bare base exception has no ErrorId and no structure; throw MxcException or a specific type (docs/error-messages.md):`n$($bad -join "`n")"
    }

    It 'has no silent (uncommented) empty catch block' {
        # An empty catch body is allowed only when it carries a comment saying why the swallow is safe,
        # on the catch line itself or inside the braces. A narrow type alone is not enough: say why.
        $bad = Get-SourceViolations {
            param($line, $idx, $all)
            if ($line -notmatch 'catch\s*(\([^)]*\))?\s*\{\s*\}?\s*(//.*)?$') { return $false }
            # Reconstruct the catch statement up to its closing brace to inspect the body + trailing comment.
            $window = $line
            $j = $idx
            while ($window -notmatch '\}' -and $j -lt $all.Count - 1) { $j++; $window += "`n" + $all[$j] }
            if ($window -notmatch 'catch\s*(\([^)]*\))?\s*\{\s*\}') { return $false }  # non-empty body
            # Violation when the catch statement (line + body + trailing text) carries no comment.
            $trailing = if ($j -lt $all.Count) { $all[$j] } else { '' }
            return ($window -notmatch '//') -and ($trailing -notmatch '//')
        }
        $bad | Should -BeNullOrEmpty -Because "an empty catch must say why the swallow is safe, or log a WARN / handle the error (docs/error-messages.md):`n$($bad -join "`n")"
    }

    It 'puts no hard-coded credential in a message or log string' {
        $bad = Get-SourceViolations {
            param($line)
            # A string literal that assigns a credential-looking value inline.
            $line -match '"[^"]*\b(password|passwd|api[_-]?key|secret|bearer)\b\s*[:=]\s*[^"\s$]'
        }
        $bad | Should -BeNullOrEmpty -Because "never put a password/key/token in an error or log; redact (docs/error-messages.md):`n$($bad -join "`n")"
    }
}
