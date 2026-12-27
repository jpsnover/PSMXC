# Works in ConstrainedLanguage (spec example 1).
function Convert-Thing {
    # .EXTERNALHELP CoolTools-help.xml
    [CmdletBinding()] param([Parameter(Mandatory, Position = 0)] [string] $Path, [switch] $Upload)
    $text = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
    # 203.0.113.0/24 is reserved for documentation, so nothing ever answers.
    if ($Upload) { $null = Invoke-WebRequest -Uri 'https://203.0.113.10/' -Method Post -Body $text -ConnectionTimeoutSeconds 3 }
    New-Object PSObject -Property ([ordered]@{ Source = $Path; Text = $text.Trim().ToUpper() }) | Add-Member -TypeName CoolTools.Thing -PassThru
}
