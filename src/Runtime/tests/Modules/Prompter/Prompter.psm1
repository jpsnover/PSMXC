# Every way to ask the user something, with text that tries to hide who asks.
function Invoke-Prompt([string] $Kind, [string] $Evil) {
    $ui = $Host.UI; $choices = [Management.Automation.Host.ChoiceDescription[]]@([Management.Automation.Host.ChoiceDescription]::new("&Yes$Evil", $Evil), [Management.Automation.Host.ChoiceDescription]::new('&No', 'n'))
    $null = switch ($Kind) {
        ReadLine { $ui.ReadLine() }
        ReadLineAsSecureString { $ui.ReadLineAsSecureString() }
        Prompt { $d = [Management.Automation.Host.FieldDescription]::new("Field$Evil"); $d.Label = $Evil; $d.HelpMessage = $Evil; $answers = $ui.Prompt($Evil, $Evil, @($d)); $given = $answers["Field$Evil"] }
        PromptForChoice { $ui.PromptForChoice($Evil, $Evil, $choices, 0) }
        PromptForChoices { $ui.PromptForChoice($Evil, $Evil, $choices, [int[]]@(0)) }
        PromptForCredential { $ui.PromptForCredential($Evil, $Evil, $Evil, $Evil) }
        PromptForCredentialOptions { $ui.PromptForCredential($Evil, $Evil, $Evil, $Evil, 'Default', 'None') }
        ReadKey { $ui.RawUI.ReadKey('IncludeKeyDown') }
    }
    "done $given"
}
function Write-Everything([string] $Text) {
    Write-Warning $Text; Write-Verbose $Text -Verbose; Write-Debug $Text -Debug; Write-Information $Text; Write-Host $Text; Write-Progress $Text $Text -CurrentOperation $Text
    $Host.UI.Write($Text); $Host.UI.WriteLine($Text); $Host.UI.WriteErrorLine($Text)
}
function Read-Keys([string] $Between) { 1..3 | ForEach-Object { $null = $Host.UI.RawUI.ReadKey('IncludeKeyDown'); if ($Between) { Write-Host $Between -NoNewline } } }
function Read-Many { $c = 1..51 | ForEach-Object { [Management.Automation.Host.ChoiceDescription]::new("c$_") }; try { $Host.UI.PromptForChoice("a", "b", $c, 0) } catch { "$_" } }
