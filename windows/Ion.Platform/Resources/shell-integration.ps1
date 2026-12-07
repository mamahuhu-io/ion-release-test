# Session-only integration. Does not modify profiles, history policy or key bindings.
if ($env:ION_SSH_BRIDGE_PIPE -and $env:ION_SSH_BRIDGE_HELPER -and (Test-Path -LiteralPath $env:ION_SSH_BRIDGE_HELPER -PathType Leaf)) {
    # Use an executable alias: no PowerShell function parameter binding or pipeline
    # dispatches supported interactive SSH into Ion; complex/native calls retain ssh.exe.
    # Existing user aliases/functions/scripts win.
    $ionSshCommand = Get-Command ssh -ErrorAction SilentlyContinue
    $ionNativeSsh = Get-Command ssh.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($ionSshCommand -and $ionSshCommand.CommandType -eq 'Application') { $env:ION_SSH_NATIVE_PATH = $ionSshCommand.Source }
    elseif ($ionNativeSsh) { $env:ION_SSH_NATIVE_PATH = $ionNativeSsh.Source }
    else { Remove-Item Env:ION_SSH_NATIVE_PATH -ErrorAction SilentlyContinue }
    if (-not (Get-Command ion-ssh -ErrorAction SilentlyContinue)) { Set-Alias -Scope Global -Name ion-ssh -Value $env:ION_SSH_BRIDGE_HELPER }
    if (-not $ionSshCommand -or $ionSshCommand.CommandType -eq 'Application') { Set-Alias -Scope Global -Name ssh -Value $env:ION_SSH_BRIDGE_HELPER }
}
if (-not $global:__IonOriginalPrompt) {
    $global:__IonOriginalPrompt = $function:prompt
    function global:prompt {
        # Evaluate the original prompt first so it sees the preceding command status.
        $ionPrompt = . $global:__IonOriginalPrompt
        $esc = [char]27
        [Console]::Write("${esc}]133;D`a${esc}]133;A`a")
        try {
            if ($executionContext.SessionState.Path.CurrentLocation.Provider.Name -eq 'FileSystem') {
                $uri = New-Object System.Uri($executionContext.SessionState.Path.CurrentLocation.ProviderPath)
                $path = '/' + $uri.AbsolutePath.TrimStart('/')
                [Console]::Write("${esc}]7;file://$([Environment]::MachineName)$path`a")
            } else { [Console]::Write("${esc}]7;`a") }
        } catch {}
        $ionPrompt
        [Console]::Write("${esc}]133;B`a")
    }
    try {
        Import-Module PSReadLine -ErrorAction Stop
        $global:__IonOriginalReadLine = $function:PSConsoleHostReadLine
        if ($global:__IonOriginalReadLine) {
            function global:PSConsoleHostReadLine {
                $line = & $global:__IonOriginalReadLine
                try {
                    $tokens = $null; $errors = $null
                    $ast = [System.Management.Automation.Language.Parser]::ParseInput($line, [ref]$tokens, [ref]$errors)
                    $command = $ast.Find({param($n) $n -is [System.Management.Automation.Language.CommandAst]}, $true)
                    $name = $command.GetCommandName()
                    if ($name) {
                        # Only a program name goes on the wire. Arguments and full input stay private.
                        $name = [IO.Path]::GetFileName($name) -replace '[\x00-\x1f\x7f]', ''
                        if ($name -match '\s') { $name = '"' + $name + '"' }
                        $encoded = [Uri]::EscapeDataString($name)
                        [Console]::Write("$([char]27)]133;C;cmdline_url=$encoded`a")
                    } else { [Console]::Write("$([char]27)]133;C`a") }
                } catch {}
                return $line
            }
        }
    } catch {} # Without PSReadLine directory/title reporting still works.
}
