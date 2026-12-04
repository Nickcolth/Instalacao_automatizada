[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$DllPath,
    [Parameter(Mandatory)][string]$SdkModulePath,
    [string]$ReaderPath
)
# Windows PowerShell 5.1 x64, processo separado. Somente dados ficticios.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
. (Join-Path $root '50-Integracoes\Recuperacao\Recuperacao.Banco.ps1')
. (Join-Path $root '50-Integracoes\Recuperacao\Recuperacao.Cliente.ps1')
Initialize-RecoveryDatabaseDriver -DllPath $DllPath
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('RecoveryTest-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -Path (Join-Path $fixture '60-Segredos') -ItemType Directory -Force
Copy-Item -LiteralPath $SdkModulePath -Destination (Join-Path $fixture '60-Segredos\SDK.Crypto.psm1')
$master = ConvertTo-SecureString 'fixture-master-123456789' -AsPlainText -Force
$wrong = ConvertTo-SecureString 'fixture-wrong-1234567890' -AsPlainText -Force
$db = Join-Path $fixture 'active.db'
$snapshot = Join-Path $fixture 'snapshot.db'
$script:logs = @()
$script:requests = @()
function Write-InstallerLog {
    param($Context,[string]$Message,[string]$Level)
    $script:logs += $Message
}
function Assert-Test {
    param([bool]$Condition,[string]$Label)
    if (-not $Condition) { throw "Teste falhou: $Label" }
}
function Invoke-RestMethod {
    [CmdletBinding()]
    param($Uri,[string]$Method,[switch]$UseDefaultCredentials,[int]$MaximumRedirection,[int]$TimeoutSec,[string]$ContentType,[string]$Body)
    Assert-Test ($Uri.AbsoluteUri -ceq 'https://recuperacao.example.invalid/recovery/' -and $Method -eq 'Post' -and $UseDefaultCredentials -and $MaximumRedirection -eq 0) 'transporte autenticado sem redirect'
    $script:requests += $Body
    Assert-Test (-not $Body.Contains('senha-ficticia')) 'corpo nao contem senha em claro'
    $json = Unprotect-SDKText -Envelope ($Body | ConvertFrom-Json) -Password $master
    $record = ConvertFrom-Json -InputObject $json
    $bytes = [Convert]::FromBase64String($record.conteudo)
    try {
        Assert-Test ($record.arquivo -match '^NOTE-FICTICIO-[0-9a-f]{32}\.txt$' -and $record.alterado_utc.EndsWith('Z')) 'identificador e UTC'
        $expected = [byte[]]([Text.Encoding]::UTF8.GetPreamble() + [Text.Encoding]::UTF8.GetBytes($fakeContent + [Environment]::NewLine))
        Assert-Test ([Convert]::ToBase64String($bytes) -ceq [Convert]::ToBase64String($expected)) 'bytes equivalentes ao TXT UTF8 5.1'
        [ImagemTI.RecoveryDatabase]::Write($db,$master,$record.arquivo,$record.alterado_utc,$bytes)
        Publish-RecoverySnapshot -DatabasePath $db -SnapshotPath $snapshot
        if ($script:requests.Count -eq 1) { throw 'Timeout ficticio apos commit.' }
        return [pscustomobject]@{ok=$true;arquivo=$record.arquivo}
    } finally { [Array]::Clear($bytes,0,$bytes.Length); $json=$null; $record=$null }
}
try {
    [ImagemTI.RecoveryDatabase]::CreateTestDatabase($db,$master)
    $oldBytes = [Text.Encoding]::UTF8.GetBytes('historico-ficticio')
    $utc = [DateTime]::UtcNow.ToString('o',[Globalization.CultureInfo]::InvariantCulture)
    [ImagemTI.RecoveryDatabase]::Write($db,$master,'NOTE-ANTIGO.txt',$utc,$oldBytes)
    [IO.File]::Copy($db,$snapshot)
    $rejected=$false
    try { [ImagemTI.RecoveryDatabase]::Validate($db,$wrong) } catch { $rejected=$true }
    Assert-Test $rejected 'chave SQLCipher incorreta rejeitada'
    Assert-Test ([ImagemTI.RecoveryDatabase]::CountTestRecords($db,$master) -eq 1) 'historico inicial'
    $rejected=$false
    try { [ImagemTI.RecoveryDatabase]::Write($db,$master,'NOTE-ANTIGO.txt',$utc,[byte[]]@(1,2,3)) } catch { $rejected=$true }
    Assert-Test ($rejected -and [ImagemTI.RecoveryDatabase]::CountTestRecords($db,$master) -eq 1) 'colisao nao substitui historico'
    $fakeContent = 'Computador: NOTE-FICTICIO' + [Environment]::NewLine + 'Senha Admin da BIOS: senha-ficticia'
    $cfg = [pscustomobject]@{recoveryWriterUrl='https://recuperacao.example.invalid/recovery/'}
    $ctx = [pscustomobject]@{RepositoryRoot=$fixture;Mode='Manual';RecoveryMasterPassword=$master}
    Assert-Test (Send-RecoveryBackup -Context $ctx -Config $cfg -ComputerName 'NOTE-FICTICIO' -Content $fakeContent) 'gravacao confirmada'
    Assert-Test ($script:requests.Count -eq 2 -and $script:requests[0] -ceq $script:requests[1]) 'retry reutiliza envelope'
    Assert-Test ([ImagemTI.RecoveryDatabase]::CountTestRecords($db,$master) -eq 2) 'sem duplicidade'
    Assert-Test (Send-RecoveryBackup -Context $ctx -Config $cfg -ComputerName 'NOTE-FICTICIO' -Content $fakeContent) 'nova geracao confirmada'
    Assert-Test ([ImagemTI.RecoveryDatabase]::CountTestRecords($db,$master) -eq 3) 'cada nova geracao tem ID proprio'
    Assert-Test ([ImagemTI.RecoveryDatabase]::CountTestRecords($snapshot,$master) -eq 3) 'copia de consulta consistente'
    if ($ReaderPath) {
        # Usar o leitor original do fileserver, apontado APENAS para a fixture.
        # -Listar evita imprimir conteudo e nao solicita entrada.
        $reader = (Get-Item -LiteralPath $ReaderPath -ErrorAction Stop).FullName
        $names = @(& $reader -Banco $snapshot -Biblioteca $DllPath -SenhaMestra $master -Equipamento 'NOTE-FICTICIO' -Listar)
        Assert-Test ($names.Count -eq 2 -and $names[0] -cne $names[1]) 'leitor original encontra as duas novas geracoes'
        $historic = @(& $reader -Banco $snapshot -Biblioteca $DllPath -SenhaMestra $master -Equipamento 'NOTE-ANTIGO' -Listar)
        Assert-Test ($historic.Count -eq 1 -and $historic[0] -ceq 'NOTE-ANTIGO.txt') 'leitor original encontra historico'
        foreach ($name in $names) {
            $readContent = @([ImportadorLogSenha]::Consultar($snapshot,$master,$name,$true))
            Assert-Test ($readContent.Count -eq 1 -and $readContent[0] -ceq ($fakeContent + [Environment]::NewLine)) 'leitor original decodifica os mesmos bytes'
            $readContent = $null
        }
        $rejectedByReader = $false
        try { $null = & $reader -Banco $snapshot -Biblioteca $DllPath -SenhaMestra $wrong -Listar } catch { $rejectedByReader = $true }
        Assert-Test $rejectedByReader 'leitor original rejeita senha incorreta'
        Write-Host 'OK: leitor original compativel com historico e novas geracoes.'
    }
    $rejected=$false
    try { [ImagemTI.RecoveryDatabase]::Validate($snapshot,$wrong) } catch { $rejected=$true }
    Assert-Test $rejected 'snapshot continua criptografado'
    $before = $script:requests.Count
    $automatic = [pscustomobject]@{RepositoryRoot=$fixture;Mode='IntuneScheduled'}
    Assert-Test (-not (Send-RecoveryBackup -Context $automatic -Config $cfg -ComputerName 'NOTE-FICTICIO' -Content $fakeContent)) 'Intune sem chave falha sem prompt'
    Assert-Test ($script:requests.Count -eq $before) 'sem envio sem chave'
    Assert-Test (@(Get-ChildItem -LiteralPath $fixture -Recurse -File -Filter '*.txt').Count -eq 0) 'sem TXT de rede ou temporario'
    Assert-Test (-not ($script:logs -join ' ').Contains('senha-ficticia')) 'logs sem segredos'
    Write-Host 'TESTES DE RECUPERACAO CONCLUIDOS.'
} finally {
    $master.Dispose(); $wrong.Dispose()
    Remove-Item -LiteralPath $fixture -Recurse -Force
}
