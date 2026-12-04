# Cliente: envia somente envelopes autenticados, nunca abre o banco UNC.
function Send-RecoveryBackup {
    param($Context, $Config, [string]$ComputerName, [string]$Content)

    $bytes = $null
    $plain = $null
    $master = $null
    try {
        if ($ComputerName -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,62}$') { throw 'Nome invalido.' }
        $urlProperty = if ($null -ne $Config) { $Config.PSObject.Properties['recoveryWriterUrl'] } else { $null }
        $uri = $null
        if ($null -eq $urlProperty -or $urlProperty.Value -isnot [string] -or
            -not [Uri]::TryCreate($urlProperty.Value, [UriKind]::Absolute, [ref]$uri) -or
            $uri.Scheme -ne 'https' -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or
            $uri.AbsolutePath -cne '/recovery/') {
            Write-InstallerLog -Context $Context -Message 'BACKUP CRIPTOGRAFADO PENDENTE: recoveryWriterUrl HTTPS nao configurado; nenhum TXT de rede criado.' -Level Warning
            return $false
        }
        $property = $Context.PSObject.Properties['RecoveryMasterPassword']
        if ($null -eq $property -or $property.Value -isnot [Security.SecureString]) {
            # Intune: depende do provedor privado ainda nao definido. Nunca prompt aqui.
            Write-InstallerLog -Context $Context -Message 'BACKUP CRIPTOGRAFADO PENDENTE: senha mestra indisponivel; no Intune depende do provedor privado. Nenhum TXT de rede criado.' -Level Warning
            return $false
        }
        $master = $property.Value
        $module = Join-Path $Context.RepositoryRoot '60-Segredos\SDK.Crypto.psm1'
        if (-not (Test-Path -LiteralPath $module -PathType Leaf)) {
            $module = '\\fileserver\SDK\Softwares\Instalacao_automatizada\Znuny\SDK.Crypto.psm1'
        }
        Import-Module $module -Force -ErrorAction Stop

        # Cada evento e um TXT independente, com BOM UTF-8 e terminador como Out-File 5.1.
        $encoding = New-Object System.Text.UTF8Encoding($true)
        $bytes = [byte[]]($encoding.GetPreamble() + $encoding.GetBytes($Content + [Environment]::NewLine))
        if ($bytes.Length -gt 65536) { throw 'Registro excede limite.' }
        $arquivo = '{0}-{1}.txt' -f $ComputerName, ([guid]::NewGuid().ToString('N'))
        $utc = [DateTime]::UtcNow.ToString('o', [Globalization.CultureInfo]::InvariantCulture)
        $plain = @{arquivo=$arquivo;alterado_utc=$utc;conteudo=[Convert]::ToBase64String($bytes)} | ConvertTo-Json -Compress
        $body = Protect-SDKText -Text $plain -Password $master | ConvertTo-Json -Compress
        $plain = $null
        [Array]::Clear($bytes,0,$bytes.Length)
        $bytes = $null

        # Duas tentativas reutilizam exatamente o mesmo envelope e ID.
        for ($attempt=1; $attempt -le 2; $attempt++) {
            try {
                $response = Invoke-RestMethod -Uri $uri -Method Post -UseDefaultCredentials -MaximumRedirection 0 -TimeoutSec 30 -ContentType 'application/json; charset=utf-8' -Body $body -ErrorAction Stop -Verbose:$false -Debug:$false
                if ($null -ne $response -and $response.ok -eq $true -and $response.arquivo -ceq $arquivo) {
                    Write-InstallerLog -Context $Context -Message 'Backup criptografado confirmado pelo gravador central.' -Level Success
                    return $true
                }
            } catch { }
            if ($attempt -eq 1) { Start-Sleep -Seconds 2 }
        }
        throw 'Gravacao central nao confirmada.'
    } catch {
        # Nao propagar HTTP, envelope, configuracao ou conteudo.
        Write-InstallerLog -Context $Context -Message 'BACKUP CRIPTOGRAFADO PENDENTE: gravador, autenticacao ou senha mestra indisponivel; nenhum TXT de rede foi criado. Backup local e Znuny continuam.' -Level Warning
        return $false
    } finally {
        if ($null -ne $bytes) { [Array]::Clear($bytes,0,$bytes.Length) }
        $Content = $null; $plain = $null; $body = $null; $master = $null; $Config = $null; $property = $null
    }
}
