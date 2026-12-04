[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Prefix,
    [Parameter(Mandatory)][string]$DatabasePath,
    [Parameter(Mandatory)][string]$DllPath,
    [Parameter(Mandatory)][string]$SdkModulePath,
    [Parameter(Mandatory)][Security.SecureString]$SenhaMestra,
    [Parameter(Mandatory)][string]$AllowedGroupSid,
    [string]$SnapshotPath = '\\fileserver\SDK\Softwares\Instalacao_automatizada\logsenha\logsenha.db'
)
# Executar apenas na maquina central, sob conta de servico autorizada.
# HTTP.sys: binding HTTPS, URL ACL, SPN e firewall devem ser provisionados pelo administrador.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$listener = $null; $lock = $null
try {
    $uri = [Uri]$Prefix
    if (-not $uri.IsAbsoluteUri -or $uri.Scheme -ne 'https' -or $uri.UserInfo -or $uri.Query -or $uri.Fragment -or
        $uri.AbsolutePath -cne '/recovery/' -or $uri.HostNameType -ne [UriHostNameType]::Dns -or $uri.Host -notmatch '\.') {
        throw 'Prefixo HTTPS FQDN invalido.'
    }
    $sid = [Security.Principal.SecurityIdentifier]::new($AllowedGroupSid)
    $db = Get-Item -LiteralPath $DatabasePath
    if ($db.PSIsContainer -or $db.FullName -notmatch '^[A-Za-z]:\\' -or $db.Name -ine 'logsenha.db' -or
        ([IO.DriveInfo]::new([IO.Path]::GetPathRoot($db.FullName))).DriveType -ne [IO.DriveType]::Fixed) {
        throw 'Banco ativo deve estar no disco fixo local.'
    }
    $active = $db.FullName
    if ($SnapshotPath -notmatch '^\\\\[^\\]+\\.+\\logsenha\.db$') { throw 'Copia de consulta UNC invalida.' }
    if ($SdkModulePath -notmatch '^[A-Za-z]:\\') { throw 'SDK deve estar instalado localmente no gravador.' }
    # Unica instancia escritora. ACL local deve excluir outros escritores/servicos.
    $lock = [IO.File]::Open($active + '.writer.lock',[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    . (Join-Path $PSScriptRoot 'Recuperacao.Banco.ps1')
    Initialize-RecoveryDatabaseDriver -DllPath $DllPath
    Import-Module $SdkModulePath -Force -ErrorAction Stop
    if (-not [IO.File]::Exists($SnapshotPath)) { throw 'Copia de consulta existente obrigatoria.' }
    # Nao substituir o historico por uma base local incorreta. Se uma queda
    # deixou o local adiantado, o administrador precisa reconciliar antes.
    if ((Get-FileHash -LiteralPath $active -Algorithm SHA256).Hash -cne (Get-FileHash -LiteralPath $SnapshotPath -Algorithm SHA256).Hash) {
        Write-Warning 'Banco ativo e copia de consulta divergentes; reconciliacao administrativa obrigatoria antes de iniciar.'
        throw 'Historico divergente.'
    }
    [ImagemTI.RecoveryDatabase]::Validate($active,$SenhaMestra)

    $listener = New-Object Net.HttpListener
    $listener.Prefixes.Add($Prefix)
    $listener.AuthenticationSchemes = [Net.AuthenticationSchemes]::Negotiate
    $listener.ExtendedProtectionPolicy = [Security.Authentication.ExtendedProtection.ExtendedProtectionPolicy]::new([Security.Authentication.ExtendedProtection.PolicyEnforcement]::Always)
    $listener.Start()
    Write-Host 'Gravador central ativo; somente registros autenticados e criptografados.'

    # Sincrono: uma transacao/publicacao por vez, sem concorrencia no snapshot.
    while ($listener.IsListening) {
        $http = $listener.GetContext()
        $bytes = $null; $buffer = $null; $plain = $null; $record = $null
        $status = 503; $result = '{"ok":false}'
        try {
            $req = $http.Request
            $identity = if ($null -ne $http.User) { $http.User.Identity } else { $null }
            if ($null -eq $identity -or -not $identity.IsAuthenticated -or
                $identity -isnot [Security.Principal.WindowsIdentity] -or
                -not ([Security.Principal.WindowsPrincipal]::new($identity)).IsInRole($sid)) {
                $status = 403
                continue
            }
            if (-not $req.IsSecureConnection -or $req.HttpMethod -cne 'POST' -or $req.RawUrl -cne '/recovery/' -or
                $req.ContentLength64 -lt 1 -or $req.ContentLength64 -gt 200000 -or
                $req.ContentType -notmatch '^application/json(?:;|$)') {
                $status = 400
                continue
            }
            $buffer = New-Object byte[] ([int]$req.ContentLength64)
            $offset = 0
            while ($offset -lt $buffer.Length) {
                $n = $req.InputStream.Read($buffer,$offset,$buffer.Length-$offset)
                if ($n -le 0) { throw 'Requisicao incompleta.' }
                $offset += $n
            }
            $status = 400
            $envelope = [Text.Encoding]::UTF8.GetString($buffer) | ConvertFrom-Json -ErrorAction Stop
            $plain = Unprotect-SDKText -Envelope $envelope -Password $SenhaMestra
            $record = ConvertFrom-Json -InputObject $plain -ErrorAction Stop
            $utc = [DateTime]::MinValue
            if ($record.arquivo -isnot [string] -or $record.arquivo -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,62}-[0-9a-f]{32}\.txt$' -or
                $record.alterado_utc -isnot [string] -or
                -not [DateTime]::TryParseExact($record.alterado_utc,'o',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind,[ref]$utc) -or
                $utc.Kind -ne [DateTimeKind]::Utc -or
                $record.conteudo -isnot [string] -or $record.conteudo.Length -gt 87384) {
                throw 'Registro invalido.'
            }
            $bytes = [Convert]::FromBase64String($record.conteudo)
            if ($bytes.Length -lt 1 -or $bytes.Length -gt 65536) { throw 'BLOB invalido.' }
            $status = 503
            [ImagemTI.RecoveryDatabase]::Write($active,$SenhaMestra,$record.arquivo,$record.alterado_utc,$bytes)
            Publish-RecoverySnapshot -DatabasePath $active -SnapshotPath $SnapshotPath
            $result = @{ok=$true;arquivo=$record.arquivo} | ConvertTo-Json -Compress
            $status = 200
            Write-Host 'Backup confirmado e copia de consulta publicada.'
        } catch {
            # Nao exibir detalhes de rede, SQL, envelope, credenciais ou BLOB.
            Write-Warning 'Registro rejeitado ou publicacao da copia pendente.'
        } finally {
            if ($null -ne $bytes) { [Array]::Clear($bytes,0,$bytes.Length) }
            if ($null -ne $buffer) { [Array]::Clear($buffer,0,$buffer.Length) }
            $plain = $null; $record = $null; $envelope = $null
            try {
                $reply = [Text.Encoding]::UTF8.GetBytes($result)
                $http.Response.StatusCode = $status
                $http.Response.ContentType = 'application/json; charset=utf-8'
                $http.Response.ContentLength64 = $reply.Length
                $http.Response.OutputStream.Write($reply,0,$reply.Length)
            } catch { } finally { try { $http.Response.Close() } catch { } }
        }
    }
} catch {
    throw 'Gravador central nao iniciado ou interrompido; detalhes sensiveis omitidos.'
} finally {
    if ($null -ne $listener) { $listener.Close() }
    if ($null -ne $lock) { $lock.Dispose() }
    if ($null -ne $SenhaMestra) { $SenhaMestra.Dispose() }
}
