#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$DatabasePath,
    [Parameter(Mandatory)][string]$DllPath,
    [Parameter(Mandatory)][string]$SdkModulePath,
    [Security.SecureString]$SenhaMestra,
    [string]$SnapshotPath = '\\fileserver\SDK\Softwares\Instalacao_automatizada\logsenha\logsenha.db',
    [string]$QueuePath = '\\fileserver\SDK\Softwares\Instalacao_automatizada\logsenha\pendentes'
)
# Executar em uma unica maquina autorizada, nunca abrir o banco pelo UNC para escrita.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$lock = $null; $owned = $false
try {
    . (Join-Path $PSScriptRoot 'Recuperacao.Banco.ps1')
    Initialize-RecoveryDatabaseDriver -DllPath $DllPath
    Import-Module $SdkModulePath -Force -ErrorAction Stop
    $active = [IO.Path]::GetFullPath($DatabasePath)
    if ($active -notmatch '^[A-Za-z]:\\' -or
        ([IO.DriveInfo]::new([IO.Path]::GetPathRoot($active))).DriveType -ne [IO.DriveType]::Fixed -or
        [IO.Path]::GetFileName($active) -ine 'logsenha.db') { throw 'Banco local invalido.' }
    if (-not [IO.File]::Exists($SnapshotPath)) { throw 'Historico de consulta ausente.' }
    if ($null -eq $SenhaMestra) {
        $SenhaMestra = Read-Host 'Senha mestra do Znuny e do banco' -AsSecureString
        $owned = $true
    }
    $lock = [IO.File]::Open($active + '.writer.lock',[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    # Nao inicializar base vazia e nao substituir base local existente.
    if (-not [IO.File]::Exists($active)) {
        foreach ($suffix in @('-journal','-wal','-shm')) {
            if ([IO.File]::Exists($SnapshotPath + $suffix)) { throw 'Copia de consulta com journal pendente.' }
        }
        [ImagemTI.RecoveryDatabase]::Validate($SnapshotPath,$SenhaMestra)
        [IO.File]::Copy($SnapshotPath,$active,$false)
    }
    [ImagemTI.RecoveryDatabase]::Validate($active,$SenhaMestra)
    if ((Get-FileHash -LiteralPath $active -Algorithm SHA256).Hash -cne (Get-FileHash -LiteralPath $SnapshotPath -Algorithm SHA256).Hash) {
        throw 'Banco local e copia divergentes; reconciliacao administrativa necessaria.'
    }
    if (-not [IO.Directory]::Exists($QueuePath)) { Write-Host 'Nenhum registro pendente.'; return }
    $ok = 0; $failed = 0
    foreach ($file in @(Get-ChildItem -LiteralPath $QueuePath -File -Filter '*.enc.json')) {
        $bytes = $null; $plain = $null; $record = $null; $envelope = $null
        try {
            if ($file.Length -lt 1 -or $file.Length -gt 200000) { throw 'Envelope invalido.' }
            $envelope = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
            $plain = Unprotect-SDKText -Envelope $envelope -Password $SenhaMestra
            $record = ConvertFrom-Json -InputObject $plain -ErrorAction Stop
            $utc = [DateTime]::MinValue
            if ($record.arquivo -isnot [string] -or $record.arquivo -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,62}-[0-9a-f]{32}\.txt$' -or
                $file.Name -cne ($record.arquivo + '.enc.json') -or
                $record.alterado_utc -isnot [string] -or
                -not [DateTime]::TryParseExact($record.alterado_utc,'o',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind,[ref]$utc) -or
                $utc.Kind -ne [DateTimeKind]::Utc -or
                $record.conteudo -isnot [string] -or $record.conteudo.Length -gt 87384) { throw 'Registro invalido.' }
            $bytes = [Convert]::FromBase64String($record.conteudo)
            if ($bytes.Length -lt 1 -or $bytes.Length -gt 65536) { throw 'BLOB invalido.' }
            [ImagemTI.RecoveryDatabase]::Write($active,$SenhaMestra,$record.arquivo,$record.alterado_utc,$bytes)
            $ok++
        } catch {
            $failed++
            Write-Warning 'Registro rejeitado ou nao confirmado; envelope preservado.'
        } finally {
            if ($null -ne $bytes) { [Array]::Clear($bytes,0,$bytes.Length) }
            $plain = $null; $record = $null; $envelope = $null
        }
    }
    if ($ok -gt 0) { Publish-RecoverySnapshot -DatabasePath $active -SnapshotPath $SnapshotPath }
    # Nao apagar envelopes: sao a recuperacao adicional se a publicacao falhar.
    Write-Host "Registros confirmados no banco de consulta: $ok. Falhas: $failed. Envelopes preservados."
    if ($failed -gt 0) { throw 'Importacao parcial.' }
} catch {
    throw 'Importacao nao concluida integralmente. Preserve banco local e envelopes; verifique chave, permissoes e consistencia. Detalhes sensiveis omitidos.'
} finally {
    if ($null -ne $lock) { $lock.Dispose() }
    if ($owned -and $null -ne $SenhaMestra) { $SenhaMestra.Dispose() }
    $SenhaMestra = $null
}
