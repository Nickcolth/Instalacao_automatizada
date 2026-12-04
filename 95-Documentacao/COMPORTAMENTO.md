# Comportamento do instalador

## Execucao pelo Intune

O aplicativo Win32 cria e inicia uma tarefa persistente como `SYSTEM`.

A tarefa executa duas fases:

```text
Fase critica durante o provisionamento:
Atlas -> Journey -> Sophos -> Guardian

Fase completa depois do desktop:
aplicativos, configuracoes, inventario e sessao do colaborador
```

A fase completa somente comeca quando os quatro agentes forem detectados
e a Area de Trabalho real do colaborador estiver pronta.

Quando a fase critica nao e concluida, a tarefa insiste de
novo a cada 60 segundos. Depois dela, as demais pendencias
continuam sendo verificadas a cada 15 minutos.

## Aplicativos

- verifica arquivos, registro e servicos antes de instalar;
- repete a verificacao antes de cada metodo;
- aguarda a deteccao depois da instalacao;
- audita todos os aplicativos planejados ao final;
- tenta novamente somente os aplicativos ausentes;
- registra a evidencia de deteccao nos logs.

## SupportAssist

O SupportAssist participa somente do fluxo manual.

Antes da instalação, o Windows informa o fabricante e o modelo do
equipamento.

O aplicativo somente é instalado e auditado em equipamentos:

```text
Dell
Alienware
```

Em outras marcas, ou quando o fabricante não puder ser identificado, o
SupportAssist é ignorado e não é registrado como pendente.

## Acompanhamento de processos demorados

Downloads e instaladores em execução registram uma atualização a cada
60 segundos.

O log informa:

- tempo decorrido;
- processo e PID;
- consumo acumulado de CPU;
- tamanho parcial do arquivo durante downloads;
- tamanho dos dados preparados pelo Office.

Esse acompanhamento é informativo e não interfere na execução do
instalador.

## Métodos alternativos de instalação

Para os aplicativos compatíveis, a ordem utilizada é:

```text
instalador oficial direto
→ WinGet
→ Chocolatey
```

A detecção é refeita antes de cada método. Quando um método conclui a
instalação, os métodos seguintes não são executados.

O Chocolatey é preparado automaticamente quando estiver ausente. Caso
a preparação não seja possível, os métodos direto e WinGet continuam
disponíveis e uma nova tentativa é realizada quando necessário.

O Office utiliza o `setup.exe` direto da CDN da Microsoft e um extrator
oficial do Office Deployment Tool como origem alternativa. A página do
Download Center é apenas uma consulta adicional e não bloqueia a
instalação.

## Office

Microsoft 365, Project e Visio sao verificados separadamente.

## Java

```text
1. instalador offline oficial da Oracle
2. WinGet x64
```

A validacao confirma o executavel, o tamanho minimo do instalador e a
deteccao depois da instalacao.

## Atalho Desligar

O recurso fica em:

```text
C:\ProgramData\ImagemTI\Recursos\Desligar.vbs
```

Os atalhos sao criados no Menu Iniciar e na Area de Trabalho do
colaborador.

## Inventario via n8n

O nome Topdesk neste agente e legado. O envio ao webhook n8n, a tarefa agendada
e a validacao de integridade permanecem inalterados nesta migracao de senhas.

O arquivo `50-Integracoes\Topdesk\Get_Topdesk.ps1` deve manter o
SHA-256:

```text
c65b3b41ed4202a1aef3f7876bb522b8b955df80f6bb09fed4a2cbe745767793
```

## Senhas e status no Znuny

As tarefas 19, 20 e 21 usam `50-Integracoes\Znuny\Znuny.Api.ps1`.
No modo manual, o SDK Crypto solicita a senha mestra no inicio do executor,
logo apos as validacoes iniciais e antes da verificacao de aplicativos e das
tarefas. Desbloqueia o JSON criptografado uma unica vez, em memoria, sem
fallback para texto puro. No Intune, o carregamento do JSON
privado continua inalterado. Consulte SEGREDOS.md.
O modo Intune da tarefa 20 registra `Gerenciado via LAPS`, sem criar/alterar
usuario local ou BIOS. A tarefa 21 so registra a senha da BIOS que ela propria
conseguiu definir. Senhas ja existentes nao sao inventadas nem substituidas.

A API recebe somente `SenhaUsuarioImagem` e/ou `SenhaBios`, com
`ReplaceExistingData=0`, e o ativo e relido para confirmar a gravacao. A pesquisa
exige um unico nome e classe exatos: nao existe fallback para o primeiro ativo.
Falhas de registro sao avisadas sem publicar senhas nos logs. Os backups
locais permanecem nos destinos existentes. Os TXT do compartilhamento sao
substituidos por envelopes SDK Crypto pendentes de importacao SQLCipher;
veja RECUPERACAO.md. Se a aplicacao local da
senha do Imagem falhar, nao e registrada como senha valida no CMDB nem no
backup. O GET posterior verifica anexos quando a API os retorna; a preservacao
real de anexos e estados precisa ser validada no piloto.


## Processos demorados

Durante downloads ou instalacoes longas, o log registra a cada 60
segundos que o processo continua ativo, incluindo tempo decorrido, nome
do processo e PID.


## Otimizacao corporativa do Windows

A tarefa 44 roda nos perfis Manual e IntuneScheduled depois dos aplicativos.
Nao roda no OOBE critico. Desativa DiagTrack, configura o limite Svchost fixo em 128 GiB (0x8000000; 134217728 KiB),
independentemente da RAM instalada, e configura Widgets/Noticias e Interesses,
publicidade, sugestoes e transparencia.
Nao altera os demais servicos, aplicativos, paginacao ou compactacao de memoria.

As preferencias sao aplicadas aos perfis existentes, inclusive offline, e
ao NTUSER.DAT do perfil Default. Politicas de Cloud Content restritas a
Enterprise/Education nao sao forcadas no Pro: preferencias internas sao
best-effort. Politicas ja existentes sao preservadas; GPO/MDM podem
reaplicar valores. RSoP de servicos e consultado quando disponivel.

O backup permanece em HKLM\SOFTWARE\ImagemTI\WindowsOptimization\Backup,
por SID ou escopo Machine/Default/Service. O primeiro valor alterado e
preservado, inclusive quando nao existia. Valores de outro tipo nao sao
sobrescritos. O rollback restaura somente valores com backup, preservando
valores divergentes detectados depois da otimizacao; nao remove chaves
inteiras. Perfis novos que herdaram o Default nao possuem historico
individual anterior. Restaurar o Default afeta os proximos perfis.

Para restaurar no proprio equipamento, em PowerShell administrativo nativo:

    & .\40-Tarefas\44-Sistema-OtimizarWindows.ps1 -Restore

Para executar o autoteste sem alterar registros ou servicos:

    & .\40-Tarefas\44-Sistema-OtimizarWindows.ps1 -SelfTest

A tarefa nao reinicia o computador. A alteracao Svchost necessita reinicio
normal para produzir efeito; algumas preferencias necessitam novo login.
A desativacao de DiagTrack pode reduzir dados de diagnostico e de ferramentas
corporativas que dependem de telemetria. O agrupamento Svchost pode reduzir
isolamento entre servicos, sem garantia de ganho relevante de desempenho.
