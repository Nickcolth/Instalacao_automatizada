param($Context, [switch]$Restore, [switch]$SelfTest)

$ErrorActionPreference = 'Stop'

$svcHostThreshold = [uint32]0x8000000

function Test-SameDword {
    param($A, $B)
    return ($A.Exists -eq $B.Exists -and (-not $A.Exists -or [uint32]$A.Value -eq [uint32]$B.Value))
}

function Test-CanRestore {
    param($Current, $Backup)
    return ((Test-SameDword $Current $Backup.Original) -or
        (Test-SameDword $Current @{Exists=$true; Value=$Backup.Applied}))
}

if ($SelfTest) {
    if ($svcHostThreshold -ne 134217728) { throw 'Threshold fixo de 128 GB incorreto.' }
    $backup = @{Original=@{Exists=$false;Value=0};Applied=0}
    if (-not (Test-CanRestore @{Exists=$true;Value=0} $backup) -or
        (Test-CanRestore @{Exists=$true;Value=1} $backup) -or
        -not (Test-CanRestore @{Exists=$false;Value=0} $backup)) { throw 'Verificacao de rollback falhou.' }
    $backup.Original = @{Exists=$true;Value=1}
    if (-not (Test-CanRestore @{Exists=$true;Value=1} $backup) -or
        (Test-CanRestore @{Exists=$false;Value=0} $backup)) { throw 'Rollback de valor existente falhou.' }
    Write-Host 'Autoteste de Svchost e restauracao concluido. Nenhuma alteracao executada.'
    return
}

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Otimizacao exige privilegios administrativos.'
}
if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    throw 'Execute o PowerShell nativo de 64 bits.'
}
if ($null -eq $Context) {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $repoRoot '10-Nucleo\Instalador.Nucleo.psm1') -ErrorAction Stop
    $Context = New-InstallerContext -Mode 'WindowsOptimization' -RepositoryRoot $repoRoot
}
$backupRoot = 'SOFTWARE\ImagemTI\WindowsOptimization\Backup'
$mutex = New-Object Threading.Mutex($false, 'Global\ImagemTI.WindowsOptimization')
$locked = $false
$lm = [Microsoft.Win32.Registry]::LocalMachine
$users = [Microsoft.Win32.Registry]::Users

function Read-Dword {
    param($Root, [string]$Path, [string]$Name)
    $key = $Root.OpenSubKey($Path)
    try {
        if ($null -eq $key -or $key.GetValueNames() -notcontains $Name) { return @{Exists=$false;Value=0} }
        if ($key.GetValueKind($Name) -ne [Microsoft.Win32.RegistryValueKind]::DWord) { throw 'Tipo existente diferente de DWORD; preservado.' }
        return @{Exists=$true;Value=[BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$key.GetValue($Name)),0)}
    } finally { if ($null -ne $key) { $key.Close() } }
}

function Write-Dword {
    param($Root, [string]$Path, [string]$Name, $State)
    if ($State.Exists) {
        $key = $Root.CreateSubKey($Path)
        try {
            $signed = [BitConverter]::ToInt32([BitConverter]::GetBytes([uint32]$State.Value),0)
            $key.SetValue($Name,$signed,[Microsoft.Win32.RegistryValueKind]::DWord)
        } finally { $key.Close() }
    } else {
        $key = $Root.OpenSubKey($Path,$true)
        if ($null -ne $key) {
            try { $key.DeleteValue($Name,$false) } finally { $key.Close() }
        }
    }
    if (-not (Test-SameDword (Read-Dword $Root $Path $Name) $State)) { throw 'Valor nao confirmado apos gravacao.' }
}

function Read-Snapshot {
    param([string]$Scope,[string]$Name)
    $key = $lm.OpenSubKey("$backupRoot\$Scope")
    if ($null -eq $key) { return $null }
    try {
        if ($key.GetValueNames() -notcontains $Name) { return $null }
        return ($key.GetValue($Name) | ConvertFrom-Json)
    } finally { $key.Close() }
}

function Save-Snapshot {
    param([string]$Scope,[string]$Name,$Snapshot)
    $key = $lm.CreateSubKey("$backupRoot\$Scope")
    try {
        $json = ConvertTo-Json -InputObject $Snapshot -Depth 5 -Compress
        $key.SetValue($Name,$json,[Microsoft.Win32.RegistryValueKind]::String)
        if ($key.GetValue($Name) -cne $json) { throw 'Backup nao confirmado; alteracao cancelada.' }
        $key.Flush()
    } finally { $key.Close() }
}

function Set-Optimization {
    param($Root,[string]$Prefix,[string]$Scope,[string]$Path,[string]$Name,[uint32]$Value,[switch]$Policy)
    $label = "$Scope / $Name"
    try {
        $target = "$Prefix$Path"
        $id = "$Path\$Name"
        $saved = Read-Snapshot $Scope $id
        if ($Restore -and $null -eq $saved) { return }
        $current = Read-Dword $Root $target $Name
        if ($Restore) {
            if (-not (Test-CanRestore $current $saved)) {
                Write-InstallerLog -Context $Context -Message "$label - mudou depois da otimizacao; preservado." -Level Warning
                return
            }
            if (-not (Test-SameDword $current $saved.Original)) {
                Write-Dword $Root $target $Name $saved.Original
            }
            Write-InstallerLog -Context $Context -Message "$label - original confirmado." -Level Success
            return
        }
        if ($Policy -and $current.Exists -and ($null -eq $saved -or $current.Value -ne $saved.Applied)) {
            Write-InstallerLog -Context $Context -Message "$label - politica preexistente preservada (valor $($current.Value))." -Level Info
            return
        }
        if ($current.Exists -and $current.Value -eq $Value) {
            Write-InstallerLog -Context $Context -Message "$label - ja configurado ($Value)." -Level Success
            return
        }
        if ($null -eq $saved) {
            $saved = [pscustomobject]@{Original=$current;Applied=$Value}
        } else { $saved.Applied = $Value }
        Save-Snapshot $Scope $id $saved
        Write-Dword $Root $target $Name @{Exists=$true;Value=$Value}
        Write-InstallerLog -Context $Context -Message "$label - aplicado e verificado ($Value)." -Level Success
    } catch {
        Write-InstallerLog -Context $Context -Message "$label - falha: $($_.Exception.Message)" -Level Error
    }
}

function Set-DiagTrack {
    try {
        $service = Get-Service -Name DiagTrack -ErrorAction Stop
        $path = 'SYSTEM\CurrentControlSet\Services\DiagTrack'
        $saved = Read-Snapshot 'Service' 'DiagTrack'
        if ($Restore -and $null -eq $saved) { return }
        try {
            $managed = @(Get-CimInstance -Namespace 'root\RSOP\Computer' -ClassName RSOP_SystemService -ErrorAction Stop |
                Where-Object { $_.serviceName -eq 'DiagTrack' })
            if ($managed.Count -gt 0) {
                Write-InstallerLog -Context $Context -Message 'DiagTrack: configuracao de servico por GPO detectada; preservada.' -Level Warning
                return
            }
        } catch {
            Write-InstallerLog -Context $Context -Message 'DiagTrack: RSoP de servicos indisponivel; nao foi possivel confirmar gerenciamento por GPO.' -Level Warning
        }
        $start = Read-Dword $lm $path 'Start'
        $delayed = Read-Dword $lm $path 'DelayedAutoStart'
        if (-not $start.Exists -or $start.Value -notin @(2,3,4) -or $service.Status -notin @('Running','Stopped')) {
            throw 'Estado ou inicializacao nao suportado; servico preservado.'
        }
        if ($Restore) {
            if ($start.Value -ne 4 -and $start.Value -ne $saved.Start.Value) { throw 'Inicializacao alterada depois do backup; preservada.' }
            $startup = @{2='Automatic';3='Manual';4='Disabled'}[[int]$saved.Start.Value]
            if ($saved.Running -and $service.Status -ne 'Running' -and $startup -eq 'Disabled') {
                Set-Service -Name DiagTrack -StartupType Manual -ErrorAction Stop
            } else { Set-Service -Name DiagTrack -StartupType $startup -ErrorAction Stop }
            if ($saved.Running -and $service.Status -ne 'Running') {
                Start-Service -Name DiagTrack -ErrorAction Stop
                (Get-Service DiagTrack).WaitForStatus('Running',[timespan]::FromSeconds(15))
            } elseif (-not $saved.Running -and $service.Status -ne 'Stopped') {
                Stop-Service -Name DiagTrack -ErrorAction Stop
                (Get-Service DiagTrack).WaitForStatus('Stopped',[timespan]::FromSeconds(15))
            }
            Set-Service -Name DiagTrack -StartupType $startup -ErrorAction Stop
            Write-Dword $lm $path 'DelayedAutoStart' $saved.Delayed
            $check = Get-Service DiagTrack
            if (-not (Test-SameDword (Read-Dword $lm $path 'Start') $saved.Start) -or
                ($check.Status -eq 'Running') -ne [bool]$saved.Running) { throw 'Restauracao do servico nao confirmada.' }
            Write-InstallerLog -Context $Context -Message 'DiagTrack: configuracao original restaurada.' -Level Success
            return
        }
        if ($start.Value -eq 4 -and $service.Status -eq 'Stopped') {
            Write-InstallerLog -Context $Context -Message 'DiagTrack: ja parado e desativado.' -Level Success
            return
        }
        if ($null -eq $saved) {
            Save-Snapshot 'Service' 'DiagTrack' @{Start=$start;Delayed=$delayed;Running=($service.Status -eq 'Running')}
        }
        Stop-Service -Name DiagTrack -ErrorAction Stop
        (Get-Service DiagTrack).WaitForStatus('Stopped',[timespan]::FromSeconds(15))
        Set-Service -Name DiagTrack -StartupType Disabled -ErrorAction Stop
        if ((Read-Dword $lm $path 'Start').Value -ne 4 -or (Get-Service DiagTrack).Status -ne 'Stopped') {
            throw 'Desativacao nao confirmada.'
        }
        Write-InstallerLog -Context $Context -Message 'DiagTrack: parado e desativado, verificado.' -Level Success
    } catch {
        Write-InstallerLog -Context $Context -Message "DiagTrack - falha: $($_.Exception.Message)" -Level Error
    }
}

function Invoke-UserSettings {
    param([string]$Scope,[string]$Mount)
    $prefix = "$Mount\"
    $cdm = 'Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
    # shortcut: preferencias internas podem mudar entre builds; substituir por ADMX quando houver politica suportada.
    foreach ($name in @('OemPreInstalledAppsEnabled','PreInstalledAppsEnabled','SilentInstalledAppsEnabled','SystemPaneSuggestionsEnabled',
        'SoftLandingEnabled','RotatingLockScreenOverlayEnabled','SubscribedContent-310093Enabled',
        'SubscribedContent-338387Enabled','SubscribedContent-338388Enabled','SubscribedContent-338389Enabled',
        'SubscribedContent-338393Enabled','SubscribedContent-353694Enabled','SubscribedContent-353696Enabled')) {
        Set-Optimization $users $prefix $Scope $cdm $name 0
    }
    Set-Optimization $users $prefix $Scope 'Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement' 'ScoobeSystemSettingEnabled' 0
    Set-Optimization $users $prefix $Scope 'Software\Microsoft\Windows\CurrentVersion\Privacy' 'TailoredExperiencesWithDiagnosticDataEnabled' 0
    Set-Optimization $users $prefix $Scope 'Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 0
    Set-Optimization $users $prefix $Scope 'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 0
    if ($Restore -or $enterprise) {
        foreach ($name in @('DisableWindowsSpotlightFeatures','DisableThirdPartySuggestions',
            'DisableWindowsSpotlightOnActionCenter','DisableWindowsSpotlightOnSettings',
            'DisableWindowsSpotlightWindowsWelcomeExperience','DisableTailoredExperiencesWithDiagnosticData')) {
            Set-Optimization $users $prefix $Scope $cloud $name 1 -Policy
        }
    }
}

function Invoke-OfflineProfile {
    param([string]$Scope,[string]$File)
    $mount = 'IMGOpt_' + [guid]::NewGuid().ToString('N')
    $loaded = $false
    try {
        if (-not (Test-Path -LiteralPath $File -PathType Leaf)) { throw 'NTUSER.DAT indisponivel.' }
        & reg.exe load "HKU\$mount" $File | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'Nao foi possivel carregar o perfil offline.' }
        $loaded = $true
        Invoke-UserSettings $Scope $mount
    } catch {
        Write-InstallerLog -Context $Context -Message "Perfil $Scope - falha: $($_.Exception.Message)" -Level Error
    } finally {
        if ($loaded) {
            [GC]::Collect()
            [GC]::WaitForPendingFinalizers()
            & reg.exe unload "HKU\$mount" | Out-Null
            if ($LASTEXITCODE -ne 0) {
                Write-InstallerLog -Context $Context -Message "Perfil $Scope - falha ao descarregar HKU\$mount; verificar antes do proximo login." -Level Error
            }
        }
    }
}

try {
    try { $locked = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked = $true }
    if (-not $locked) { throw 'Outra otimizacao/restauracao em andamento.' }
    $os = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $build = [int]$os.CurrentBuildNumber
    if ($build -lt 10240 -or $os.InstallationType -ne 'Client') { throw 'Windows cliente 10/11 necessario.' }
    $enterprise = $os.EditionID -match '^(Enterprise|Education|IoTEnterprise)'
    $cloud = 'SOFTWARE\Policies\Microsoft\Windows\CloudContent'
    Write-InstallerLog -Context $Context -Message "Otimizacao Windows: $($os.EditionID), build $build, restauracao=$Restore. Backup HKLM\$backupRoot."

    Set-DiagTrack
    try {
        Set-Optimization $lm '' 'Machine' 'SYSTEM\CurrentControlSet\Control' 'SvcHostSplitThresholdInKB' $svcHostThreshold
    } catch { Write-InstallerLog -Context $Context -Message "SvcHost - falha: $($_.Exception.Message)" -Level Error }

    if ($Restore -or $build -ge 22000) {
        Set-Optimization $lm '' 'Machine' 'SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests' 0 -Policy
    }
    if ($Restore -or ($build -ge 19041 -and $build -lt 22000)) {
        Set-Optimization $lm '' 'Machine' 'SOFTWARE\Policies\Microsoft\Windows\Windows Feeds' 'EnableFeeds' 0 -Policy
    } elseif ($build -lt 19041) {
        Write-InstallerLog -Context $Context -Message 'Noticias e Interesses: build anterior ao recurso; ignorado.'
    }
    Set-Optimization $lm '' 'Machine' 'SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo' 'DisabledByGroupPolicy' 1 -Policy
    if ($Restore -or $enterprise) {
        Set-Optimization $lm '' 'Machine' $cloud 'DisableWindowsConsumerFeatures' 1 -Policy
        Set-Optimization $lm '' 'Machine' $cloud 'DisableSoftLanding' 1 -Policy
    } else {
        Write-InstallerLog -Context $Context -Message 'Cloud Content/Spotlight: politicas Enterprise/Education nao suportadas nesta edicao; usando preferencias individuais, sem garantia de bloqueio integral.' -Level Warning
    }

    try {
        $profiles = @(Get-CimInstance Win32_UserProfile -ErrorAction Stop | Where-Object { -not $_.Special -and $_.SID -match '^S-1-(5-21|12-1)-' -and $_.LocalPath })
        foreach ($profile in $profiles) {
            $sid = [string]$profile.SID
            if ($Restore -and -not (Test-Path "HKLM:\$backupRoot\$sid")) { continue }
            $key = $users.OpenSubKey($sid)
            if ($null -ne $key) {
                $key.Close()
                Invoke-UserSettings $sid $sid
            } else { Invoke-OfflineProfile $sid (Join-Path $profile.LocalPath 'NTUSER.DAT') }
        }
    } catch { Write-InstallerLog -Context $Context -Message "Perfis existentes - falha: $($_.Exception.Message)" -Level Error }
    try {
        $default = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -Name Default).Default
        Invoke-OfflineProfile 'Default' (Join-Path ([Environment]::ExpandEnvironmentVariables($default)) 'NTUSER.DAT')
    } catch { Write-InstallerLog -Context $Context -Message "Perfil padrao - falha: $($_.Exception.Message)" -Level Error }
    Write-InstallerLog -Context $Context -Message 'Otimizacao/restauracao encerrada. Consulte os resultados individuais; efeitos podem exigir novo login ou reinicio normal.'
} finally {
    if ($locked) { $mutex.ReleaseMutex() }
    $mutex.Dispose()
}
