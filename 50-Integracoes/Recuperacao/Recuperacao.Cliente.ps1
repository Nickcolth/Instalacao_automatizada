# Nenhuma senha em texto puro no compartilhamento. Fila criptografada ate importacao.
function Send-RecoveryBackup {
    param($Context, $Config, [string]$ComputerName, [string]$Content,
        [string]$QueuePath = '\\fileserver\SDK\Softwares\Instalacao_automatizada\logsenha\pendentes')

    $bytes = $null; $plain = $null; $master = $null; $body = $null
    $temp = $null; $stream = $null; $outputBytes = $null
    try {
        if ($ComputerName -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,62}$') { throw 'Nome invalido.' }
        $property = $Context.PSObject.Properties['RecoveryMasterPassword']
        if ($null -eq $property -or $property.Value -isnot [Security.SecureString]) {
            Write-InstallerLog -Context $Context -Message 'BACKUP DE REDE PENDENTE: senha mestra indisponivel. Intune requer provedor privado; nenhum TXT de rede criado.' -Level Warning
            return $false
        }
        $master = $property.Value
        $module = Join-Path $Context.RepositoryRoot '60-Segredos\SDK.Crypto.psm1'
        if (-not (Test-Path -LiteralPath $module -PathType Leaf)) {
            $module = '\\fileserver\SDK\Softwares\Instalacao_automatizada\Znuny\SDK.Crypto.psm1'
        }
        Import-Module $module -Force -ErrorAction Stop
        $encoding = New-Object System.Text.UTF8Encoding($true)
        $bytes = [byte[]]($encoding.GetPreamble() + $encoding.GetBytes($Content + [Environment]::NewLine))
        if ($bytes.Length -gt 65536) { throw 'Registro excede limite.' }
        $arquivo = '{0}-{1}.txt' -f $ComputerName, ([guid]::NewGuid().ToString('N'))
        $utc = [DateTime]::UtcNow.ToString('o',[Globalization.CultureInfo]::InvariantCulture)
        $plain = @{arquivo=$arquivo;alterado_utc=$utc;conteudo=[Convert]::ToBase64String($bytes)} | ConvertTo-Json -Compress
        $body = Protect-SDKText -Text $plain -Password $master | ConvertTo-Json -Compress
        $plain = $null
        [Array]::Clear($bytes,0,$bytes.Length); $bytes = $null
        $outputBytes = [Text.Encoding]::UTF8.GetBytes($body)
        $destination = Join-Path $QueuePath ($arquivo + '.enc.json')

        # ID e envelope sao mantidos nas tentativas. Cada publicacao e independente.
        for ($attempt=1; $attempt -le 2; $attempt++) {
            try {
                $null = [IO.Directory]::CreateDirectory($QueuePath)
                if ([IO.File]::Exists($destination)) {
                    if ([IO.File]::ReadAllText($destination) -cne $body) { throw 'Identificador conflitante.' }
                } else {
                    $temp = Join-Path $QueuePath ('.' + [guid]::NewGuid().ToString('N') + '.tmp')
                    $stream = [IO.File]::Open($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
                    $stream.Write($outputBytes,0,$outputBytes.Length)
                    $stream.Flush($true)
                    $stream.Dispose(); $stream = $null
                    [IO.File]::Move($temp,$destination)
                    $temp = $null
                }
                Write-InstallerLog -Context $Context -Message 'Backup criptografado salvo no compartilhamento; importacao para o banco pendente.' -Level Success
                return $true
            } catch {
                if ($null -ne $stream) { $stream.Dispose(); $stream = $null }
                if ($temp) { try { [IO.File]::Delete($temp) } catch {} }
                $temp = $null
                if ($attempt -eq 1) { Start-Sleep -Seconds 2 }
            }
        }
        throw 'Backup de rede nao confirmado.'
    } catch {
        Write-InstallerLog -Context $Context -Message 'BACKUP DE REDE PENDENTE: falha ao proteger ou salvar registro. Nenhum TXT de rede criado. Backup local e Znuny continuam.' -Level Warning
        return $false
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
        if ($temp) { try { [IO.File]::Delete($temp) } catch {} }
        if ($null -ne $bytes) { [Array]::Clear($bytes,0,$bytes.Length) }
        if ($null -ne $outputBytes) { [Array]::Clear($outputBytes,0,$outputBytes.Length) }
        $Content = $null; $plain = $null; $body = $null; $master = $null; $Config = $null; $property = $null
    }
}
