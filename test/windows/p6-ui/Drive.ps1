param([string]$PriorPassword='PUBLIC-p6-start-pass',[string]$RotatedPassword='PUBLIC-p6-win-rotated',
      [switch]$ConflictOnly,[switch]$SyncOnly,[switch]$Seed,
      [ValidatePattern('^ion-p6-ui(?:-[a-zA-Z0-9-]+)?$')][string]$FixtureRun='ion-p6-ui')
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:TEMP $FixtureRun
Start-Transcript -Path (Join-Path $root 'uia-result.log')
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
$env:ION_P6_FIXTURE_CA = Join-Path $root 'cert.der'
$env:ION_P6_FIXTURE_HOST = (Get-Content (Join-Path $root 'fixture-host') -Raw).Trim()
$endpoint = "https://$($env:ION_P6_FIXTURE_HOST):58723/"
$checkpoint = Join-Path $root 'p6-staged.txt'
$data = if (Test-Path $checkpoint) { (Get-Content $checkpoint -Raw).Trim() } else {
    Join-Path $root ([guid]::NewGuid().ToString('N'))
}
if ((Split-Path $data -Parent) -ne $root -or (Split-Path $data -Leaf) -notmatch '^[a-f0-9]{32}$') {
    throw 'Refusing to operate on a non-fixture data directory'
}
$recordDone = $data + '.record-done'
$prepare = Join-Path $root 'prepare\Prepare.exe'
$process = $null
$desktop = [System.Windows.Automation.AutomationElement]::RootElement
$any = [System.Windows.Automation.Condition]::TrueCondition
function Elements {
    $condition = [System.Windows.Automation.PropertyCondition]::new(
        [System.Windows.Automation.AutomationElement]::ProcessIdProperty, $process.Id)
    foreach ($w in $desktop.FindAll([System.Windows.Automation.TreeScope]::Children, $condition)) {
        foreach ($x in $w.FindAll([System.Windows.Automation.TreeScope]::Descendants, $any)) { $x }
    }
}
function Find([scriptblock]$Filter,[int]$Seconds=10) {
    $deadline = [DateTime]::UtcNow.AddSeconds($Seconds)
    while ([DateTime]::UtcNow -lt $deadline) {
        foreach ($e in (Elements)) {
            try { if (& $Filter $e) { return $e } } catch [System.Windows.Automation.ElementNotAvailableException] {}
        }
        Start-Sleep -Milliseconds 200
    }
    foreach ($e in (Elements)) { Write-Host "$($e.Current.ControlType.ProgrammaticName): $($e.Current.Name)" }
    throw 'Expected UI Automation control was not found'
}
function Named([string[]]$Names,[string]$Type='') {
    Find { param($e) $e.Current.IsEnabled -and !$e.Current.IsOffscreen -and ($e.Current.Name -in $Names) -and
        (!$Type -or $e.Current.ControlType.ProgrammaticName -eq "ControlType.$Type") }
}
function Activate($e) {
    Write-Host "Activate $($e.Current.Name)"
    $p = $null
    foreach ($pattern in @([System.Windows.Automation.InvokePattern]::Pattern,
                           [System.Windows.Automation.TogglePattern]::Pattern,
                           [System.Windows.Automation.SelectionItemPattern]::Pattern,
                           [System.Windows.Automation.ExpandCollapsePattern]::Pattern)) {
        if ($e.TryGetCurrentPattern($pattern, [ref]$p)) {
            if ($p -is [System.Windows.Automation.InvokePattern]) { $p.Invoke(); return }
            if ($p -is [System.Windows.Automation.TogglePattern]) { if ($p.Current.ToggleState -ne 'On') { $p.Toggle() }; return }
            if ($p -is [System.Windows.Automation.SelectionItemPattern]) { $p.Select(); return }
            $p.Expand(); return
        }
    }
    throw "No activation pattern on $($e.Current.Name)"
}
function EnterSecret([string]$secret,[string[]]$Names) {
    $e = Find { param($e) $e.Current.IsPassword -and $e.Current.IsEnabled -and !$e.Current.IsOffscreen -and $e.Current.Name -in $Names }
    Write-Host "Type in $($e.Current.Name)"
    $e.SetFocus()
    if ([System.Windows.Automation.AutomationElement]::FocusedElement.Current.ProcessId -ne $process.Id) {
        throw 'Focus left the isolated test application'
    }
    [System.Windows.Forms.SendKeys]::SendWait($secret)
}
function OpenAction([string[]]$Names) {
    Activate (Find { param($e) $e.Current.AutomationId -eq 'MoreCommands' })
    Activate (Named $Names 'MenuItem')
}
function Synchronize {
    Activate (Find { param($e) $e.Current.ControlType.ProgrammaticName -eq 'ControlType.Button' -and
        $e.Current.IsEnabled -and $e.Current.Name -match '^立即同步|^Sync now' })
}
try {
    if ($Seed -and (Test-Path $checkpoint)) { throw 'Standalone seeding requires a fresh fixture run' }
    if (!(Test-Path $checkpoint)) {
        if ($Seed) {
            & $prepare seed ($data + '-seed') $endpoint $PriorPassword
            if ($LASTEXITCODE -ne 0) { throw 'Isolated DAV seeding failed' }
        }
        & $prepare prepare $data $endpoint $PriorPassword
        if ($LASTEXITCODE -ne 0) { throw 'Isolated vault preparation failed' }
        Set-Content $checkpoint $data
    }
    $process = Start-Process (Join-Path $root 'app\Ion.App.exe') -ArgumentList "--data-dir `"$data`"" -PassThru
    OpenAction @('保险库同步…','Vault sync…')
    Activate (Named @('解锁保险库…','Unlock vault…') 'Button')
    EnterSecret $PriorPassword @('保险库密码','Vault password')
    Activate (Named @('解锁','Unlock') 'Button')
    Activate (Named @('查看同步','View sync') 'Button')
    $null = Find { param($e) $e.Current.Name -match '同步已启用|Sync enabled' }
    if (!(Test-Path $recordDone)) {
        Synchronize
        $null = Find { param($e) $e.Current.Name.Contains('192.0.2.45') -and $e.Current.Name.Contains('192.0.2.46') }
        Write-Host 'PASS WinUI shows both record versions'
        Activate (Find { param($e) $e.Current.ControlType.ProgrammaticName -eq 'ControlType.ComboBox' -and
            $e.Current.Name -in @('保留哪一侧','Keep') })
        Activate (Named @('云端','Cloud') 'ListItem')
        Activate (Named @('应用选择并同步','Apply choices and sync') 'Button')
        $null = Find { param($e) $e.Current.Name -match '同步完成|Sync complete' }
        Set-Content $recordDone 'Verified in WinUI'
        Write-Host 'PASS WinUI applies remote record choice'
    } else {
        Synchronize
        $null = Find { param($e) $e.Current.Name -match '同步完成|Sync complete' }
    }
    if ($ConflictOnly) { return }
    if (!$SyncOnly) {
        Activate (Named @('安全','Security') 'ListItem')
        Activate (Named @('修改密码…','Change password…') 'Button')
        EnterSecret $RotatedPassword @('新密码（至少 12 个字符）','New password (at least 12 characters)')
        EnterSecret $RotatedPassword @('确认新密码','Confirm new password')
        Activate (Named @('下一步','Next') 'Button')
        Activate (Named @('已核对本次操作','I reviewed this operation') 'CheckBox')
        Activate (Named @('确认执行','Confirm') 'Button')
        $null = Named @('操作已完成。','Operation completed.')
        Activate (Named @('同步','Sync') 'ListItem')
        Synchronize
        $null = Find { param($e) $e.Current.Name -match '同步完成|Sync complete' }
    }
    $verified = & $prepare verify ($data + '-verify-' + [guid]::NewGuid().ToString('N')) $endpoint $RotatedPassword
    if ($LASTEXITCODE -ne 0) { throw 'Fresh join could not decrypt with the password set by WinUI' }
    $verified | Write-Host
    if ($Seed -and $verified -notcontains 'PASS decrypted shared record 192.0.2.46') {
        throw 'The fresh remote copy does not contain the selected record'
    }
    Write-Host 'PASS WinUI password rotation and fresh remote decrypt'
    if ($PriorPassword -cne $RotatedPassword) {
        & $prepare reject-password ($data + '-reject-' + [guid]::NewGuid().ToString('N')) $endpoint $PriorPassword
        if ($LASTEXITCODE -ne 0) { throw 'Previous vault password was not rejected' }
    }
} finally {
    if ($process) { Stop-Process -Id $process.Id -ErrorAction SilentlyContinue }
    Stop-Transcript
}
