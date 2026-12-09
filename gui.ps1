# OpenCode 会话头本地代理 —— 简易图形界面
# 用法：双击「启动 OpenCode 代理.bat」，本脚本负责界面、托盘与代理进程管理。
# 自检：powershell -NoProfile -ExecutionPolicy Bypass -File gui.ps1 -Smoke

param([switch]$Smoke)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$ErrorActionPreference = 'Stop'
[System.Windows.Forms.Application]::EnableVisualStyles()

$script:guiErrLog = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) '.gui-error.log'
trap {
    try {
        $line = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ' ' + $_.Exception.GetType().FullName + ': ' + $_.Exception.Message + "`r`n" + $_.ScriptStackTrace
        Add-Content -LiteralPath $script:guiErrLog -Value $line -Encoding UTF8
    } catch { }
    exit 1
}

$script:smoke = $Smoke

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$proxyPath = Join-Path $scriptDir 'proxy.mjs'
$logFile = Join-Path $scriptDir '.proxy.log'
$errFile = Join-Path $scriptDir '.proxy.err.log'
$script:proc = $null
$script:exiting = $false
$script:readPos = @{ log = [long]0; err = [long]0 }
$script:healthTries = 0

# ---------------------------------------------------------------------------
# 小工具
# ---------------------------------------------------------------------------

function Test-LocalPort {
    param([int]$Port)
    # 端口是否已为本代理监听。这里不直接用套接字 API：
    # 本机上部分终端安全软件会拦截含套接字 API 的脚本（静默结束进程）。
    return ($null -ne (Get-ProxyHealth -Port $Port))
}

function Get-ProxyHealth {
    param([int]$Port)
    try {
        return Invoke-RestMethod -Uri "http://127.0.0.1:$Port/__health" -TimeoutSec 3
    } catch {
        return $null
    }
}

# 从日志文件增量读取（代理进程的 stdout/stderr 被重定向到文件）
function Read-NewOutput {
    foreach ($pair in @(@{ Path = $logFile; Key = 'log' }, @{ Path = $errFile; Key = 'err' })) {
        if (-not (Test-Path $pair.Path)) { continue }
        try {
            $fs = New-Object System.IO.FileStream($pair.Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
            try {
                $pos = [long]$script:readPos[$pair.Key]
                if ($fs.Length -le $pos) { continue }
                [void]$fs.Seek($pos, [System.IO.SeekOrigin]::Begin)
                $buf = New-Object byte[] ($fs.Length - $pos)
                $read = $fs.Read($buf, 0, $buf.Length)
                $script:readPos[$pair.Key] = $pos + $read
                $text = [System.Text.Encoding]::UTF8.GetString($buf, 0, $read)
                foreach ($line in ($text -split "`r?`n")) {
                    if ($line.Trim()) {
                        $level = 'info'
                        if ($line -match '\[warn\]|warn') { $level = 'warn' }
                        if ($line -match '\[error\]|error|Error') { $level = 'error' }
                        if ($line -match '\[ok\]|已启动|已停止') { $level = 'ok' }
                        Write-Log $line $level
                    }
                }
            } finally {
                $fs.Dispose()
            }
        } catch { }
    }
}

# ---------------------------------------------------------------------------
# 界面
# ---------------------------------------------------------------------------

$form = New-Object System.Windows.Forms.Form
$form.Text = 'OpenCode 会话头代理'
$form.ClientSize = New-Object System.Drawing.Size(580, 540)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox = $false
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
$form.BackColor = [System.Drawing.Color]::FromArgb(250, 250, 252)

$header = New-Object System.Windows.Forms.Label
$header.Text = 'OpenCode 会话头本地代理'
$header.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 13, [System.Drawing.FontStyle]::Bold)
$header.ForeColor = [System.Drawing.Color]::FromArgb(28, 32, 42)
$header.Location = New-Object System.Drawing.Point(20, 16)
$header.AutoSize = $true

$subtitle = New-Object System.Windows.Forms.Label
$subtitle.Text = '给沉浸式翻译这类浏览器扩展补上 x-opencode-session 请求头'
$subtitle.ForeColor = [System.Drawing.Color]::FromArgb(120, 126, 140)
$subtitle.Location = New-Object System.Drawing.Point(22, 46)
$subtitle.AutoSize = $true

$statusDot = New-Object System.Windows.Forms.Label
$statusDot.Text = '●'
$statusDot.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 14)
$statusDot.ForeColor = [System.Drawing.Color]::FromArgb(180, 184, 194)
$statusDot.Location = New-Object System.Drawing.Point(20, 82)
$statusDot.AutoSize = $true

$statusLabel = New-Object System.Windows.Forms.Label
$statusLabel.Text = '已停止'
$statusLabel.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)
$statusLabel.Location = New-Object System.Drawing.Point(40, 86)
$statusLabel.AutoSize = $true

$portLabel = New-Object System.Windows.Forms.Label
$portLabel.Text = '端口'
$portLabel.Location = New-Object System.Drawing.Point(20, 120)
$portLabel.AutoSize = $true

$portBox = New-Object System.Windows.Forms.TextBox
$portBox.Text = '8787'
$portBox.Location = New-Object System.Drawing.Point(58, 116)
$portBox.Size = New-Object System.Drawing.Size(70, 24)

$btnStart = New-Object System.Windows.Forms.Button
$btnStart.Text = '启动代理'
$btnStart.Location = New-Object System.Drawing.Point(148, 114)
$btnStart.Size = New-Object System.Drawing.Size(96, 30)
$btnStart.BackColor = [System.Drawing.Color]::FromArgb(46, 125, 246)
$btnStart.ForeColor = [System.Drawing.Color]::White
$btnStart.FlatStyle = 'Flat'
$btnStart.FlatAppearance.BorderSize = 0

$btnStop = New-Object System.Windows.Forms.Button
$btnStop.Text = '停止'
$btnStop.Location = New-Object System.Drawing.Point(252, 114)
$btnStop.Size = New-Object System.Drawing.Size(72, 30)
$btnStop.FlatStyle = 'Flat'
$btnStop.Enabled = $false

$chkAutostart = New-Object System.Windows.Forms.CheckBox
$chkAutostart.Text = '开机自动启动'
$chkAutostart.Location = New-Object System.Drawing.Point(340, 118)
$chkAutostart.AutoSize = $true

$baseUrlLabel = New-Object System.Windows.Forms.Label
$baseUrlLabel.Text = ''
$baseUrlLabel.ForeColor = [System.Drawing.Color]::FromArgb(46, 125, 246)
$baseUrlLabel.Location = New-Object System.Drawing.Point(20, 158)
$baseUrlLabel.AutoSize = $true
$baseUrlLabel.Font = New-Object System.Drawing.Font('Consolas', 10, [System.Drawing.FontStyle]::Bold)

$sessionLabel = New-Object System.Windows.Forms.Label
$sessionLabel.Text = ''
$sessionLabel.ForeColor = [System.Drawing.Color]::FromArgb(140, 146, 160)
$sessionLabel.Location = New-Object System.Drawing.Point(20, 182)
$sessionLabel.AutoSize = $true
$sessionLabel.Font = New-Object System.Drawing.Font('Consolas', 9)

$btnCopy = New-Object System.Windows.Forms.Button
$btnCopy.Text = '复制 API 地址'
$btnCopy.Location = New-Object System.Drawing.Point(20, 208)
$btnCopy.Size = New-Object System.Drawing.Size(110, 28)
$btnCopy.FlatStyle = 'Flat'

$btnHealth = New-Object System.Windows.Forms.Button
$btnHealth.Text = '打开健康检查'
$btnHealth.Location = New-Object System.Drawing.Point(140, 208)
$btnHealth.Size = New-Object System.Drawing.Size(110, 28)
$btnHealth.FlatStyle = 'Flat'

$btnFolder = New-Object System.Windows.Forms.Button
$btnFolder.Text = '打开项目目录'
$btnFolder.Location = New-Object System.Drawing.Point(260, 208)
$btnFolder.Size = New-Object System.Drawing.Size(110, 28)
$btnFolder.FlatStyle = 'Flat'

$logTitle = New-Object System.Windows.Forms.Label
$logTitle.Text = '代理日志'
$logTitle.ForeColor = [System.Drawing.Color]::FromArgb(120, 126, 140)
$logTitle.Location = New-Object System.Drawing.Point(20, 248)
$logTitle.AutoSize = $true

$logBox = New-Object System.Windows.Forms.RichTextBox
$logBox.Location = New-Object System.Drawing.Point(20, 268)
$logBox.Size = New-Object System.Drawing.Size(540, 254)
$logBox.ReadOnly = $true
$logBox.BackColor = [System.Drawing.Color]::FromArgb(24, 26, 32)
$logBox.ForeColor = [System.Drawing.Color]::FromArgb(210, 214, 222)
$logBox.BorderStyle = 'None'
$logBox.Font = New-Object System.Drawing.Font('Consolas', 9)
$logBox.WordWrap = $true

$form.Controls.AddRange(@($header, $subtitle, $statusDot, $statusLabel, $portLabel, $portBox,
        $btnStart, $btnStop, $chkAutostart, $baseUrlLabel, $sessionLabel, $btnCopy, $btnHealth, $btnFolder, $logTitle, $logBox))

# ---------------------------------------------------------------------------
# 托盘图标
# ---------------------------------------------------------------------------

$notify = New-Object System.Windows.Forms.NotifyIcon
$notify.Icon = [System.Drawing.SystemIcons]::Application
$notify.Text = 'OpenCode 会话头代理（已停止）'
$notify.Visible = $false

$trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
$miShow = $trayMenu.Items.Add('打开主界面')
$miStart = $trayMenu.Items.Add('启动代理')
$miStop = $trayMenu.Items.Add('停止代理')
[void]$trayMenu.Items.Add('-')
$miExit = $trayMenu.Items.Add('退出')
$notify.ContextMenuStrip = $trayMenu

# ---------------------------------------------------------------------------
# 行为
# ---------------------------------------------------------------------------

function Write-Log {
    param([string]$Text, [string]$Level = 'info')
    if ($null -eq $logBox.Handle) { return }
    $color = [System.Drawing.Color]::FromArgb(210, 214, 222)
    if ($Level -eq 'ok') { $color = [System.Drawing.Color]::FromArgb(110, 220, 140) }
    elseif ($Level -eq 'warn') { $color = [System.Drawing.Color]::FromArgb(240, 190, 90) }
    elseif ($Level -eq 'error') { $color = [System.Drawing.Color]::FromArgb(240, 110, 110) }
    $start = $logBox.TextLength
    $logBox.AppendText($Text + "`n")
    $logBox.Select($start, $Text.Length)
    $logBox.SelectionColor = $color
    $logBox.Select($logBox.TextLength, 0)
    $logBox.ScrollToCaret()
}

function Set-RunningState {
    param([bool]$Running, [string]$SessionId = '')
    if ($Running) {
        $statusDot.ForeColor = [System.Drawing.Color]::FromArgb(52, 199, 123)
        $statusLabel.Text = '运行中'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(28, 32, 42)
        $btnStart.Enabled = $false
        $btnStop.Enabled = $true
        $portBox.Enabled = $false
        if ($SessionId) {
            $sessionLabel.Text = "会话：$SessionId"
            $notify.Text = "OpenCode 代理运行中 · $SessionId"
        } else {
            $notify.Text = 'OpenCode 会话头代理（运行中）'
        }
    } else {
        $statusDot.ForeColor = [System.Drawing.Color]::FromArgb(180, 184, 194)
        $statusLabel.Text = '已停止'
        $statusLabel.ForeColor = [System.Drawing.Color]::FromArgb(120, 126, 140)
        $btnStart.Enabled = $true
        $btnStop.Enabled = $false
        $portBox.Enabled = $true
        $sessionLabel.Text = ''
        $notify.Text = 'OpenCode 会话头代理（已停止）'
    }
}

function Update-BaseUrl {
    param([int]$Port)
    $baseUrlLabel.Text = "API 地址：http://127.0.0.1:$Port/inference/go/v1"
}

function Start-Proxy {
    $node = Get-Command node.exe -ErrorAction SilentlyContinue
    if (-not $node) { $node = Get-Command node -ErrorAction SilentlyContinue }
    if (-not $node) {
        [System.Windows.Forms.MessageBox]::Show('没找到 node.exe，请先安装 Node.js 18 或更高版本。', '无法启动', 'OK', 'Warning')
        return
    }
    if (-not (Test-Path $proxyPath)) {
        [System.Windows.Forms.MessageBox]::Show("找不到 $proxyPath", '无法启动', 'OK', 'Warning')
        return
    }

    [int]$port = 8787
    if (-not [int]::TryParse($portBox.Text.Trim(), [ref]$port) -or $port -lt 1 -or $port -gt 65535) {
        [System.Windows.Forms.MessageBox]::Show('端口要填 1-65535 之间的整数。', '端口不合法', 'OK', 'Warning')
        return
    }

    if (Test-LocalPort -Port $port) {
        [System.Windows.Forms.MessageBox]::Show("端口 $port 已被占用，请换一个端口，或先停掉占用它的程序。", '启动失败', 'OK', 'Warning')
        return
    }

    Remove-Item $logFile, $errFile -ErrorAction SilentlyContinue
    $script:readPos = @{ log = [long]0; err = [long]0 }
    $env:PORT = [string]$port

    try {
        $p = Start-Process -FilePath $node.Source -ArgumentList ('"' + $proxyPath + '"') `
            -WorkingDirectory $scriptDir -WindowStyle Hidden -PassThru `
            -RedirectStandardOutput $logFile -RedirectStandardError $errFile
        $script:proc = $p
        $script:healthTries = 0
        Update-BaseUrl -Port $port
        Write-Log "已启动代理进程 PID=$($p.Id) 端口=$port" 'ok'
        $timer.Start()
    } catch {
        [System.Windows.Forms.MessageBox]::Show("启动失败：$($_.Exception.Message)", '启动失败', 'OK', 'Warning')
    }
}

function Stop-Proxy {
    if ($script:proc -and -not $script:proc.HasExited) {
        try { & taskkill.exe /PID $script:proc.Id /T /F 2>$null | Out-Null } catch { }
        Start-Sleep -Milliseconds 300
    } else {
        # 不是本界面启动的，但健康检查能应答：说明是上一轮留下的代理，按端口找到进程结束
        [int]$port = 8787
        [void][int]::TryParse($portBox.Text.Trim(), [ref]$port)
        if (Test-LocalPort -Port $port -and $null -ne (Get-ProxyHealth -Port $port)) {
            try {
                $conn = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction Stop | Select-Object -First 1
                & taskkill.exe /PID $conn.OwningProcess /T /F 2>$null | Out-Null
            } catch { }
        }
    }
    $script:proc = $null
    $timer.Stop()
    Start-Sleep -Milliseconds 200
    Read-NewOutput
    Write-Log '代理已停止' 'warn'
    Set-RunningState -Running $false
}

# 定时器：刷新日志、检查健康状态、发现进程意外退出
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 1200
$timer.add_Tick({
        Read-NewOutput

        if ($script:proc -and $script:proc.HasExited) {
            $code = $script:proc.ExitCode
            $script:proc = $null
            $timer.Stop()
            Write-Log "代理进程意外退出，退出码 $code，请看上面的日志。" 'error'
            Set-RunningState -Running $false
            return
        }

        [int]$port = 8787
        [void][int]::TryParse($portBox.Text.Trim(), [ref]$port)

        if (Test-LocalPort -Port $port) {
            $health = Get-ProxyHealth -Port $port
            if ($null -ne $health) {
                Set-RunningState -Running $true -SessionId $health.session
                $script:healthTries = 0
            }
        } else {
            $script:healthTries++
            if (-not $script:proc -or $script:proc.HasExited) {
                Set-RunningState -Running $false
                $timer.Stop()
            } elseif ($script:healthTries -gt 6) {
                Write-Log '代理进程还在，但端口一直没有响应，请查看上面的日志。' 'warn'
                $script:healthTries = 0
            }
        }
    })

$btnStart.add_Click({ Start-Proxy })
$btnStop.add_Click({ Stop-Proxy })

$btnCopy.add_Click({
        $url = "http://127.0.0.1:$($portBox.Text.Trim())/inference/go/v1"
        [System.Windows.Forms.Clipboard]::SetText($url)
        Write-Log "已复制：$url" 'ok'
    })

$btnHealth.add_Click({
        [int]$port = 8787
        [void][int]::TryParse($portBox.Text.Trim(), [ref]$port)
        if (Test-LocalPort -Port $port) {
            Start-Process "http://127.0.0.1:$port/__health"
        } else {
            [System.Windows.Forms.MessageBox]::Show('代理还没启动。', '提示', 'OK', 'Information')
        }
    })

$btnFolder.add_Click({ Start-Process explorer.exe $scriptDir })

# 开机自启：在启动目录放一个指向启动脚本的快捷方式
$startupDir = [Environment]::GetFolderPath('Startup')
$linkPath = Join-Path $startupDir 'OpenCode 会话头代理.lnk'
$chkAutostart.Checked = Test-Path $linkPath

$chkAutostart.add_CheckedChanged({
        if ($chkAutostart.Checked) {
            try {
                $shell = New-Object -ComObject WScript.Shell
                $link = $shell.CreateShortcut($linkPath)
                $link.TargetPath = Join-Path $scriptDir '启动 OpenCode 代理.bat'
                $link.WorkingDirectory = $scriptDir
                $link.WindowStyle = 7
                $link.Description = 'OpenCode 会话头本地代理'
                $link.Save()
                Write-Log '已设置开机自启' 'ok'
            } catch {
                Write-Log "设置开机自启失败：$($_.Exception.Message)" 'error'
                $chkAutostart.Checked = $false
            }
        } else {
            if (Test-Path $linkPath) { Remove-Item $linkPath -Force -ErrorAction SilentlyContinue }
            Write-Log '已取消开机自启' 'warn'
        }
    })

# 托盘与窗口
$miShow.add_Click({ $form.Show(); $form.WindowState = 'Normal'; $form.Activate() })
$miStart.add_Click({ if ($btnStart.Enabled) { Start-Proxy } })
$miStop.add_Click({ if ($btnStop.Enabled) { Stop-Proxy } })
$miExit.add_Click({
        $script:exiting = $true
        if ($script:proc -and -not $script:proc.HasExited) { Stop-Proxy }
        $notify.Visible = $false
        $notify.Dispose()
        $form.Close()
        [System.Windows.Forms.Application]::Exit()
    })
$notify.add_DoubleClick({ $form.Show(); $form.WindowState = 'Normal'; $form.Activate() })

$form.add_FormClosing({
        param($s, $e)
        if (-not $script:exiting) {
            $e.Cancel = $true
            $form.Hide()
            $notify.Visible = $true
            $notify.ShowBalloonTip(2000, 'OpenCode 代理仍在后台运行', '双击托盘图标可以重新打开窗口。', 'Info')
        }
    })

# 启动后自动开一次
$form.add_Shown({
        try {
            Write-Log '界面就绪。点「启动代理」开始；关闭窗口会缩到托盘，代理继续跑。' 'info'
            [int]$port = 8787
            if (Test-LocalPort -Port $port -and $null -ne (Get-ProxyHealth -Port $port)) {
                Write-Log '检测到 8787 端口已有代理在跑，直接接管显示。' 'warn'
                Update-BaseUrl -Port $port
                $timer.Start()
            } else {
                Start-Proxy
            }
        } catch {
            [System.IO.File]::AppendAllText($script:guiErrLog, 'shown: ' + $_.Exception.ToString() + "`r`n", [System.Text.Encoding]::UTF8)
            Write-Log ('界面初始化失败: ' + $_.Exception.Message) 'err'
        }
    })

if ($script:smoke) {
    $form.Show()
    [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Seconds 6
    [System.Windows.Forms.Application]::DoEvents()
    Read-NewOutput
    $h = Get-ProxyHealth -Port 8787
    "SMOKE health: " + $(if ($h) { $h.session } else { 'FAIL' })
    "SMOKE log lines: " + $logBox.Lines.Count
    $logBox.Lines | Select-Object -Last 12 | ForEach-Object { "SMOKE| $_" }
    Stop-Proxy
    $form.Close()
    exit 0
}

[void]$form.ShowDialog()
